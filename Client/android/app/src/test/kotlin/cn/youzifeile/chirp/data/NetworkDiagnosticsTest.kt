package cn.youzifeile.chirp.data

import cn.youzifeile.chirp.media.ReleasedPlace
import cn.youzifeile.chirp.media.RoundKind
import kotlinx.coroutines.CancellationException
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class NetworkDiagnosticsTest {
    private val prior = EventRecorder.current
    private val records = mutableListOf<NetworkDetail>()
    private var now = 1000L
    private var consent = 1L

    @Before fun start() {
        EventRecorder.current = object : EventRecorder {
            override val generation get() = consent
            override fun recordEvent(event: LogEvent, outcome: LogOutcome?, error: String?, duration: Long?,
                                     status: Int?, expected: Long) = Unit
            override fun recordEvidence(detail: NetworkDetail, outcome: LogOutcome?, error: String?, expected: Long) {
                assertEquals(consent, expected)
                records.add(detail)
            }
        }
    }
    @After fun end() { EventRecorder.current = prior }

    @Test fun firstObservationSurvivesSimultaneousEventsCancellationAndFailedRelease() {
        val cases = listOf(EndSource.directoryStream, EndSource.signal, EndSource.user, EndSource.leaseExpired)
        for (first in cases) repeat(30) { run ->
            records.clear()
            val ending = FirstEnd { now }
            val before = now
            val original = ending.observe(first, if (first == EndSource.user) null else "CLIENT_NETWORK_FAILURE",
                local = first == EndSource.user)
            now += run % 2
            cases.forEach { assertSame(original, ending.observe(it, "GROUP_UNAVAILABLE")) }
            ending.report(true, before + 610)
            ending.report(false)
            val release = ReleaseProbe(original, { now })
            release.stopped()
            release.started()
            now += 11_230
            release.receipt(ReleasedPlace.absent, false)
            release.finish(Result.failure(ChirpException("ROOM_RELEASE_UNKNOWN")))
            val cause = records.filterIsInstance<NetworkDetail.End>().single()
            assertEquals(first, cause.source)
            assertEquals(first == EndSource.user, cause.local)
            assertEquals(610L, cause.remaining)
            assertEquals(run % 2L, cause.dispatch)
            val receipt = records.filterIsInstance<NetworkDetail.Release>().single()
            assertEquals(false, receipt.matched)
            assertEquals("false", receipt.json()["confirmed"].toString())
        }
    }

    @Test fun normalTimingUsesBoundedDenominatorsAndExceptionalTimingDoesNotInventMissingPoints() {
        val sample = SampleWindow(ControlKind.permit)
        fun request(duration: Long, delayed: Long = 0, old: Long? = null, queue: Long = 0, error: Exception? = null) {
            val probe = ControlProbe(ControlKind.permit, 1, { now }, now, now - delayed,
                old = old?.plus(now), round = RoundKind.rotate)
            probe.mark(ControlStep.ticket)
            probe.queue(Traffic())
            now += queue
            probe.mark(ControlStep.admission)
            now += duration - queue
            probe.finish(sample, error, if (error == null) null else EndSource.user)
        }
        repeat(122) { request(20) }
        request(249, delayed = 49, queue = 49, old = 550)
        assertTrue(records.isEmpty())
        request(250)
        request(50, delayed = 50)
        request(50, queue = 50)
        request(30, old = 330)
        request(5, error = CancellationException("private reason"))
        val events = records.filterIsInstance<NetworkDetail.Control>()
        assertEquals(5, events.size)
        val cancelled = events.last().json()
        assertEquals("\"user\"", cancelled["cancelledBy"].toString())
        assertFalse("headersMS" in cancelled || "private" in cancelled.toString())
        val summary = records.filterIsInstance<NetworkDetail.Summary>().single()
        assertEquals(128, summary.total)
        assertEquals(1, summary.cancellations)
        assertEquals(1, summary.slow)
        assertEquals(2, summary.medium)
        request(100)
        now += 60_000
        request(100)
        assertEquals(2, records.filterIsInstance<NetworkDetail.Summary>().size)
    }

    @Test fun unobservedStopsAndRequestsAreNotRecordedAsInstantaneous() {
        val observation = EndObservation(EndSource.service, null, now, true)
        ReleaseProbe(observation, { now }).finish(Result.failure(CancellationException()))
        val missing = records.single().json()
        assertFalse("localStopMS" in missing || "requestStartMS" in missing)
        ReleaseProbe(observation, { now }).apply {
            stopped()
            started()
            finish(Result.success(ReleasedPlace.absent))
        }
        assertEquals("0", records.last().json()["requestStartMS"].toString())
    }

    @Test fun heartbeatAndDirectoryKeepOnlyIndependentPeaksAndExceptionalDetails() {
        for (kind in listOf(ControlKind.heartbeat, ControlKind.targets, ControlKind.status, ControlKind.profiles)) {
            records.clear()
            val window = SampleWindow(kind)
            val load = Traffic()
            repeat(4) { i ->
                load.directory.set(6 - i)
                load.permits.set(if (i == 1) 1 else 0)
                load.transfers.set(if (i == 2) 1 else 0)
                val probe = ControlProbe(kind, i + 1L, { now }, now)
                probe.queue(load)
                now += if (i == 3) 50 else 1
                probe.mark(ControlStep.admission)
                probe.finish(window, null)
            }
            assertEquals(4L, (records.single() as NetworkDetail.Control).attempt)
            window.close()
            val summary = records.last() as NetworkDetail.Summary
            assertEquals(if (kind.directory) LogEvent.directorySummary else LogEvent.controlSummary, summary.event)
            assertEquals(4, summary.total)
            assertEquals(50L, summary.peakQueue)
            assertEquals(Traffic.Load(1, 0, 0, 6, true), summary.peaks)
            window.close()
            assertEquals(2, records.size)
        }
    }

    @Test fun concurrentDirectoryCallbacksPreserveCountsAndForgetOldPeaksOnClear() {
        val window = SampleWindow(ControlKind.status)
        window.add(checkNotNull(LogEpoch.capture()), now, 800, LogOutcome.succeeded, 600)
        consent++
        val epoch = checkNotNull(LogEpoch.capture())
        val threads = List(6) {
            kotlin.concurrent.thread { repeat(64) { window.add(epoch, now, 13, LogOutcome.succeeded, 2) } }
        }
        threads.forEach { it.join() }
        window.close()
        window.add(epoch, now, 1, LogOutcome.cancelled)
        val summaries = records.filterIsInstance<NetworkDetail.Summary>()
        assertEquals(listOf(128, 128, 128, 1), summaries.map { it.total })
        assertEquals(listOf(2L, 2L, 2L, null), summaries.map { it.peakQueue })
        assertEquals(1, summaries.last().cancellations)
    }

    @Test fun equalCostsAtDifferentStagesHaveDistinctOffsetsAndStopSources() {
        for (delay in listOf(250L, 750L, 2000L)) {
            for (stage in listOf(null, ControlStep.admission, ControlStep.writer, ControlStep.response,
                ControlStep.dispatch, ControlStep.nativeInstall)) {
                records.clear()
                val due = now
                if (stage == null) now += delay
                val probe = ControlProbe(ControlKind.permit, 1, { now }, now, due, now, due + 2000)
                for (step in ControlStep.entries) {
                    if (step == ControlStep.admission) probe.queue(Traffic())
                    if (step == stage) now += delay
                    probe.mark(step)
                }
                if (delay == 2000L) probe.stop = ControlStop.lease
                probe.finish(null, null)
                val detail = records.single() as NetworkDetail.Control
                assertEquals(delay, detail.done - detail.due)
                assertEquals(if (stage == null) delay else 0, detail.wake - detail.due)
                assertEquals(if (stage == ControlStep.admission) delay else 0L, detail.queued)
                val fields = detail.json()
                for (step in ControlStep.entries) {
                    val offset = if (stage != null && step >= stage) delay else 0L
                    assertEquals(offset, fields.getValue("${step.name}MS").toString().toLong())
                }
                assertEquals(ControlStop.lease.takeIf { delay == 2000L }, detail.stop)
            }
        }
        val expired = ControlProbe(ControlKind.permit, 1, { now }, now)
        now += 3000
        assertThrows(ChirpException::class.java) { expired.checkWriter() }
        assertEquals(ControlStop.budget, expired.stop)
    }

    @Test fun oldRequestsNeverWriteIntoAnotherConsentPeriodOrAfterClear() {
        val end = FirstEnd { now }
        val release = ReleaseProbe(end.observe(EndSource.directoryStream, "PRIVATE"), { now })
        val probe = ControlProbe(ControlKind.heartbeat, 1, { now }, now)
        val window = SampleWindow(ControlKind.event)
        window.add(checkNotNull(LogEpoch.capture()), now, 500, LogOutcome.succeeded)
        consent = 0
        val disabled = ControlProbe(ControlKind.permit, 2, { now }, now)
        consent = 3
        end.report(true)
        release.finish(Result.success(ReleasedPlace.admission))
        probe.finish(null, Exception())
        disabled.finish(null, Exception())
        window.flush()
        assertTrue(records.isEmpty())
    }

    @Test fun stagesShareOneClockAndEveryMeasurementUsesOffsets() {
        val probe = ControlProbe(ControlKind.permit, 12, { now }, now, now - 75, old = now + 2900)
        val traffic = Traffic()
        traffic.streams.set(4)
        traffic.heartbeats.set(1)
        traffic.directory.set(6)
        traffic.transfers.set(1)
        for (step in ControlStep.entries) {
            if (step == ControlStep.admission) probe.queue(traffic)
            now += 32
            probe.mark(step)
        }
        probe.ttl = 3000
        probe.finish(null, null)
        val data = records.single().json()
        assertEquals("-75", data["dueMS"].toString())
        assertEquals("32", data["queueMS"].toString())
        assertEquals("4", data["longStreams"].toString())
        assertEquals("6", data["directoryInFlight"].toString())
        assertEquals("true", data["transferring"].toString())
        assertEquals("3000", data["ttlMS"].toString())
        ControlStep.entries.forEachIndexed { index, step ->
            assertEquals(((index + 1) * 32).toString(), data[step.name + "MS"].toString())
        }
    }
}
