package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import java.io.EOFException
import java.io.IOException
import java.net.ProtocolException
import java.net.SocketTimeoutException
import javax.net.ssl.SSLException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.yield
import org.junit.Assert.*
import org.junit.Test

class RoomRejoinTest {
    private val login = TestGateway()
    private val room = LobbyRoom("day", "晨光", "", true, false, emptyList(), 0, false)
    private val place = Admission(room.id, hexId(1))
    private val lobby = Lobby(Profile(alice.account, "Alice", 1, null), listOf(room), emptyList(), Maintenance.Off)
    private val signed = SignedIn(alice, false, lobby, emptyMap(), mapOf(alice.id to alice), FriendList(), null)
    private val lease = EndObservation(EndSource.leaseExpired, "GROUP_LEASE_EXPIRED", 0, false)
    private var now = 0L

    @Test fun roomRecoveryRequiresPositiveNetworkEvidenceAndNeverTreatsADenialAsNetworkLoss() {
        for (error in listOf(IOException(), SocketTimeoutException(), ChirpException("CLIENT_NETWORK_TIMEOUT"),
            ChirpException("TUNNEL_INTERRUPTED"))) assertTrue(error.roomTransportFailure())
        for (error in listOf(EOFException(), CancellationException(), SSLException("tls"), ProtocolException(),
            ChirpException("TUNNEL_CLOSED"), ChirpException("CLIENT_NETWORK_FAILURE", 500),
            ChirpException("CLIENT_RATE_LIMITED", 429), ChirpException("DENIED", 403), ExpiredAuthorization()))
            assertFalse(error.roomTransportFailure())
        assertTrue(EOFException().roomTransportFailure(tunnelLost = true))
        assertTrue(ChirpException("TUNNEL_CLOSED").roomTransportFailure(tunnelLost = true))
        assertFalse(ChirpException("DENIED", 403).roomTransportFailure(tunnelLost = true))
        val closing = object : Gateway by login { override val isOpen = false }
        assertFalse(IOException().roomTransportFailure(closing))
        assertFalse(ChirpException("CLIENT_NETWORK_FAILURE").roomTransportFailure(closing))
        assertFalse(okhttp3.internal.http2.StreamResetException(okhttp3.internal.http2.ErrorCode.CANCEL)
            .roomTransportFailure(login))
        assertTrue(SocketTimeoutException().roomTransportFailure(login))
        val transport = EndObservation(EndSource.roomStream, "CLIENT_NETWORK_FAILURE", 0, false, network = true)
        assertTrue(transport.recoverableRoomLoss(ClientFailure("ROOM_CONNECTION_LOST")))
        assertTrue(transport.copy(source = EndSource.signal).recoverableRoomLoss(ClientFailure("MEDIA_DISCONNECTED")))
        assertFalse(transport.copy(network = false).recoverableRoomLoss(ClientFailure("ROOM_CONNECTION_LOST")))
        assertFalse(transport.copy(local = true).recoverableRoomLoss(null))
        for (source in listOf(EndSource.user, EndSource.logout, EndSource.switching, EndSource.service,
            EndSource.group, EndSource.media, EndSource.systemAudio, EndSource.identity, EndSource.authorization,
            EndSource.roundExpired, EndSource.unknown, EndSource.task)) {
            assertFalse(transport.copy(source = source).recoverableRoomLoss(null))
        }
        assertTrue(lease.recoverableRoomLoss(ClientFailure("ROOM_RENEWAL_EXPIRED")))
        assertFalse(lease.copy(source = EndSource.roundExpired).recoverableRoomLoss(null))
        for (code in listOf("DENIED", "ROOM_FULL", "GROUP_STATE_CHANGED", "IDENTITY_BLACKLISTED",
            "MICROPHONE_PERMISSION", "CALL_SERVICE_UNAVAILABLE", "AUDIO_TAKEN_OVER", "AUDIO_ENCRYPTION_FAILED")) {
            assertFalse(transport.recoverableRoomLoss(ClientFailure(code)))
            assertFalse(lease.recoverableRoomLoss(ClientFailure(code)))
        }
    }

    @Test fun threeAttemptsAreSharedAcrossLoginQueueAndMediaUntilFullActivation() = runTest {
        val password = "1234".toCharArray()
        var observed: RoomRejoin? = null
        val visit = RoomVisit(fixture, alice, room, password, { now }) { _, plan -> observed = plan }
        val first = RoomWithdrawal(login, place, lease, this, { now })
        first.begin { ReleasedPlace.admission }
        visit.stopped(first, lease, true, true, true, true, true, 9, true)
        val plan = checkNotNull(observed)
        assertFalse(plan.loginRestored(login))
        assertTrue(plan.loginRestored(TestGateway()))
        assertEquals("1234", visit.secret())
        assertTrue(plan.openMicrophone(9))
        assertFalse(plan.openMicrophone(10))
        assertFalse(plan.remember(place))
        for ((index, delay) in listOf(400L, 1_000L, 2_000L).withIndex()) {
            assertEquals(delay, plan.backoff())
            now += delay
            plan.checkRelease(login)
            val result = plan.begin()
            assertTrue(plan.inTime)
            val next = Admission(room.id, hexId(index + 2))
            assertTrue(plan.remember(next))
            assertFalse(plan.remember(next))
            val loss = RoomWithdrawal(login, next, lease, this, { now })
            loss.begin { if (index == 0) ReleasedPlace.reservation else ReleasedPlace.admission }
            visit.stopped(loss, lease, true, false, index != 0, false, index != 1, 9, true)
            assertFalse(result.await())
            assertSame(plan, observed)
            assertEquals(index + 1, plan.attempts)
            assertEquals(index == 0, plan.openMicrophone(9))
        }
        assertFalse(plan.canTry)
        rejects("CLIENT_NETWORK_TIMEOUT") { plan.begin() }
        rejects("CLIENT_NETWORK_TIMEOUT") { plan.backoff() }
        visit.close()
        assertTrue(password.all { it == '\u0000' })
        assertNull(observed)
        rejects("GROUP_STATE_CHANGED") { visit.secret() }
    }

