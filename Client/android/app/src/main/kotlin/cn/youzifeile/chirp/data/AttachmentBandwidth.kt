package cn.youzifeile.chirp.data

import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal enum class AttachmentPolicy { Normal, Constrained, Paused }

/** Shared per-direction budgets include retried network chunks. No burst credit. */
internal class AttachmentBandwidth(private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
    private val sleep: suspend (Long) -> Unit = { delay(it) }) {
    @Volatile var policy = AttachmentPolicy.Normal
    private val locks = arrayOf(Mutex(), Mutex())
    private val next = longArrayOf(0, 0)
    val downloadBurstBytes: Int get() = if (policy == AttachmentPolicy.Normal) 128 * 1024 else 64 * 1024

    suspend fun acquire(bytes: Int, upload: Boolean, check: () -> Unit = {}) {
        require(bytes in 1..NETWORK_CHUNK)
        val direction = if (upload) 0 else 1
        locks[direction].withLock {
            while (true) {
                check()
                val current = policy
                val now = clock()
                val wait = next[direction] - now
                if (current != AttachmentPolicy.Paused && wait <= 0) {
                    val rate = if (current == AttachmentPolicy.Constrained) 512 * 1024 else 8 * 1024 * 1024
                    next[direction] = now + (bytes * 1000L + rate - 1) / rate
                    return
                }
                sleep(if (current == AttachmentPolicy.Paused) 25 else minOf(wait, 25))
            }
        }
    }
}
