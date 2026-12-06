package cn.youzifeile.chirp.ui

import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.test.platform.app.InstrumentationRegistry
import cn.youzifeile.chirp.MainActivity
import cn.youzifeile.chirp.data.*
import cn.youzifeile.chirp.media.CallPhase
import cn.youzifeile.chirp.media.CallState
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.RuleChain

/** Three independent admissions, microphones and WebRTC receivers against the local SFU. */
class RoomMicrophoneIntentTest {
    private val role get() = InstrumentationRegistry.getArguments().getString("peer_role")
    private val accounts = mapOf("resident" to "production_flow", "speaker" to "production_peer", "listener" to "production_guest")
    private val fixture = ProductionLoginFixture { data ->
        assumeTrue("Requires the three-device runner", role in accounts && data["production_guest"] is JsonObject)
        data.obj(accounts.getValue(requireNotNull(role)))
    }
    private val activity = createAndroidComposeRule<MainActivity>()
    @get:Rule val rules: RuleChain = RuleChain.outerRule(fixture).around(activity)
    private val calls get() = fixture.app.calls
    private fun member(role: String) = fixture.fixture.obj(accounts.getValue(role)).text("account_id")

    private suspend fun awaitCall(stage: String, match: (CallState) -> Boolean): CallState {
        return withTimeoutOrNull(60_000) { calls.state.first(match) } ?: throw AssertionError(
            "$role $stage: " + calls.state.value.let { "phase=${it.phase}, error=${it.error}, mic=${it.micOn}, requested=${it.micRequested}, members=${it.members.size}" })
    }

    private fun CallState.hears(role: String) = diagnostics.any { track ->
        track.identity.substringBefore('.') == member(role) && track.encrypted && track.subscribed && !track.muted &&
            track.firstDecryptedAt != null && (track.received ?: 0) > 0 && track.decryptionFailure == null
    }

    // Milestones order user actions only. Media, signed declarations and leases use the regular room endpoints.
    private suspend fun step(name: String, signal: Boolean = false) = withContext(Dispatchers.IO) {
        val builder = fixture.connection.origin.path("test", "microphone", name).request(fixture.login.credential)
        if (signal) builder.jsonPost(buildJsonObject {})
        val request = builder.build()
        withTimeout(80_000) {
            while (true) {
                when (val status = fixture.app.http.client.newCall(request).execute().use { it.code }) {
                    204 -> break
                    202 -> delay(100)
                    else -> error("Fixture milestone $name returned $status")
                }
            }
        }
    }

    private suspend fun prepareTrustedDevices() = withContext(Dispatchers.Main) {
        val repository = SessionRepository(fixture.connection, fixture.login, fixture.app.http)
        val local = LocalDevice(fixture.data.text("seed"), fixture.data.obj("device").decode<DeviceIdentity>())
        val account = AccountIdentity(repository, local, fixture.app.identities, fixture.app.authorityKey)
        val peers = accounts.filterKeys { it != role }.values.map { fixture.fixture.obj(it) }
        account.refresh(peers.map { it.obj("device").decode<DeviceIdentity>().accountKey }.toSet())
        for (peer in peers) {
            val device = peer.obj("device").decode<DeviceIdentity>()
            account.change(SocialChange("trust", peer.text("account_id"), device.accountKey, device.leaf, peer.text("name")))
        }
    }

