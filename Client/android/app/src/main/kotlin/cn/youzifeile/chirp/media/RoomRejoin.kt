package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.*
import kotlinx.coroutines.CompletableDeferred

/** Only the first observed fault can opt in. A different terminal error can still veto it. */
internal fun EndObservation.recoverableRoomLoss(failure: ClientFailure?): Boolean {
    if (local) return false
    val error = failure?.code
    if (source == EndSource.leaseExpired)
        return code == "GROUP_LEASE_EXPIRED" && error in setOf(null, code, "ROOM_RENEWAL_EXPIRED")
    if (!network || source !in setOf(EndSource.tunnel, EndSource.roomStream, EndSource.signal, EndSource.heartbeat,
            EndSource.permit, EndSource.directoryStream, EndSource.directory, EndSource.wake)) return false
    return error == null || error == code || error in setOf("ROOM_CONNECTION_LOST", "CLIENT_NETWORK_FAILURE",
        "CLIENT_NETWORK_TIMEOUT", "CLIENT_NETWORK_UNAVAILABLE", "TUNNEL_INTERRUPTED", "TUNNEL_CLOSED") ||
        error in setOf("MEDIA_DISCONNECTED", "MEDIA_CONNECT_FAILED") &&
            source in setOf(EndSource.signal, EndSource.roomStream, EndSource.tunnel)
}

/** Main dispatcher. One explicit visit. No login, preflight, publication, key or grant is reusable. */
internal class RoomVisit(
    val site: Site, val owner: DeviceRef, room: LobbyRoom, private val password: CharArray,
    private val elapsed: () -> Long, private val changed: (RoomVisit, RoomRejoin?) -> Unit,
) {
    val target = room.copy(members = emptyList(), waiting = 0, hasPlace = false)
    var returning: RoomRejoin? = null
        private set
    var closed = false
        private set

    fun secret(): String {
        verify(!closed, "GROUP_STATE_CHANGED")
        return password.concatToString()
    }

    fun check(login: Gateway, ref: DeviceRef, signed: SignedIn): LobbyRoom {
        verify(!closed && login.site == site && ref == owner && signed.ref == owner &&
            signed.allowed[owner.id] == owner, "IDENTITY_CHANGED")
        return target.reservationIn(signed.lobby)
    }

    fun stopped(
        exit: RoomWithdrawal, end: EndObservation, recoverable: Boolean, entered: Boolean, admitted: Boolean,
        open: Boolean, wanted: Boolean, inputGeneration: Long, permission: Boolean,
    ) {
        if (closed) return
        val plan = returning
        if (!recoverable || plan == null && !entered) {
            close()
        } else if (plan != null) {
            plan.lost(exit, admitted, wanted)
        } else {
            returning = RoomRejoin(this, exit, end, open, inputGeneration, permission, elapsed)
            changed(this, returning)
        }
    }

    fun activated() {
        val plan = returning ?: return
        returning = null
        changed(this, null)
        plan.complete(true)
    }

    fun close() {
        if (closed) return
        closed = true
        password.fill('\u0000')
        val plan = returning ?: return
        returning = null
        changed(this, null)
        plan.complete(false)
    }
}

/** One budget follows the same visit through login changes and failed media startups.
 * Only full entry (ordered group, current permit and ready playout) completes it. */
internal class RoomRejoin(
    val visit: RoomVisit, initial: RoomWithdrawal, val end: EndObservation, private var open: Boolean,
    val inputGeneration: Long, val hadPermission: Boolean, val elapsed: () -> Long,
) {
    private val delays = longArrayOf(400, 1_000, 2_000)
    val deadline = end.at + 60_000L
    private val entries = mutableSetOf(initial.place.entry)
    private var admitted = true
    private var activation: CompletableDeferred<Boolean>? = null
    private var attemptDeadline = 0L
    private val original = initial
    var prior = initial
        private set
    var attempts = 0
        private set
    val canTry get() = visit.returning === this && attempts < delays.size && elapsed() in end.at until deadline
    val inTime get() = visit.returning === this && elapsed() in end.at until attemptDeadline

    fun backoff(): Long {
        verify(canTry && elapsed() + delays[attempts] < deadline, "CLIENT_NETWORK_TIMEOUT")
        return delays[attempts]
    }

    fun begin(): CompletableDeferred<Boolean> {
        verify(canTry, "CLIENT_NETWORK_TIMEOUT")
        attempts++
        attemptDeadline = minOf(deadline, elapsed() + 20_000L)
        return CompletableDeferred<Boolean>().also { activation = it }
    }

    fun loginRestored(api: Gateway) = !original.belongsTo(api)
    fun remember(place: Admission) = entries.add(place.entry)
    fun mute() { open = false }
    fun openMicrophone(generation: Long) = open && hadPermission && generation == inputGeneration
    suspend fun checkRelease(api: Gateway) = prior.checkRejoin(api, admitted)

    fun lost(exit: RoomWithdrawal, admitted: Boolean, wanted: Boolean) {
        prior = exit
        this.admitted = admitted
        if (!wanted) mute()
        complete(false)
    }

    fun complete(ready: Boolean) {
        val pending = activation
        activation = null
        pending?.complete(ready)
    }
}
