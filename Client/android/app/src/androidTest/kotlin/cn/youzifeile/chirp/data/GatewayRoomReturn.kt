package cn.youzifeile.chirp.data

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.lifecycle.viewModelScope
import androidx.test.core.app.ActivityScenario
import cn.youzifeile.chirp.ChirpApplication
import cn.youzifeile.chirp.media.*
import cn.youzifeile.chirp.ui.MainState
import cn.youzifeile.chirp.ui.MainViewModel
import cn.youzifeile.chirp.ui.Operation
import cn.youzifeile.chirp.ui.hasLocalAccess
import io.livekit.android.room.track.Track
import java.io.IOException
import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import okhttp3.WebSocket

/** Interpose only on this synthetic login. Leave the SFU, group, service and recorder real. */
private class ReturnGateway(val connection: Tunnel) : Gateway by connection {
    // Interrupt only the test's outer socket. TlsSocket and all three production stream
    // readers must classify the resulting failure and race through the normal cleanup.
    fun disconnect() {
        fun Any.field(key: String) = checkNotNull(javaClass.getDeclaredField(key).apply { isAccessible = true }.get(this))
        val tunnel = connection.field("session").field("socket")
        val socket = (tunnel.field("socket") as AtomicReference<*>).get() as WebSocket
        socket.cancel()
    }
    var expired: String? = null
    var deniedPermit: String? = null
    var heartbeat: Exception? = null
    var checks = 0
    var reservations = 0
    var failures = 0
    var refusePreflight = false
    var dropNextStream = false
    var pauseStream = false
    var removed: Admission? = null
    var identities = 0
    var late: CompletableDeferred<Unit>? = null
    var reserved = CompletableDeferred<Admission>()
    override suspend fun events(path: String, body: Fields, receive: suspend (Fields) -> Unit): Nothing {
        if (path == "/room/events" && pauseStream) awaitCancellation()
        if (path == "/room/events" && dropNextStream) {
            dropNextStream = false
            throw IOException()
        }
        connection.events(path, body, receive)
    }
    override suspend fun request(path: String, wire: ByteArray, intent: String?): Reply {
        if (path == "/room/group/permit") {
            val id = Cbor.decode(wire).obj().text("entry_id")
            if (expired == id) awaitCancellation()
            if (deniedPermit == id) throw ChirpException("DENIED", 403)
        }
        return connection.request(path, wire, intent)
    }
    override suspend fun post(path: String, body: Fields): Any? {
        when (path) {
            "/me" -> identities++
            "/room/heartbeat" -> heartbeat?.let { heartbeat = null; throw it }
            "/room/leave" -> removed?.let {
                removed = null
                check(connection.leaveRoom(it) == ReleasedPlace.admission)
            }
            "/room/preflight" -> {
                checks++
                if (refusePreflight) throw ChirpException("DENIED", 403)
                if (failures > 0) {
                    failures--
                    throw IOException()
                }
            }
        }
        val value = connection.post(path, body)
        if (path == "/room/reserve") {
            reservations++
            late?.let {
                reserved.complete(Admission(body.text("room"), value.str()))
                it.await()
            }
        }
        return value
    }
}