    @Test fun trustedSpeakersResumeForNewMembersAndMayMuteDuringRekey() = runBlocking {
        prepareTrustedDevices()
        val model = activity.activity.model
        fixture.signIn(model)
        val room = withTimeout(45_000) {
            model.state.first { it.identity.synced && it.directory?.fresh == true }.directory!!.rooms
                .single { it.id == fixture.data.text("room_id") }
        }
        when (role) {
            "speaker" -> step("solo")
            "listener" -> step("pair")
        }
        withContext(Dispatchers.Main) { model.join(room, "") }
        val entered = awaitCall("entered muted") { it.phase == CallPhase.Connected }
        assertFalse(entered.micRequested)
        assertFalse(entered.micOn)
        when (role) {
            "resident" -> {
                withContext(Dispatchers.Main) { calls.setMic(true, entered.entryID, entered.micGroupID) }
                awaitCall("solo microphone") { it.micOn }
                step("solo", signal = true)
                val pair = awaitCall("two speakers") { it.micOn && it.hears("speaker") }
                val originalTrack = pair.diagnostics.single { it.identity.substringBefore('.') == member("speaker") }
                val handoff = async(start = CoroutineStart.UNDISPATCHED) {
                    awaitCall("same microphone and publication during trusted join") {
                        assertEquals(CallPhase.Connected, it.phase)
                        assertTrue(it.micOn && it.micRequested)
                        it.micGroupID != pair.micGroupID && it.members.size == 3
                    }
                }
                step("pair", signal = true)
                val three = handoff.await()
                val switchedAt = android.os.SystemClock.elapsedRealtime()
                step("heard")
                awaitCall("fresh audio on the original subscription") { s -> s.diagnostics.any {
                    it.trackID == originalTrack.trackID && it.firstDecryptedAt == originalTrack.firstDecryptedAt &&
                        (it.lastDecryptedAt ?: 0L) > switchedAt
                } }
                val mute = launch(Dispatchers.Main.immediate, start = CoroutineStart.UNDISPATCHED) {
                    awaitCall("paused after departure") { it.phase == CallPhase.Securing && !it.micOn && it.micRequested }
                    calls.setMic(false, three.entryID, three.micGroupID)
                }
                step("leave", signal = true)
                mute.join()
                val final = awaitCall("muted and receiving the other speaker") { it.phase == CallPhase.Connected &&
                    it.members.size == 2 && it.hears("speaker") }
                assertFalse(final.micRequested)
                assertFalse(final.micOn)
                step("resumed")
                val guest = fixture.fixture.obj("production_guest")
                val device = guest.obj("device").decode<DeviceIdentity>()
                withContext(Dispatchers.Main) {
                    model.accountAction { it.change(SocialChange("untrust", member("listener"), device.accountKey, device.leaf, guest.text("name"))) }
                }
                withTimeout(20_000) { model.state.first { s -> s.identity.synced && !s.identity.pending &&
                    s.identity.friends.none { it.id == member("listener") && device.leaf in it.devices } } }
                step("untrusted", signal = true)
                step("done")
            }
            "speaker" -> {
                awaitCall("hear the resident after joining") { it.hears("resident") }
                withContext(Dispatchers.Main) { calls.setMic(true, entered.entryID, entered.micGroupID) }
                val three = awaitCall("restored for third device") { it.members.size == 3 && it.micOn && it.hears("resident") }
                awaitCall("restored after departure") { s -> s.micGroupID != three.micGroupID && s.members.size == 2 &&
                    s.micOn && s.members.any { it.identity.substringBefore('.') == member("resident") && it.microphoneEnabled == false } }
                step("resumed", signal = true)
                val blocked = awaitCall("the resident's signed declaration clears the speaker's choice") { s ->
                    s.trust.trusted.size == 2 && s.trust.pending && s.trust.mutualTrustDenied && !s.micRequested && !s.micOn
                }
                withContext(Dispatchers.Main) { calls.setMic(true, blocked.entryID, three.micGroupID) }
                assertFalse(calls.state.value.micRequested)
                step("denied", signal = true)
                val verified = awaitCall("explicit denial requires manual unmute even after the guest leaves") {
                    it.phase == CallPhase.Connected && it.members.size == 2 && !it.trust.pending
                }
                assertFalse(verified.micRequested)
                assertFalse(verified.micOn)
                withContext(Dispatchers.Main) {
                    calls.setMic(true, verified.entryID, verified.micGroupID)
                    assertTrue(calls.state.value.micRequested)
                    calls.setMic(false, verified.entryID, verified.micGroupID)
                }
                awaitCall("late microphone startup cannot undo manual mute") { !it.micChanging && !it.micOn && !it.micRequested }
                step("done", signal = true)
            }
            "listener" -> {
                val heard = awaitCall("decrypt both restored microphones") { it.hears("resident") && it.hears("speaker") }
                assertFalse(heard.micRequested)
                assertFalse(heard.micOn)
                step("heard", signal = true)
                step("leave")
                withContext(Dispatchers.Main) { calls.leaveAndWait() }
                step("untrusted")
                withContext(Dispatchers.Main) { model.join(room, "") }
                withTimeout(30_000) { model.state.first { it.joinProgress == JoinProgress.ConfirmFallback } }
                withContext(Dispatchers.Main) { model.acceptFallback() }
                awaitCall("guest rejoined without mutual trust") { it.entryID != null && it.entryID != entered.entryID && it.trust.pending }
                step("denied")
                withContext(Dispatchers.Main) { calls.leaveAndWait() }
            }
            else -> error("Unknown microphone test role")
        }
    }
}
