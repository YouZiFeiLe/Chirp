package cn.youzifeile.chirp.media

import android.os.SystemClock
import cn.youzifeile.chirp.data.verify

internal class MediaPermit(
    val groupID: String,
    val wallDeadline: Long,
    private val monotonicDeadline: Long,
    val keyEpoch: ULong = 0UL,
    val firstSlot: Int = 0,
    val revision: ULong = 0UL,
) {
    val slot get() = firstSlot xor (keyEpoch % 2UL).toInt()
    fun remaining(): Long = remaining(System.currentTimeMillis(), SystemClock.elapsedRealtime())

    fun remaining(wall: Long, monotonic: Long): Long =
        minOf(wallDeadline - wall, monotonicDeadline - monotonic).coerceAtLeast(0)
}

internal class MediaGate(groupID: String, private val wall: () -> Long = System::currentTimeMillis,
    private val monotonic: () -> Long = { SystemClock.elapsedRealtime() },
    private val authorizationDeadline: () -> Long = { Long.MAX_VALUE }) {
    private val initialGroup = groupID
    val groupID: String get() = leases?.current?.groupID ?: initialGroup
    // Local packet epochs keep increasing across a membership handoff, even though MLS key_epoch resets to zero.
    private data class Leases(val current: MediaPermit, val serial: Long, val previous: MediaPermit? = null, val overlapUntil: Long = 0)
    @Volatile private var leases: Leases? = null
    private var revoked = false
    @Volatile var micAllowed = false
    @Volatile var systemMuted = false

    private fun usableMillis(permit: MediaPermit, now: Long, elapsed: Long): Long =
        minOf(permit.remaining(now, elapsed), (authorizationDeadline() - elapsed).coerceAtLeast(0))

    fun remainingIfGranted(): Long? = leases?.current?.let { usableMillis(it, wall(), monotonic()) }
    fun remaining(): Long = remainingIfGranted() ?: 0

    fun maySend(epoch: Long): Boolean {
        val state = leases ?: return false
        return state.serial == epoch && usableMillis(state.current, wall(), monotonic()) > 0
    }

    /** Queued frames may use the previous receive key only within its own lease and the one-second overlap. */
    fun receiveEpoch(index: Int, voice: Boolean = false): Long? {
        val state = leases ?: return null
        val now = wall()
        val elapsed = monotonic()
        val current = state.current
        if (usableMillis(current, now, elapsed) == 0L) return null
        if (current.slot == index) return state.serial
        val previous = state.previous ?: return null
        return (state.serial - 1).takeIf {
            (voice || current.groupID == previous.groupID) && previous.slot == index &&
                elapsed < state.overlapUntil && usableMillis(previous, now, elapsed) > 0
        }
    }

    @Synchronized fun grant(permit: MediaPermit) {
        verify(permit.groupID == groupID && permit.firstSlot in 0..1, "GROUP_LEASE_LOST")
        val now = wall()
        val elapsed = monotonic()
        val state = leases
        verify(!revoked && (state?.current?.remaining(now, elapsed) ?: 1) > 0 && usableMillis(permit, now, elapsed) > 0,
            "GROUP_LEASE_LOST")
        if (state != null) verify(state.current.firstSlot == permit.firstSlot && state.current.revision == permit.revision, "GROUP_LEASE_LOST")
        leases = when {
            state == null -> {
                verify(permit.keyEpoch == 0UL, "GROUP_LEASE_LOST")
                Leases(permit, permit.firstSlot.toLong())
            }
            state.current.keyEpoch == permit.keyEpoch -> state.copy(current = permit)
            else -> {
                verify(state.current.keyEpoch < ULong.MAX_VALUE && permit.keyEpoch == state.current.keyEpoch + 1UL,
                    "GROUP_LEASE_LOST")
                Leases(permit, state.serial + 1, state.current, elapsed + 1_000)
            }
        }
    }

    @Synchronized fun handoff(source: String, permit: MediaPermit) {
        val state = leases
        val now = wall()
        val elapsed = monotonic()
        verify(!revoked && state != null && state.current.groupID == source && permit.groupID != source &&
            permit.keyEpoch == 0UL && permit.firstSlot == (state.current.slot xor 1) && permit.revision > state.current.revision &&
            usableMillis(state.current, now, elapsed) > 0 && usableMillis(permit, now, elapsed) > 0, "GROUP_LEASE_LOST")
        requireNotNull(state)
        leases = Leases(permit, state.serial + 1, state.current, elapsed + 1000)
    }

    @Synchronized fun revoke() {
        revoked = true
        leases = null
        micAllowed = false
    }
}
