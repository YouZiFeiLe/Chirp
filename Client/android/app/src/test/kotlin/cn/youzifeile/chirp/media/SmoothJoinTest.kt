package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class SmoothJoinTest {
    @Test fun retiringAReadDiscardsItsReplyWithoutInterruptingTheRoomAuthorityLookup() = runBlocking {
        val started = CompletableDeferred<Call>()
        val release = CountDownLatch(1)
        val finished = CompletableDeferred<Unit>()
        val http = ChirpHttp(OkHttpClient.Builder().addInterceptor { chain ->
            started.complete(chain.call())
            check(release.await(5, TimeUnit.SECONDS))
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body("{}".toResponseBody()).build().also { finished.complete(Unit) }
        }, null)
        var delivered = false
        val reader = launch {
            http.json(Request.Builder().url("https://fixture.invalid/").build(), finishReadOnCancellation = true)
            delivered = true
        }
        try {
            val call = withTimeout(5_000) { started.await() }
            reader.cancelAndJoin()
            assertFalse(call.isCanceled())
        } finally { release.countDown() }
        withTimeout(5_000) { finished.await() }
        assertFalse(delivered)
    }

    @Test fun consentMatchesGoVectorAndBindsEveryField() {
        val seed = ByteArray(32) { it.toByte() }
        val leaf = publicKey(seed)
        val base = GroupPosition("lobby", "server", "session", 41UL)
        val target = JoinTarget(base, base.copy(generation = 42UL), "c.login.entry", digest("roster".encodeToByteArray()), 1)
        val id = "a.login.entry"
        val now = 1_999_999_950L
        val vote = JoinConsent(41UL, target.position.groupID, target.roster, target.entrant, 1, id, 9, 2_000_000_000L, true)
        val signed = vote.copy(signature = sign(seed, vote.message()))
        assertEquals("A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg=", leaf)
        assertEquals("3M/GLSIQE0K2rxR4G7PMfJexKiCDSVZGntZmmwq43+U=", digest(vote.message()))
        assertEquals("8DMEYwG5a18ogOHF5AtVcQR43ph4byxmt2eUPby7HWF3GCe49Mg64i2F7F68ISdyTDm3W6CYQwuqAYwVKmlGCQ==", signed.signature)
        signed.toWire().decode<JoinConsent>().validate(target, id, leaf, now)
        for (invalid in listOf(signed.copy(base = 40UL), signed.copy(group = "other"), signed.copy(roster = "other"),
            signed.copy(entrant = id), signed.copy(firstSlot = 0), signed.copy(identity = target.entrant),
            signed.copy(version = 10), signed.copy(expires = now + 1), signed.copy(approved = false))) {
            assertThrows(ChirpException::class.java) { invalid.validate(target, id, leaf, now) }
        }
        assertThrows(ChirpException::class.java) { signed.validate(target, id, leaf, vote.expires) }
        assertThrows(ChirpException::class.java) { signed.validate(target, id, leaf, vote.expires - 121) }
    }

    @Test fun membershipHandoffKeepsOnlyVoiceOverlapAndRejectsLateSourceLeases() {
        var now = 100L
        val gate = MediaGate("source", { now }, { now })
        val old = MediaPermit("source", 450, 450, revision = 7UL)
        gate.grant(old)
        gate.micAllowed = true
        val fresh = MediaPermit("target", 3000, 3000, firstSlot = 1, revision = 8UL)
        assertThrows(ChirpException::class.java) { gate.grant(fresh) }
        gate.handoff("source", fresh)
        assertTrue(gate.micAllowed)
        assertFalse(gate.maySend(0))
        assertTrue(gate.maySend(1))
        assertNull(gate.receiveEpoch(0))
        assertEquals(0L, gate.receiveEpoch(0, voice = true))
        assertThrows(ChirpException::class.java) { gate.grant(old) }
        now = 450
        assertNull(gate.receiveEpoch(0, voice = true))
        gate.grant(MediaPermit("target", 3350, 3350, 1UL, 1, 8UL))
        assertEquals(2L, gate.receiveEpoch(0))
        assertFalse(gate.maySend(1))
        now += 1000
        assertNull(gate.receiveEpoch(1, voice = true))

        val entrant = MediaGate("target", { now }, { now })
        entrant.grant(fresh)
        assertFalse(entrant.micAllowed)
        assertNull(entrant.receiveEpoch(0, voice = true))
        assertTrue(entrant.maySend(1))
    }

    @Test fun captureRequiresBothANewTimestampAndAnEntirelyNewBuffer() {
        val boundary = 2_000_000_000L
        val now = boundary + 20_000_000
        assertFalse(captureAfterHandoff(boundary, 0, now, 5000, 5000))
        assertFalse(captureAfterHandoff(boundary, now + 1, now, 5000, 5000))
        assertFalse(captureAfterHandoff(boundary, boundary - 1, now, 5000, 5000))
        assertFalse(captureAfterHandoff(boundary, now, now, 5000, 0))
        assertFalse(captureAfterHandoff(boundary, now, now, 4999, 5000))
        assertTrue(captureAfterHandoff(boundary, now, now, 5000, 5000))
    }
}
