package cn.youzifeile.chirp.data

import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first

/** Only a denial from the conditional login POST gets recovery-specific feedback.
 * A challenge, /me or authorization failure keeps its original meaning. */
internal fun Exception.recoveryFailure(): Exception =
    if (this is ConditionalLoginDenied) ChirpException("LOGIN_RECOVERY_DENIED", status) else this

/** Main-dispatcher gate for a single recovery. Restart only unauthenticated or continuity-bound work.
 * A user-presence prompt owns focus itself and must never be replayed by this gate. */
internal class ForegroundRecovery {
    private class Paused : CancellationException()
    private val foreground = MutableStateFlow(false)
    private var attempt: Job? = null
    val active get() = foreground.value

    fun pause() {
        foreground.value = false
        attempt?.cancel(Paused())
    }
    fun resume() { foreground.value = true }

    private suspend fun <T> runAttempt(block: suspend () -> T): T = supervisorScope {
        check(attempt == null)
        val job = async(start = CoroutineStart.LAZY) { block() }
        attempt = job
        try { job.await() }
        finally { attempt = null }
    }

    suspend fun <T> runWhileActive(paused: () -> Unit = {}, block: suspend () -> T): T {
        while (true) {
            foreground.first { it }
            try { return runAttempt(block) }
            catch (_: Paused) {
                currentCoroutineContext().ensureActive()
                paused()
            }
        }
    }

    /** The initial foreground and clock waits precede the silent attempt budget.
     * A pause may cancel an in-flight challenge but cannot reset this budget,
     * produce a third attempt or replay an already accepted sign-in. */
    suspend fun restore(
        elapsed: () -> Long, probe: RecoveryProbe, signed: () -> Boolean,
        synchronize: suspend () -> Unit, attempt: suspend (deadline: Long) -> Unit,
    ) {
        var deadline: Long? = null
        var retryAt = 0L
        var tries = 0
        runWhileActive(paused = {
            probe.report(LogOutcome.cancelled)
            probe.enter(RecoveryStage.foreground)
        }) {
            if (signed()) return@runWhileActive
            probe.enter(RecoveryStage.clock)
            synchronize()
            currentCoroutineContext().ensureActive()
            val end = deadline ?: (elapsed() + 8_000).also { deadline = it }
            withTimeout(end - elapsed()) {
                while (true) {
                    delay(retryAt - elapsed())
                    ensureActive()
                    verify(tries < 2 && elapsed() < end, "CLIENT_NETWORK_TIMEOUT")
                    probe.enter(RecoveryStage.identity)
                    tries++
                    try {
                        attempt(end)
                        return@withTimeout
                    } catch (e: Exception) {
                        ensureActive()
                        if (!e.interruption || tries == 2) throw e
                        probe.report(LogOutcome.failed, e.clientFailure().code)
                        retryAt = elapsed() + 400
                    }
                }
            }
        }
    }

    /** Called after the original window accepted the credential. On a subsequent
     * pause, release that unlocked key and require a new, explicit sign-in. */
    suspend fun <T> runUnlocked(block: suspend () -> T): T {
        currentCoroutineContext().ensureActive()
        verify(foreground.value, "UNLOCK_CANCELLED")
        try { return runAttempt(block) }
        catch (_: Paused) {
            currentCoroutineContext().ensureActive()
            invalid("UNLOCK_CANCELLED")
        }
    }
}
