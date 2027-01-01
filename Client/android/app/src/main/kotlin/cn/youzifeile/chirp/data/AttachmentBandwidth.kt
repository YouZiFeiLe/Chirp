package cn.youzifeile.chirp.data

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull

internal enum class AttachmentPolicy(val kibPerSecond: Int, val rangeKiB: Int) {
    Normal(8192, 128), Constrained(512, 64), Limited(256, 32), Paused(0, 0)
}

/** Confined to one room actor. Sampled on transfer admission as well as on
 * control completion, even when the next renewal has not begun. */
internal class AttachmentPressure(private val clock: () -> Long) {
    private var permit: ControlProbe? = null
    private var heartbeat: ControlProbe? = null
    private var level = AttachmentPolicy.Normal
    private var until = 0L
    private var healthy = 0

    fun beginPermit(probe: ControlProbe) { permit = probe }
    fun beginHeartbeat(probe: ControlProbe) { heartbeat = probe }
    fun retirePermit() { permit = null }

    private fun restrict(next: AttachmentPolicy) {
        level = maxOf(level, next)
        healthy = 0
    }

    fun current(lease: Long?): AttachmentPolicy {
        val now = clock()
        val elapsed = permit?.let { now - it.started } ?: 0L
        val beat = heartbeat?.let { now - it.started } ?: 0L
        when {
            elapsed >= 1000 || beat >= 1000 || lease != null && lease - now <= 1000 -> restrict(AttachmentPolicy.Paused)
            elapsed >= 250 || beat >= 500 -> restrict(AttachmentPolicy.Limited)
            (permit?.admissionMS ?: 0L) > 50 -> restrict(AttachmentPolicy.Constrained)
        }
        return if (lease == null || now >= lease) AttachmentPolicy.Paused else level
    }

    fun finish(probe: ControlProbe, success: Boolean, ordinary: Boolean = false) {
        val renewal = when (probe) {
            permit -> { permit = null; true }
            heartbeat -> { heartbeat = null; false }
            else -> return // old loop or retired session
        }
        val now = clock()
        val duration = now - probe.started
        val queued = probe.queuedMS
        when {
            !success || duration >= 1000 -> {
                restrict(AttachmentPolicy.Paused)
                until = now + 2000
            }
            duration >= (if (renewal) 250 else 500) -> restrict(AttachmentPolicy.Limited)
            renewal && queued != null && queued > 50 -> restrict(AttachmentPolicy.Constrained)
            renewal && ordinary && level != AttachmentPolicy.Normal -> {
                if (queued == null || queued >= 20) healthy = 0 else healthy++
                if (healthy >= 3 && now >= until) {
                    level = AttachmentPolicy.entries[level.ordinal - 1]
                    healthy = 0
                }
            }
        }
    }
}

/** This bounds authorization waits, rate limiting, retries and IO together. A remote
 * reservation can expire earlier, and is checked independently on each request. */
internal suspend fun <T : Any> withinTransferLimit(block: suspend CoroutineScope.() -> T): T =
    withTimeoutOrNull(900_000, block) ?: invalid("CLIENT_NETWORK_TIMEOUT")

/** Shared per-direction budgets include retried network chunks. No burst credit. */
internal class AttachmentBandwidth(private val clock: () -> Long = { System.nanoTime() / 1_000_000 }) {
    private val queues = arrayOf(ArrayDeque<Any>(), ArrayDeque<Any>())
    private val next = LongArray(2) { clock() }
    @Volatile var policy = AttachmentPolicy.Normal
        @Synchronized set(value) {
            if (value == AttachmentPolicy.Paused && field != value) next.fill(clock() + 100)
            field = value
        }

    suspend fun acquire(bytes: Int, upload: Boolean, check: suspend () -> Unit = {}): Int {
        require(bytes in 1..NETWORK_CHUNK)
        val direction = if (upload) 0 else 1
        val queue = queues[direction]
        val entry = Any()
        synchronized(this) {
            verify(queue.size < 8, "ATTACHMENT_BUSY")
            queue.addLast(entry)
        }
        try {
            while (true) {
                currentCoroutineContext().ensureActive()
                // All waiters recheck their own permission, including those behind a paused request.
                check()
                currentCoroutineContext().ensureActive()
                val wait = synchronized(this@AttachmentBandwidth) {
                    val now = clock()
                    val remaining = next[direction] - now
                    if (policy == AttachmentPolicy.Paused || queue.first() !== entry) return@synchronized 25L
                    if (remaining > 0) return@synchronized minOf(remaining, 25L)
                    // Choose the range at admission time. The route can change while queued.
                    val rate = policy.kibPerSecond * 1024
                    val count = if (upload) bytes else minOf(bytes, policy.rangeKiB * 1024)
                    next[direction] = now + (count * 1000L + rate - 1) / rate
                    return count
                }
                delay(wait)
            }
        } finally { synchronized(this) { queue.remove(entry) } }
    }
}
