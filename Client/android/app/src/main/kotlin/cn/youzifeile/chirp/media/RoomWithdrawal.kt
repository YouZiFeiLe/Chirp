package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull

internal enum class ExitStatus { Confirming, Confirmed, Unknown }

// UI projection only. Neither a receipt identifier nor a credential belongs here.
internal data class Departure(val reason: ClientFailure?, val status: ExitStatus, val mutedRoom: String? = null)

/** One login, one exact position. Main dispatcher only. The release outlives
 * the screen and every waiter. No timer, lifecycle event or failed POST starts
 * another operation. Only an explicit subsequent check may do that. */
internal class RoomWithdrawal(
    private val api: Gateway, val place: Admission, private val end: EndObservation,
    private val scope: CoroutineScope, private val elapsed: () -> Long,
    private val drained: Job? = null, private val changed: (RoomWithdrawal) -> Unit = {},
) {
    private val stoppedAt = elapsed()
    private var attempts = 0
    private lateinit var inFlight: Deferred<Result<ReleasedPlace>>
    var status = ExitStatus.Confirming
        private set
    val cleanup: Job? get() = if (::inFlight.isInitialized) inFlight else null
    val settled get() = status == ExitStatus.Confirmed && drained?.isCompleted != false && inFlight.isCompleted

    // Do not repeat a lost leave on a replacement login. Even there, a known absence,
    // mismatched receipt or refusal on the old login rules out automatic entry.
    suspend fun checkRejoin(login: Gateway, admitted: Boolean) {
        val result = inFlight.await()
        drained?.join()
        currentCoroutineContext().ensureActive()
        val error = result.exceptionOrNull()
        if (error != null) {
            if (login === api || api.isOpen || error !is Exception || !error.roomTransportFailure(api)) throw error
            return
        }
        val kind = result.getOrThrow()
        verify(kind != ReleasedPlace.absent && (!admitted || kind == ReleasedPlace.admission) &&
            (login !== api || settled), "GROUP_STATE_CHANGED")
    }

    fun belongsTo(login: Gateway) = api === login

    fun begin(send: suspend (ReleaseProbe) -> ReleasedPlace = ::release): Deferred<Result<ReleasedPlace>> {
        check(attempts == 0)
        return issue(send)
    }

    private suspend fun release(probe: ReleaseProbe): ReleasedPlace {
        probe.started()
        return api.leaveRoom(place, probe::receipt)
    }

    private fun set(value: ExitStatus) {
        if (status == value) return
        status = value
        changed(this)
    }

    private fun issue(send: suspend (ReleaseProbe) -> ReleasedPlace): Deferred<Result<ReleasedPlace>> {
        val probe = ReleaseProbe(end, elapsed, ++attempts)
        probe.stopped(stoppedAt)
        val task = scope.async(start = CoroutineStart.LAZY) {
            val result = runCatching { send(probe) }
            probe.finish(result)
            set(if (result.isSuccess) ExitStatus.Confirmed else ExitStatus.Unknown)
            result
        }
        // Publish before dispatch. Both the reply and its observer can run inline.
        inFlight = task
        set(ExitStatus.Confirming)
        task.start()
        return task
    }

    suspend fun confirm(login: Gateway): Boolean {
        currentCoroutineContext().ensureActive()
        if (login !== api || !api.isOpen) return false
        val start = elapsed()
        var pending = inFlight
        val received = withTimeoutOrNull(5_000) {
            if (pending.isCompleted && status == ExitStatus.Unknown && drained?.isCompleted != false)
                pending = issue(::release)
            val ok = pending.await().isSuccess
            if (ok) drained?.join()
            ok
        }
        currentCoroutineContext().ensureActive()
        if (inFlight !== pending) return false
        // Dispatcher delays and device sleep count even if the timeout is still queued.
        if (received == null || elapsed() - start !in 0L until 5_000L) {
            if (!pending.isCompleted) set(ExitStatus.Unknown)
            return false
        }
        return received && settled && api.isOpen
    }
}

/** A silent login for the exact device may inherit a mute restriction. Receipts and
 * reservations stay on the login that issued them. */
internal class RoomHistory(val api: Gateway, private val device: DeviceRef, muted: String? = null) {
    private val used = mutableSetOf<String>()
    var last: RoomWithdrawal? = null
    var mutedRoom: String? = muted
        private set

    fun matches(login: Gateway, local: DeviceRef) = login === api && device == local
    fun remember(place: Admission) = used.add(place.entry)

    fun stopped(room: String, establishedCall: Boolean, source: EndSource, confirmedMic: Boolean) {
        mutedRoom = when {
            source == EndSource.switching -> null
            !establishedCall && mutedRoom == room -> room
            source in setOf(EndSource.user, EndSource.logout, EndSource.task, EndSource.identity, EndSource.authorization) -> null
            !confirmedMic || source !in setOf(EndSource.roomStream, EndSource.heartbeat, EndSource.permit,
                EndSource.leaseExpired, EndSource.roundExpired, EndSource.signal, EndSource.tunnel,
                EndSource.directoryStream, EndSource.directory, EndSource.wake) -> room
            else -> null
        }
    }

    fun entered(room: String) {
        if (room != mutedRoom) mutedRoom = null
    }
}
