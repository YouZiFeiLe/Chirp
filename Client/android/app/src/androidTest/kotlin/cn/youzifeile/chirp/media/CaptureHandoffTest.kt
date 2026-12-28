package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.ChirpException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class CaptureHandoffTest {
    @Test fun onlyANewReaderCallbackCanCompleteStartupAndItNeverAuthorizesAudio() = runBlocking {
        val capture = CaptureHandoff()
        fun emptyRead() = capture.accept(0, 1, 0, 0L)
        assertFalse(emptyRead())
        val ready = async(start = CoroutineStart.UNDISPATCHED) { capture.blockUntilRead(3_000) }
        assertFalse(ready.isCompleted)
        assertFalse(emptyRead())
        ready.await()
        assertFalse(capture.receivingFreshAudio)

        val cancelled = async(start = CoroutineStart.UNDISPATCHED) {
            runCatching { capture.blockUntilRead(3_000) }.exceptionOrNull()
        }
        capture.stop()
        assertFalse(emptyRead())
        assertEquals("GROUP_LEASE_LOST", (cancelled.await() as? ChirpException)?.code)
        assertFalse(capture.receivingFreshAudio)
    }
}