internal suspend fun verifyRoomReturn(
    context: Context, http: ChirpHttp, clock: NetworkClock, user: GatewayIntegrationTest.User, report: (String) -> Unit,
) {
    check(context.hasLocalAccess() && context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED)
    val app = context.applicationContext as ChirpApplication
    val calls = app.calls
    val elapsed = SystemClock::elapsedRealtime
    val local = user.device
    fun media() = calls.javaClass.getDeclaredField("media").run { isAccessible = true; get(calls) as RoomMedia }
    fun sending() = calls.state.value.live && calls.state.value.micOn && media().micOn && media().tx()?.sample()?.first != null
    fun muted() = calls.state.value.let { it.live && it.canToggleMic && !it.wantsMic && it.permission == null } &&
        !media().micOn && media().tx() == null
    suspend fun await(stage: String, predicate: () -> Boolean) {
        if (withTimeoutOrNull(14_000) { while (!predicate()) delay(25); true } == null) {
            val state = calls.state.value
            error("$stage phase=${state.phase} failure=${state.failure?.code} mic=${state.micOn} wanted=${state.wantsMic}")
        }
    }
    ActivityScenario.launch(ComponentActivity::class.java).use {
        withContext(Dispatchers.Main.immediate) {
            var api = ReturnGateway(user.api as Tunnel)
            lateinit var session: ActiveAccount
            var monitor: Job? = null
            var disconnected: CompletableDeferred<Exception>? = null
            var plan: RoomRejoin? = null
            suspend fun attach(login: Login) {
                session = ActiveAccount(api, local, login, user.pins, elapsed) { _, _ -> }
                session.load()
                session.trustChanged = { calls.group?.updateTrust(it) }
                session.roomDevices = { calls.group?.protectedDevices().orEmpty() }
                val owner = api
                session.onEnding = { calls.observeSessionEnd(owner, it) }
                monitor = session.monitor(this) { error ->
                    val expected = disconnected ?: throw error
                    expected.complete(error)
                }
            }
            suspend fun join(): Admission {
                check(plan == null && calls.admission == null)
                session.refreshLobby()
                val room = session.snapshot().lobby.rooms.single { it.id == "friends" }
                val attempt = RoomAttempt(api, room, null, "", elapsed, { session.snapshot().lobby }, { calls.admission })
                calls.expect(attempt.microphone)
                val entry = checkNotNull(attempt.enter(null, { error("Unexpected switch") }) { checked, destination ->
                    val visit = attempt.visit(local.ref) { _, next -> plan = next }
                    calls.join(api, local, checked, destination, attempt.microphone, visit) { session.trust() }
                })
                await("entry") { calls.state.value.live && calls.state.value.chatVisible && !calls.state.value.micChanging }
                return entry
            }
            suspend fun recover(previous: Admission, open: Boolean, tries: Int = 1, places: Int = 1): Admission {
                await("room loss") { plan != null }
                val pending = checkNotNull(plan)
                val checked = api.checks
                val identities = api.identities
                val reserved = api.reservations
                val entry = checkNotNull(calls.rejoin(session, pending) { plan === pending })
                check(entry.room == previous.room && entry != previous && pending.attempts == tries && plan == null)
                check(api.checks - checked == tries && api.identities - identities == tries && api.reservations - reserved == places)
                check(calls.group?.permitted == true && calls.state.value.chatVisible)
                if (open) await("resumed microphone", ::sending) else {
                    await("preserved mute", ::muted)
                    delay(400)
                    check(muted())
                }
                return entry
            }
            suspend fun reconnect(previous: Admission, open: Boolean): Admission {
                val old = api
                val proof = session.login.continuity
                val loss = CompletableDeferred<Exception>()
                disconnected = loss
                old.disconnect()
                val failure = withTimeout(8_000) { loss.await() }
                check(old.networkLost && session.canRestore(failure) && failure.roomTransportFailure(old) &&
                    session.ending.cause?.recoverableRoomLoss(null) == true) {
                    "socket=${old.networkLost} cause=${session.ending.cause?.source} failure=${failure.clientFailure().code}"
                }
                monitor?.cancelAndJoin()
                disconnected = null
                val restriction = calls.endSession(old, interrupted = true)
                check((restriction == previous.room) != open) { "Unexpected mute after socket failure, open=$open" }
                session.retire(true)
                old.connection.close()
                api = ReturnGateway(http.connect(old.site, 0))
                val resumed = api.login(local, LoginMode.Resume(proof), clockCheck = { check(clock.read().ready) })
                proof.fill(0)
                attach(resumed)
                calls.restoreMute(api, local.ref, restriction)
                return recover(previous, open)
            }
            try {
                calls.foreground(true)
                attach(user.session.login)
                val original = join()
                await("live", ::sending)
                report("auto-live")
                api.expired = original.entry
                val afterLease = recover(original, true)
                report("auto-lease")
                calls.mute(afterLease.entry)
                await("manual mute", ::muted)
                api.failures = 2
                api.heartbeat = IOException()
                val afterNetwork = recover(afterLease, false, 3)
                report("auto-muted")
                val restored = reconnect(afterNetwork, false)
                report("auto-login")
                calls.openMicrophone(restored.entry, calls.state.value.microphoneRevision)
                await("manual open", ::sending)
                val active = reconnect(restored, true)
                report("auto-login-open")

                // The first new reservation loses the ordered stream before formal activation.
                // It must drain, and the retry must consume this same visit's third attempt.
                calls.mute(active.entry)
                await("mute before retry", ::muted)
                api.failures = 1
                api.dropNextStream = true
                api.heartbeat = IOException()
                recover(active, false, tries = 3, places = 2)
                report("auto-startup")

                val checked = api.checks
                api.failures = 4
                api.heartbeat = IOException()
                await("budget") { plan != null }
                val exhausted = checkNotNull(plan)
                val result = runCatching { calls.rejoin(session, exhausted) { plan === exhausted } }
                check(result.exceptionOrNull() is IOException && exhausted.attempts == 3 && !exhausted.canTry)
                calls.cancelReturn(exhausted)
                check(api.checks - checked == 3 && calls.admission == null && plan == null)
                report("auto-budget")

                api.failures = 0
                join()
                api.late = CompletableDeferred()
                api.heartbeat = IOException()
                await("cancel") { plan != null }
                val interrupted = checkNotNull(plan)
                val waiting = launch { calls.rejoin(session, interrupted) { plan === interrupted } }
                val late = withTimeout(10_000) { api.reserved.await() }
                calls.cancelReturn(interrupted)
                waiting.cancel()
                checkNotNull(api.late).complete(Unit)
                waiting.join()
                api.late = null
                check(api.leaveRoom(late) == ReleasedPlace.absent && calls.admission == null && plan == null)
                report("auto-cancel")

                join()
                api.heartbeat = ChirpException("DENIED", 403)
                await("refusal") { calls.admission == null }
                check(plan == null && calls.state.value.failure?.code == "DENIED")
                report("auto-refused")
                val voluntary = join()
                calls.leaveEntry(voluntary.entry)
                await("user exit") { calls.admission == null }
                check(plan == null)
                report("auto-user")

                val kicked = join()
                val admin = checkNotNull(session.administration)
                val beforeKick = api.checks
                admin.confirm(admin.prepare(AdminAction.Kick(kicked.room, kicked.entry)))
                await("admin kick") { calls.admission == null }
                check(plan == null && api.checks == beforeKick)
                report("auto-kick")

                api.deniedPermit = join().entry
                await("permit denied") { calls.admission == null }
                check(plan == null && calls.state.value.failure?.code == "DENIED")
                report("auto-permit-denied")

                // A removal can race a network failure. Even with a healthy login and
                // preflight endpoint, an already absent entry may not trigger a return.
                api.removed = join()
                api.heartbeat = IOException()
                await("removed") { plan != null }
                val absent = checkNotNull(plan)
                val beforeRemoval = api.identities
                val stopped = runCatching { calls.rejoin(session, absent) { plan === absent } }
                check((stopped.exceptionOrNull() as? ChirpException)?.code == "GROUP_STATE_CHANGED")
                check(api.identities == beforeRemoval && absent.attempts == 0 && calls.admission == null)
                calls.cancelReturn(absent)
                report("auto-absent")

                join()
                api.refusePreflight = true
                api.heartbeat = IOException()
                await("preflight denied") { plan != null }
                val denied = checkNotNull(plan)
                val beforeDenial = api.reservations
                val refusal = runCatching { calls.rejoin(session, denied) { plan === denied } }
                check((refusal.exceptionOrNull() as? ChirpException)?.code == "DENIED")
                check(denied.attempts == 1 && api.reservations == beforeDenial && calls.admission == null)
                calls.cancelReturn(denied)
                api.refusePreflight = false
                report("auto-denied")

                val fresh = join()
                // A previous denial may already have left this room muted.
                if (calls.state.value.wantsMic) calls.mute(fresh.entry)
                await("muted", ::muted)
                check(calls.state.value.failure == null)
                val participant = media().sdk().localParticipant
                fun publication() = participant.getTrackPublication(Track.Source.MICROPHONE)
                await("unpublished") { publication() == null }
                // Simulate ADD_TRACK completing after the capture attempt has been cancelled.
                // The bridge declines the sender and the SDK finishes with a disabled track.
                val stale = participant.createAudioTrack()
                stale.start()
                check(participant.publishAudioTrack(stale))
                check(publication()?.track === stale && media().tx() == null && muted())
                // Exercise the real output while retrying the failed sender. The callback
                // runs on Main only after AudioTrack has begun playback on the call route.
                val sounds = RoomPresenceSounds(context)
                sounds.prepare()
                var opened = false
                val joined = sounds.play(RoomClip(RoomSound.Joined, true), elapsed() + 3_000) {
                    check(!opened && muted())
                    opened = true
                    calls.openMicrophone(fresh.entry, calls.state.value.microphoneRevision)
                }
                check(opened && joined == CueResult.Started) { "Join cue failed: $joined" }
                await("stale publication", ::sending)
                check(publication()?.track !== stale && calls.admission == fresh)
                report("auto-stale")
                val liveTrack = checkNotNull(publication()?.track)
                val left = sounds.play(RoomClip(RoomSound.Left, true), elapsed() + 3_000) { check(sending()) }
                check(left == CueResult.Started && sending() && publication()?.track === liveTrack)
                report("auto-cues")
                check(calls.leaveAndWait())

                // Use the live command owner and its regular cancellation ticket. Substitute
                // the in-memory fixture account only, without installing keys in the vault.
                val model = MainViewModel(app) { null }
                try {
                    await("view model") { model.state.value.idle }
                    val account = model.javaClass.getDeclaredField("account").apply { isAccessible = true }
                    account.set(model, session)
                    @Suppress("UNCHECKED_CAST")
                    val state = model.javaClass.getDeclaredField("mutable").run {
                        isAccessible = true
                        get(model) as MutableStateFlow<MainState>
                    }
                    session.refreshLobby()
                    state.value = state.value.copy(site = api.site, signed = session.snapshot(), connected = true)
                    model.enterForeground { error("A room return must not request a new unlock") }
                    val room = session.snapshot().lobby.rooms.single { it.id == "friends" }
                    check(state.value.canJoin && !calls.state.value.needsExitCheck)
                    model.roomSelection(state.value.sessionId, room.id)
                    model.enter(state.value.sessionId, null, room, "")
                    await("manual entry") {
                        check(state.value.failure == null) { "Manual entry failed: ${state.value.failure?.code}" }
                        state.value.idle && calls.admission != null && calls.state.value.chatVisible
                    }
                    val first = checkNotNull(calls.admission)
                    model.entryShown()
                    calls.mute(first.entry)
                    await("mute before automatic entry", ::muted)
                    api.heartbeat = IOException()
                    await("automatic entry") {
                        val entry = calls.admission
                        entry != null && entry != first && state.value.idle && entry.entry == state.value.openedEntry &&
                            calls.state.value.chatVisible
                    }
                    check(muted())
                    model.entryShown()
                    report("auto-command")

                    val previous = checkNotNull(calls.admission)
                    api.pauseStream = true
                    api.heartbeat = IOException()
                    await("pending admission") {
                        state.value.busy == Operation.Joining && calls.admission?.let { it != previous } == true
                    }
                    val waitingPlace = checkNotNull(calls.admission)
                    val count = api.checks
                    model.cancelOperation(state.value.ticket)
                    await("cancelled command") { calls.admission == null && state.value.idle && !state.value.cancellingJoin }
                    api.pauseStream = false
                    delay(1_200)
                    check(api.checks == count && api.leaveRoom(waitingPlace) == ReleasedPlace.absent &&
                        state.value.openedEntry == null && state.value.canJoin)
                    report("auto-command-cancel")
                } finally {
                    api.pauseStream = false
                    model.leaveForeground()
                    model.viewModelScope.cancel()
                }
            } finally {
                api.late?.complete(Unit)
                monitor?.cancelAndJoin()
                plan?.let(calls::cancelReturn)
                calls.leaveAndWait()
                calls.endSession(api)
                calls.foreground(false)
                session.retire(true)
                api.connection.close()
            }
        }
    }
}
