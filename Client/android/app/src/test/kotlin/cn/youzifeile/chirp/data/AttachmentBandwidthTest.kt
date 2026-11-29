package cn.youzifeile.chirp.data

import kotlinx.coroutines.*
import kotlinx.coroutines.test.*
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class AttachmentBandwidthTest {
    @Test fun pausedTransferRechecksItsMediaPermit() = runTest {
        val budget = AttachmentBandwidth({ testScheduler.currentTime }, { delay(it) })
        budget.policy = AttachmentPolicy.Paused
        var permitted = true
        val waiting = async {
            runCatching { budget.acquire(64 * 1024, upload = false) { verify(permitted, "GROUP_LEASE_LOST") } }
        }
        runCurrent()
        permitted = false
        advanceTimeBy(30)
        assertTrue(waiting.isCompleted)
        assertEquals("GROUP_LEASE_LOST", (waiting.await().exceptionOrNull() as? ChirpException)?.code)
    }

    @Test fun directionsHaveSeparateBudgetsAndPausedRequestsAreCancellable() = runTest {
        val budget = AttachmentBandwidth({ testScheduler.currentTime }, { delay(it) })
        budget.policy = AttachmentPolicy.Constrained
        budget.acquire(NETWORK_CHUNK, true)
        budget.acquire(NETWORK_CHUNK, false)
        assertEquals(0, testScheduler.currentTime)
        budget.acquire(NETWORK_CHUNK, true)
        assertEquals(2000, testScheduler.currentTime)
        budget.policy = AttachmentPolicy.Paused
        var sent = false
        val pending = launch { budget.acquire(NETWORK_CHUNK, false); sent = true }
        advanceTimeBy(3000); assertFalse(sent)
        pending.cancelAndJoin()
        budget.policy = AttachmentPolicy.Normal
        budget.acquire(NETWORK_CHUNK, false)
        assertFalse(sent)
    }
}
