package cn.youzifeile.chirp.media

import cn.youzifeile.chirp.data.ChirpException
import cn.youzifeile.chirp.data.JoinProgress
import kotlinx.coroutines.*
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class JoinQueueTest {
    private fun queue(position: Int, retry: Long = 500, idle: Long = 4000) =
        QueueWait.parse(buildJsonObject {
            put("queue_position", position)
            put("retry_after_ms", retry)
            put("queue_idle_ms", idle)
        })

    @Test fun obeysBothBackoffsAndUsesOnlyTheLatestPosition() = runBlocking {
        val events = mutableListOf<JoinProgress>()
        val waits = mutableListOf<Long>()
        var attempts = 0
        val reply = awaitJoinTurn(30, { events.add(it) }, { 1 }, { waits.add(it) }) {
            when (++attempts) {
                1 -> throw ChirpException("JOIN_QUEUE_FULL", 429, 2)
                2 -> AdmissionReply("busy", wait = queue(1))
                3 -> AdmissionReply("busy", wait = queue(4, 750))
                else -> AdmissionReply("pending")
            }
        }
        assertEquals("pending", reply.status)
        assertEquals(listOf(2000L, 500L, 750L), waits)
        assertEquals(listOf(JoinProgress.Full(2, 30), JoinProgress.Waiting(1, 30), JoinProgress.Waiting(4, 30)), events)
    }

    @Test fun onlyAnExplicitQueueResponseAllowsAnotherPrepare() = runBlocking {
        for (error in listOf(ChirpException("MAINTENANCE_ACTIVE", 503), ChirpException("ADMISSION_EXPIRED", 409),
            ChirpException("RATE_LIMITED", 429), ChirpException("JOIN_QUEUE_FULL", 429, 30))) {
            val failed = runCatching {
                awaitJoinTurn(30, { fail() }, { 1 }, { fail() }) { throw error }
            }
            assertSame(error, failed.exceptionOrNull())
        }
        for (position in listOf(0, 65)) assertThrows(ChirpException::class.java) { queue(position) }
        for (retry in listOf(0L, 4000L, Long.MAX_VALUE)) assertThrows(ChirpException::class.java) { queue(1, retry) }
        val failed = runCatching { awaitJoinTurn(30, {}, { 1 }) { AdmissionReply("busy") } }
        assertEquals("INVALID_GROUP", (failed.exceptionOrNull() as ChirpException).code)
    }

    @Test fun cancellationAndExpiryStopPollingAndDiscardLatePromotion() = runBlocking {
        var attempts = 0
        var now = 1L
        val expired = runCatching {
            awaitJoinTurn(2, {}, { now }, { now++ }) { attempts++; AdmissionReply("busy", wait = queue(3)) }
        }
        assertEquals("JOIN_WAIT_TIMEOUT", (expired.exceptionOrNull() as ChirpException).code)
        assertEquals(1, attempts)
        val waiting = launch(start = CoroutineStart.UNDISPATCHED) {
            awaitJoinTurn(30, {}, { 1 }, { awaitCancellation() }) { attempts++; AdmissionReply("busy", wait = queue(1)) }
            fail()
        }
        waiting.cancelAndJoin()
        assertEquals(2, attempts)
        val late = launch(start = CoroutineStart.UNDISPATCHED) {
            awaitJoinTurn(30, { fail() }, { 1 }) {
                currentCoroutineContext().cancel()
                AdmissionReply("pending")
            }
            fail()
        }
        late.join()
        assertTrue(late.isCancelled)
    }
}
