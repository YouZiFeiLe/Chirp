package cn.youzifeile.chirp.data

import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull

/** A single admission covers the entire stream, including receipt of END_STREAM
 * or its own cancellation. Neither SETTINGS nor priority retires a live stream. */
internal class StreamAdmission(private val clock: () -> Long = { System.nanoTime() / 1_000_000 }) {
    private class Waiter(val path: String, val since: Long, val deadline: Long, val long: Boolean) {
        val ready = CompletableDeferred<Unit>()
        var owns = false
        var stalledPermit = false
        val room = long && path != "/events"
        val priority = when (path) {
            "/room/group/permit", "/room/heartbeat", "/room/leave" -> 0
            "/status", "/status/targets", "/room/group/chat" -> 2
            "/profiles", "/profile/avatar", "/files/catalog", "/files/ticket" -> 4
            else -> if (long || path.startsWith("/room/group/")) 1 else 3
        }
        val control = !long && priority <= 1
        fun rank(now: Long): Int = when {
            priority == 0 && deadline - now <= 100 -> -2
            now - since >= 1000 -> -1
            else -> priority
        }
    }

    private val waiting = mutableListOf<Waiter>()
    private var closed = false
    private var limit = 32
    private var used = 0
    private var longStreams = 0
    private var roomStreams = 0
    private var ordinary = 0
    private var stalledPermits = 0

    fun negotiated(maxStreams: Int) = change { limit = maxStreams.coerceIn(0, 32) }

    fun close() {
        val pending = synchronized(this) {
            closed = true
            waiting.toList().also { waiting.clear() }
        }
        pending.forEach { it.ready.completeExceptionally(ChirpException("TUNNEL_CLOSED")) }
    }

    private fun allowed(item: Waiter): Boolean {
        if (item.long) return longStreams + 1 < limit // always allow room for a short request
        if (item.control || roomStreams == 0) return true
        if (item.priority == 4 && stalledPermits > 0 && ordinary > 0) return false
        val short = limit - longStreams
        // At very small limits, let all classes compete for the last slot.
        return ordinary < short - minOf(4, short / 2)
    }

    /** Dispatch outside the lock. An undispatched caller may immediately release
     * or cancel a slot, including between assignment and resuming await(). */
    private inline fun change(update: () -> Unit) {
        val grants = synchronized(this) {
            update()
            if (closed || waiting.isEmpty() || used >= limit) return
            val now = clock()
            val order = compareBy<Waiter>({ it.rank(now) }, { it.deadline }, { it.since })
            buildList {
                while (used < limit && waiting.isNotEmpty()) {
                    val item = waiting.asSequence().filter(::allowed).minWithOrNull(order) ?: break
                    waiting.remove(item)
                    item.owns = true
                    if (item.path == "/room/group/permit" && now - item.since > 50) {
                        item.stalledPermit = true
                        stalledPermits++
                    }
                    used++
                    if (item.long) longStreams++ else if (!item.control) ordinary++
                    if (item.room) roomStreams++
                    add(item)
                }
            }
        }
        grants.forEach { it.ready.complete(Unit) }
    }

    suspend fun <T> run(path: String, long: Boolean = false, budget: Long? = null, block: suspend () -> T): T {
        val context = currentCoroutineContext()
        context.ensureActive()
        val now = clock()
        val item = Waiter(path, now, now + (budget ?: 30_000L).coerceIn(0L, 30_000L), long)
        change {
            verify(!closed, "TUNNEL_CLOSED")
            verify(waiting.size < if (item.control) 72 else 64, "BUSY")
            waiting.add(item)
        }
        try {
            when {
                path == "/room/group/chat" && budget != null ->
                    withTimeoutOrNull(budget) { item.ready.await() } ?: invalid("RECIPIENTS_CHANGED")
                long -> withTimeoutOrNull(30_000L) { item.ready.await() } ?: invalid("CLIENT_NETWORK_TIMEOUT")
                else -> item.ready.await()
            }
            context.ensureActive()
            verify(!synchronized(this) { closed }, "TUNNEL_CLOSED")
            return block()
        } finally {
            change {
                if (item.owns) {
                    used--
                    if (item.stalledPermit) stalledPermits--
                    if (item.long) longStreams-- else if (!item.control) ordinary--
                    if (item.room) roomStreams--
                } else waiting.remove(item)
            }
        }
    }
}

/** Sealing consumes a sender step. Revalidate its original audience on the
 * actor after admission, then use only a cancellation bit and clock in I/O. */
internal class ChatSubmission(private val until: Long, private val elapsed: () -> Long, private val current: () -> Boolean) :
    AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<ChatSubmission>
    @Volatile private var retired = false
    val budget get() = until - elapsed()
    fun retire() { retired = true }
    fun recheck() { if (!current()) retire() }
    fun checkWriter() = verify(!retired && budget > 0, "RECIPIENTS_CHANGED")
}