    @Test fun activationResetsOnlyTheCompletedOutageAndCancellationCannotBeReversed() = runTest {
        val visit = RoomVisit(fixture, alice, room, charArrayOf('1'), { now }) { _, _ -> }
        val exit = RoomWithdrawal(login, place, lease, this, { now })
        visit.stopped(exit, lease, true, true, true, false, true, 1, true)
        val first = checkNotNull(visit.returning)
        assertFalse(first.openMicrophone(1))
        val result = first.begin()
        visit.activated()
        assertTrue(result.await())
        assertNull(visit.returning)
        assertFalse(visit.closed)
        visit.stopped(exit, lease, true, true, true, true, true, 2, true)
        val second = checkNotNull(visit.returning)
        assertNotSame(first, second)
        assertEquals(0, second.attempts)
        val cancelled = second.begin()
        visit.stopped(exit, lease, false, false, true, true, true, 2, true)
        visit.activated()
        assertFalse(cancelled.await())
        assertTrue(visit.closed)
        assertFalse(second.canTry)
        assertNull(visit.returning)
    }

    @Test fun elapsedTimeIncludesSleepAndTheEntireLastAttempt() = runTest {
        val visit = RoomVisit(fixture, alice, room, charArrayOf('1'), { now }) { _, _ -> }
        val exit = RoomWithdrawal(login, place, lease, this, { now })
        visit.stopped(exit, lease, true, true, true, true, true, 1, true)
        val plan = checkNotNull(visit.returning)
        plan.begin()
        now = 20_000
        assertFalse(plan.inTime)
        now = 59_500
        rejects("CLIENT_NETWORK_TIMEOUT") { plan.backoff() }
        plan.begin()
        now = 60_000
        assertFalse(plan.inTime)
        assertFalse(plan.canTry)
        visit.close()
    }

    @Test fun visitRequiresTheSameIdentityNameLockAndCurrentAuthorization() {
        val visit = RoomVisit(fixture, alice, room, charArrayOf('1'), { now }) { _, _ -> }
        assertEquals(room, visit.check(login, alice, signed))
        rejects("IDENTITY_CHANGED") { visit.check(login, bob, signed) }
        rejects("IDENTITY_CHANGED") { visit.check(login, alice, signed.copy(allowed = emptyMap())) }
        rejects("IDENTITY_CHANGED") { visit.check(login, alice, signed.copy(ref = bob)) }
        rejects("IDENTITY_CHANGED") { visit.check(TestGateway(site = fixture.copy(sid = hexId(90))), alice, signed) }
        for (other in listOf(room.copy(id = "other"), room.copy(name = "new"), room.copy(passwordRequired = false))) {
            rejects("GROUP_STATE_CHANGED") { visit.check(login, alice, signed.copy(lobby = lobby.copy(rooms = listOf(other)))) }
        }
        visit.close()
    }

    @Test fun aReservationAloneOrAnExplicitExitNeverTriggersRecovery() = runTest {
        for (entered in listOf(false, true)) {
            val secret = charArrayOf('x')
            val visit = RoomVisit(fixture, alice, room, secret, { now }) { _, _ -> fail() }
            val exit = RoomWithdrawal(login, place, lease, this, { now })
            visit.stopped(exit, lease, !entered, entered, true, false, true, 1, true)
            assertTrue(visit.closed)
            assertEquals('\u0000', secret.single())
        }
    }

    @Test fun anAbsentPlaceNeverAuthorizesReentryEvenOnANewLoginAndLocalTeardownMustDrain() = runTest {
        val other = TestGateway()
        for (receipt in ReleasedPlace.entries) {
            val drain = CompletableDeferred<Unit>()
            val pending = RoomWithdrawal(login, place, lease, this, { now }, drain)
            pending.begin { receipt }.await()
            val checking = async { runCatching { pending.checkRejoin(login, admitted = true) } }
            yield()
            assertFalse(checking.isCompleted)
            drain.complete(Unit)
            assertEquals(receipt == ReleasedPlace.admission, checking.await().isSuccess)
            assertEquals(receipt != ReleasedPlace.absent, runCatching { pending.checkRejoin(login, false) }.isSuccess)
            assertEquals(receipt == ReleasedPlace.admission, runCatching { pending.checkRejoin(other, true) }.isSuccess)
        }
        val closed = object : Gateway by login {
            override val isOpen = false
            override val networkLost = true
        }
        for (error in listOf(ChirpException("DENIED", 403), ChirpException("INVALID_RESPONSE"), IOException())) {
            val lost = RoomWithdrawal(closed, place, lease, this, { now })
            lost.begin { throw error }
            assertFalse(runCatching { lost.checkRejoin(closed, true) }.isSuccess)
            assertEquals(error !is ChirpException, runCatching { lost.checkRejoin(other, true) }.isSuccess)
        }
    }
}
