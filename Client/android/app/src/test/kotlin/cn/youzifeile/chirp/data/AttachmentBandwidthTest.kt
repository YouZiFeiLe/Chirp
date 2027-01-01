package cn.youzifeile.chirp.data

import java.io.IOException
import kotlinx.coroutines.*
import okio.Buffer
import okio.ForwardingSink
import okio.buffer
import kotlinx.coroutines.test.*
import org.junit.Assert.*
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class AttachmentBandwidthTest {
    @Test fun controlLatencyIncludesQueueingAndIdleLeaseTimeAndRecoversOneStepPerThreeGoodGrants() {
        var now = 0L
        val pressure = AttachmentPressure { now }
        fun current() = pressure.current(now + 3000)
        fun start() = ControlProbe(ControlKind.permit, 1, { now }, now).also {
            pressure.beginPermit(it)
            it.queue(Traffic())
        }
        fun grant(elapsed: Int, queued: Int = 0, ordinary: Boolean = true, ok: Boolean = true) {
            val probe = start()
            now += queued
            probe.mark(ControlStep.admission)
            now += elapsed - queued
            pressure.finish(probe, ok, ordinary)
        }
        val old = start()
        now = 50
        assertEquals(AttachmentPolicy.Normal, current())
        now++
        assertEquals(AttachmentPolicy.Constrained, current())
        now = 250
        assertEquals(AttachmentPolicy.Limited, current())
        now = 1000
        assertEquals(AttachmentPolicy.Paused, current())
        pressure.finish(old, true, true)
        repeat(3) { grant(90) }
        assertEquals(AttachmentPolicy.Paused, current())
        now += 2000
        grant(90, 20)
        repeat(3) { grant(90, ordinary = false) }
        assertEquals(AttachmentPolicy.Paused, current())
        for (step in listOf(AttachmentPolicy.Limited, AttachmentPolicy.Constrained, AttachmentPolicy.Normal)) {
            val previous = current()
            repeat(2) { grant(249, 19); assertEquals(previous, current()) }
            grant(249, 19)
            assertEquals(step, current())
        }
        val beat = ControlProbe(ControlKind.heartbeat, 1, { now }, now)
        pressure.beginHeartbeat(beat)
        now += 499
        assertEquals(AttachmentPolicy.Normal, current())
        now++
        pressure.finish(beat, true)
        assertEquals(AttachmentPolicy.Limited, current())
        repeat(3) { grant(90) }
        assertEquals(AttachmentPolicy.Constrained, current())
        assertEquals(AttachmentPolicy.Paused, pressure.current(now + 1000))
        assertEquals(AttachmentPolicy.Paused, pressure.current(null))
        repeat(3) { grant(50) }
        assertEquals(AttachmentPolicy.Limited, current())
        val stale = start()
        pressure.retirePermit()
        pressure.finish(stale, false)
        assertEquals(AttachmentPolicy.Limited, current())
        grant(10, ok = false)
        assertEquals(AttachmentPolicy.Paused, current())
    }

    @Test fun fourDownloadsAndAnUploadUseIndependentLimitedBudgetsWithoutACatchUpBurst() = runTest {
        val budget = AttachmentBandwidth { testScheduler.currentTime }
        budget.policy = AttachmentPolicy.Limited
        val downloads = List(4) { async {
            assertEquals(32 * 1024, budget.acquire(NETWORK_CHUNK, false))
            testScheduler.currentTime
        } }
        assertEquals(UPLOAD_SLICE, budget.acquire(UPLOAD_SLICE, true))
        assertEquals(0L, testScheduler.currentTime)
        budget.acquire(UPLOAD_SLICE, true)
        assertEquals(125L, testScheduler.currentTime)
        assertEquals(listOf(0L, 125L, 250L, 375L), downloads.awaitAll().sorted())
        advanceTimeBy(5000)
        budget.acquire(UPLOAD_SLICE, false)
        budget.acquire(UPLOAD_SLICE, false)
        assertEquals(5500L, testScheduler.currentTime)
    }

    @Test fun onePutRechecksEachSliceAndStopsWithoutRewritingBufferedBytes() = runBlocking {
        val data = ByteArray(NETWORK_CHUNK) { (it % 251).toByte() }
        for (mode in listOf("complete", "cancel", "revoke", "pause")) {
            val job = Job()
            val budget = AttachmentBandwidth()
            val writes = mutableListOf<Long>()
            val output = Buffer()
            val first = CompletableDeferred<Unit>()
            val sink = object : ForwardingSink(output) {
                override fun write(source: Buffer, byteCount: Long) {
                    super.write(source, byteCount)
                    writes.add(byteCount)
                    if (writes.size == 1) {
                        if (mode == "cancel") job.cancel()
                        if (mode == "pause") budget.policy = AttachmentPolicy.Paused
                        first.complete(Unit)
                    }
                }
            }.buffer()
            budget.acquire(UPLOAD_SLICE, true)
            val body = UploadBody(data, budget, job) {
                if (mode == "revoke" && writes.isNotEmpty()) invalid("ATTACHMENT_CLEARED")
            }
            assertTrue(body.isOneShot())
            assertEquals(data.size.toLong(), body.contentLength())
            val sent = async(Dispatchers.IO) { runCatching { body.writeTo(sink) } }
            withTimeout(3000) { first.await() }
            if (mode == "pause") {
                delay(50)
                assertFalse(sent.isCompleted)
                assertEquals(UPLOAD_SLICE.toLong(), output.size)
                budget.policy = AttachmentPolicy.Normal
            }
            val result = withTimeout(3000) { sent.await() }
            assertTrue(writes.all { it in 1L..UPLOAD_SLICE.toLong() })
            if (mode == "cancel" || mode == "revoke") {
                assertTrue(result.exceptionOrNull() is IOException)
                if (mode == "revoke") assertEquals("ATTACHMENT_CLEARED", (body.failure as ChirpException).code)
                assertArrayEquals(data.copyOf(UPLOAD_SLICE), output.readByteArray())
            } else {
                result.getOrThrow()
                assertEquals(32, writes.size)
                assertArrayEquals(data, output.readByteArray())
            }
            job.cancel()
        }
    }

    @Test fun totalDeadlineIncludesAuthorizationWaitsAndDoesNotSwallowEarlierCancellation() = runTest {
        val error = runCatching {
            withinTransferLimit {
                delay(899_500)
                delay(1_000)
                error("expired transfer proceeded")
            }
        }.exceptionOrNull()
        assertEquals("CLIENT_NETWORK_TIMEOUT", (error as? ChirpException)?.code)
        assertTrue(checkNotNull(error).let { it is ChirpException && it.retryTransfer })
        assertEquals(900_000L, testScheduler.currentTime)
        val user = async { withinTransferLimit { delay(20_000); true } }
        runCurrent()
        user.cancelAndJoin()
        assertTrue(user.isCancelled)
        assertEquals(900_000L, testScheduler.currentTime)
    }

    @Test fun queuedRangeUsesNewVoiceBudgetAndRetriesShareTheDirection() = runTest {
        val budget = AttachmentBandwidth { testScheduler.currentTime }
        assertEquals(128 * 1024, budget.acquire(NETWORK_CHUNK, false))
        val queued = async { budget.acquire(NETWORK_CHUNK, false) }
        runCurrent()
        assertFalse(queued.isCompleted)
        budget.policy = AttachmentPolicy.Constrained
        assertEquals(64 * 1024, queued.await())
        assertEquals(16L, testScheduler.currentTime)
        assertEquals(64 * 1024, budget.acquire(64 * 1024, false))
        assertEquals(141L, testScheduler.currentTime)
        assertEquals(9, budget.acquire(9, false))
        assertEquals(266L, testScheduler.currentTime)
    }

    @Test fun pausingClearsOldPacingDebtButDoesNotBankCredit() = runTest {
        val budget = AttachmentBandwidth { testScheduler.currentTime }
        budget.policy = AttachmentPolicy.Constrained
        assertEquals(NETWORK_CHUNK, budget.acquire(NETWORK_CHUNK, true))
        budget.policy = AttachmentPolicy.Paused
        val next = async { budget.acquire(NETWORK_CHUNK, true) }
        advanceTimeBy(50)
        budget.policy = AttachmentPolicy.Normal
        assertEquals(NETWORK_CHUNK, next.await())
        assertEquals(100L, testScheduler.currentTime)
        advanceTimeBy(5_000)
        budget.acquire(NETWORK_CHUNK, true)
        budget.acquire(NETWORK_CHUNK, true)
        assertEquals(5_225L, testScheduler.currentTime)
    }

    @Test fun pausedTransferRechecksItsMediaPermit() = runTest {
        val budget = AttachmentBandwidth { testScheduler.currentTime }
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

    @Test fun queuedDownloadsCheckRevocationIndependentlyAndFreeCancelledSlots() = runTest {
        val budget = AttachmentBandwidth { testScheduler.currentTime }
        budget.policy = AttachmentPolicy.Paused
        val first = async { budget.acquire(1024, upload = false) }
        var permission = true
        val later = async {
            runCatching { budget.acquire(1024, upload = false) { verify(permission, "GROUP_LEASE_LOST") } }
        }
        val rest = List(6) { async { budget.acquire(1024, upload = false) } }
        runCurrent()
        rejects("ATTACHMENT_BUSY") { budget.acquire(1024, upload = false) }
        permission = false
        advanceTimeBy(26)
        assertEquals("GROUP_LEASE_LOST", (later.await().exceptionOrNull() as? ChirpException)?.code)
        assertFalse(first.isCompleted)
        first.cancelAndJoin()
        rest.forEach { it.cancelAndJoin() }
        budget.policy = AttachmentPolicy.Normal
        assertEquals(37, budget.acquire(37, upload = false))
    }

    @Test fun directionsHaveSeparateBudgetsAndPausedRequestsAreCancellable() = runTest {
        val budget = AttachmentBandwidth { testScheduler.currentTime }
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
