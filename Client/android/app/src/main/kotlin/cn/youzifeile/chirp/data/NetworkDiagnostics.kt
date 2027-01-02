package cn.youzifeile.chirp.data

import cn.youzifeile.chirp.media.ReleasedPlace
import cn.youzifeile.chirp.media.RoundKind
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

// No callback accepts an event field, a path or a device identifier. Errors are
// passed separately through ClientLog.safeError, never copied into details here.
internal enum class EndSource {
    user, switching, logout, task, systemAudio, service, media, signal, roomStream,
    heartbeat, permit, leaseExpired, roundExpired, authorization, group, directoryStream,
    directory, tunnel, wake, identity, unknown
}

internal enum class RecoveryStage { foreground, clock, identity, tunnel, conditionalLogin, activation, unlock, restored }
internal enum class ControlKind(val directory: Boolean = false) {
    permit, heartbeat, targets(true), status(true), profiles(true), event
}
internal enum class ControlStep { ticket, admission, writer, headers, response, dispatch, validate, nativeInstall, commit }
internal enum class ControlStop { budget, lease, round, authorization, replaced, closed, cancelled, failed }
internal enum class OrderedEvent { state, switch, pair, chat, other }

internal class LogEpoch private constructor(private val recorder: EventRecorder, private val epoch: Long) {
    companion object {
        fun capture(): LogEpoch? {
            val recorder = EventRecorder.current ?: return null
            val epoch = recorder.generation
            return if (epoch == 0L) null else LogEpoch(recorder, epoch)
        }
    }
    val current get() = recorder === EventRecorder.current && epoch == recorder.generation
    fun same(other: LogEpoch?) = other?.recorder === recorder && other.epoch == epoch
    fun elapsed() = recorder.elapsedMS()
    fun record(detail: NetworkDetail, outcome: LogOutcome? = null, error: String? = null) {
        if (current) recorder.recordEvidence(detail, outcome, error, epoch)
    }
}

internal data class EndObservation(
    val source: EndSource, val code: String?, val at: Long, val local: Boolean,
    val epoch: LogEpoch? = LogEpoch.capture(),
    // Preserve transport evidence before clientFailure maps a clean stream EOF to a generic IO error.
    val network: Boolean = false,
)

/** Shared by the IO observer and the owning actor. Cancellation of a sibling
 * must not replace the first observed cause, even with logging disabled. */
internal class FirstEnd(private val elapsed: () -> Long) {
    private val first = AtomicReference<EndObservation?>()
    private val reported = AtomicBoolean()
    val cause get() = first.get()
    fun observe(source: EndSource, code: String? = null, local: Boolean = false, network: Boolean = false) =
        observe(EndObservation(source, code, elapsed(), local, network = network))
    fun observe(value: EndObservation): EndObservation {
        first.compareAndSet(null, value)
        return checkNotNull(cause)
    }
    fun report(admitted: Boolean? = null, lease: Long? = null, foreground: Boolean? = null) {
        val end = cause ?: return
        if (!reported.compareAndSet(false, true)) return
        end.epoch?.record(NetworkDetail.End(end.source, end.local, admitted, lease?.minus(end.at),
            (elapsed() - end.at).coerceAtLeast(0), foreground), error = end.code)
    }
}

/** Delivered on the IO side of the dispatcher hop, before actor cleanup. */
internal class StreamFailure(val observed: (Exception) -> Unit) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<StreamFailure>
}

internal class ReleaseProbe(private val end: EndObservation, private val elapsed: () -> Long, private val attempt: Int = 1) {
    private val epoch = if (attempt == 1) end.epoch else LogEpoch.capture()
    private var local: Long? = null
    private var request: Long? = null
    private var kind: ReleasedPlace? = null
    private var matched: Boolean? = null
    fun stopped(at: Long = elapsed()) { local = at - end.at }
    fun started() { request = elapsed() - end.at }
    fun receipt(value: ReleasedPlace?, match: Boolean) { kind = value; matched = match }
    fun finish(result: Result<ReleasedPlace>) {
        epoch?.record(NetworkDetail.Release(attempt, local, request, elapsed() - end.at, kind, matched),
            if (result.isSuccess) LogOutcome.succeeded else LogOutcome.failed,
            (result.exceptionOrNull() as? Exception)?.clientFailure()?.code)
    }
}

internal class RecoveryProbe(private val elapsed: () -> Long, private val foreground: () -> Boolean) :
    AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<RecoveryProbe>
    private val epoch = LogEpoch.capture()
    private var stage = RecoveryStage.foreground
    private var start = elapsed()
    private var attempts = 0
    private var reported = false
    var conditionalStatus: Int? = null
    fun enter(next: RecoveryStage) {
        if (!reported) report(LogOutcome.succeeded)
        reported = false
        stage = next
        start = elapsed()
        if (next == RecoveryStage.identity) attempts++
        if (next == RecoveryStage.identity || next == RecoveryStage.conditionalLogin) conditionalStatus = null
    }
    fun report(outcome: LogOutcome, error: String? = null, confirmation: Boolean = false) {
        if (reported) return
        reported = true
        epoch?.record(NetworkDetail.Recovery(stage, foreground(), attempts, confirmation || stage == RecoveryStage.unlock,
            elapsed() - start, conditionalStatus), outcome, error)
    }
}

internal class Traffic {
    val permits = AtomicInteger()
    val heartbeats = AtomicInteger()
    val streams = AtomicInteger()
    val directory = AtomicInteger()
    val transfers = AtomicInteger()
    fun snapshot() = Load(permits.get(), heartbeats.get(), streams.get(), directory.get(), transfers.get() > 0)
    data class Load(val permits: Int, val heartbeats: Int, val streams: Int, val directory: Int, val transfer: Boolean) {
        fun write(out: JsonObjectBuilder) = with(out) {
            put("permitsInFlight", permits)
            put("heartbeatsInFlight", heartbeats)
            put("longStreams", streams)
            put("directoryInFlight", directory)
            put("transferring", transfer)
        }
    }
}

internal inline fun <T> AtomicInteger?.counted(block: () -> T): T {
    this?.incrementAndGet()
    try { return block() } finally { this?.decrementAndGet() }
}

internal sealed class NetworkDetail(val event: LogEvent) {
    abstract fun json(errorCode: String? = null): JsonObject

    class Rejoin(val cause: EndSource, val attempt: Int, val loginRestored: Boolean, val elapsed: Long) :
        NetworkDetail(LogEvent.rejoin) {
        override fun json(errorCode: String?) = buildJsonObject {
            put("cause", cause.name)
            put("attempt", attempt)
            put("loginRestored", loginRestored)
            put("elapsedMS", elapsed)
        }
    }

    class End(val source: EndSource, val local: Boolean, val admitted: Boolean?, val remaining: Long?,
              val dispatch: Long, val foreground: Boolean?) :
        NetworkDetail(if (admitted == null) LogEvent.sessionEnded else LogEvent.ended) {
        override fun json(errorCode: String?) = buildJsonObject {
            put("source", source.name)
            put("localFirst", local)
            errorCode?.let { put("failure", it) }
            admitted?.let { put("admitted", it) }
            remaining?.let { put("oldRemainingMS", it) }
            put("dispatchMS", dispatch)
            foreground?.let { put("foreground", it) }
        }
    }

    class Release(val attempt: Int, val local: Long?, val request: Long?, val elapsed: Long,
                  val receipt: ReleasedPlace?, val matched: Boolean?) : NetworkDetail(LogEvent.release) {
        override fun json(errorCode: String?) = buildJsonObject {
            put("attempt", attempt)
            local?.let { put("localStopMS", it) }
            request?.let { put("requestStartMS", it) }
            put("elapsedMS", elapsed)
            receipt?.let { put("receipt", it.name) }
            matched?.let { put("matched", it) }
            put("confirmed", receipt != null && matched == true)
        }
    }

    class Recovery(val stage: RecoveryStage, val foreground: Boolean, val attempts: Int,
                   val confirmation: Boolean, val elapsed: Long, val conditionalStatus: Int?) :
        NetworkDetail(LogEvent.recoveryResult) {
        override fun json(errorCode: String?) = buildJsonObject {
            put("stage", stage.name)
            put("foreground", foreground)
            put("attempts", attempts)
            put("confirmationRequired", confirmation)
            put("elapsedMS", elapsed)
            conditionalStatus?.let { put("conditionalStatus", it) }
        }
    }

    class Control(
        val kind: ControlKind, val attempt: Long, val round: RoundKind?, val wake: Long, val due: Long,
        val started: Long, val done: Long, val old: Long?, val ttl: Long?, val step: ControlStep?,
        val stop: ControlStop?, val cancelledBy: EndSource?, val load: Traffic.Load?, val queued: Long?,
        private val points: LongArray,
    ) : NetworkDetail(when (kind) {
        ControlKind.permit -> LogEvent.permitTiming
        ControlKind.heartbeat -> LogEvent.heartbeatTiming
        else -> LogEvent.directoryTiming
    }) {
        override fun json(errorCode: String?) = buildJsonObject {
            put("kind", kind.name)
            put("attempt", attempt)
            round?.let { put("roundKind", it.name) }
            // Offsets from ticket start. Wall time, boot time and absent probes are never exported.
            put("dueMS", due - started)
            put("wakeMS", wake - started)
            put("elapsedMS", done - started)
            old?.let { put("oldRemainingMS", it - done) }
            ttl?.let { put("ttlMS", it) }
            queued?.let { put("queueMS", it) }
            step?.let { put("failedAt", it.name) }
            stop?.let { put("stop", it.name) }
            cancelledBy?.let { put("cancelledBy", it.name) }
            load?.write(this)
            for (point in ControlStep.entries) {
                val stamp = points[point.ordinal]
                if (stamp >= 0) put("${point.name}MS", stamp - started)
            }
        }
    }

    class Wait(val attempt: Long, val kind: OrderedEvent, val queue: Long, val applied: Long,
               val nextRead: Long, val load: Traffic.Load?) : NetworkDetail(LogEvent.eventWait) {
        override fun json(errorCode: String?) = buildJsonObject {
            put("attempt", attempt)
            put("kind", kind.name)
            put("queueMS", queue)
            put("appliedMS", applied)
            put("nextReadMS", nextRead)
            load?.write(this)
        }
    }

    class Summary(val kind: ControlKind, val total: Int, val medium: Int, val slow: Int, val failures: Int,
                  val cancellations: Int, val maximum: Long, val peakQueue: Long?, val peaks: Traffic.Load?) :
        NetworkDetail(if (kind.directory) LogEvent.directorySummary else LogEvent.controlSummary) {
        override fun json(errorCode: String?) = buildJsonObject {
            put("kind", kind.name)
            put("count", total)
            put("atLeast100MS", medium)
            put("atLeast250MS", slow)
            put("failed", failures)
            put("cancelled", cancellations)
            put("maxMS", maximum)
            peakQueue?.let { put("maxQueueMS", it) }
            peaks?.let {
                put("peakPermits", it.permits)
                put("peakHeartbeats", it.heartbeats)
                put("peakLongStreams", it.streams)
                put("peakDirectory", it.directory)
                put("anyTransfer", it.transfer)
            }
        }
    }
}

// Only counts survive a successful probe. No growing lists or per-frame writes.
// Flush on the first bound reached, on teardown, or discard on consent change.
internal class SampleWindow(private val kind: ControlKind) {
    private var owner: LogEpoch? = null
    private var begin = 0L
    private var total = 0
    private var medium = 0
    private var slow = 0
    private var failures = 0
    private var cancellations = 0
    private var maximum = 0L
    private var peakQueue: Long? = null
    private var peaks: Traffic.Load? = null
    private var closed = false

    // Directory checks run concurrently. Each peak is independent, never a
    // fabricated snapshot of requests supposedly all active at the same time.
    @Synchronized fun add(epoch: LogEpoch, now: Long, duration: Long, outcome: LogOutcome,
                          queued: Long? = null, load: Traffic.Load? = null) {
        if (!epoch.current) return
        if (!epoch.same(owner)) reset()
        if (total > 0 && now - begin >= 60_000) flush()
        if (total == 0) { owner = epoch; begin = now }
        total++
        if (duration >= 100) medium++
        if (duration >= 250) slow++
        if (outcome == LogOutcome.failed) failures++
        if (outcome == LogOutcome.cancelled) cancellations++
        maximum = maxOf(maximum, duration)
        if (queued != null) peakQueue = maxOf(queued, peakQueue ?: 0L)
        if (load != null) {
            val old = peaks
            peaks = if (old == null) load else Traffic.Load(maxOf(old.permits, load.permits),
                maxOf(old.heartbeats, load.heartbeats), maxOf(old.streams, load.streams),
                maxOf(old.directory, load.directory), old.transfer || load.transfer)
        }
        if (total == 128 || closed) flush()
    }
    @Synchronized fun close() {
        closed = true
        flush()
    }
    @Synchronized fun flush() {
        owner?.record(NetworkDetail.Summary(kind, total, medium, slow, failures, cancellations, maximum, peakQueue, peaks))
        reset()
    }
    private fun reset() {
        owner = null
        total = 0
        medium = 0
        slow = 0
        failures = 0
        cancellations = 0
        maximum = 0
        peakQueue = null
        peaks = null
    }
}

internal class ControlProbe(
    private val kind: ControlKind, private val attempt: Long, private val clock: () -> Long,
    val started: Long, private val due: Long = started, private val wake: Long = started,
    private val old: Long? = null, private val round: RoundKind? = null,
    private val epoch: LogEpoch? = LogEpoch.capture(),
) : AbstractCoroutineContextElement(Key) {
    companion object Key : CoroutineContext.Key<ControlProbe>
    private val points = epoch?.let { LongArray(ControlStep.entries.size) { -1 } }
    private var step = ControlStep.ticket
    private var load: Traffic.Load? = null
    var ttl: Long? = null
    var stop: ControlStop? = null
    var queuedMS: Long? = null
        private set
    private var queuedAt: Long? = null
    val admissionMS get() = queuedMS ?: queuedAt?.let { clock() - it }
    val budget: Long? get() = when (kind) {
        ControlKind.permit -> minOf(old ?: Long.MAX_VALUE, started + 3000L) - clock()
        ControlKind.heartbeat -> started + 2000L - clock()
        ControlKind.targets -> started + 12_000L - clock()
        else -> null
    }
    fun checkWriter() {
        if (kind == ControlKind.permit && checkNotNull(budget) <= 0) {
            stop = if (old != null && clock() >= old) ControlStop.lease else ControlStop.budget
            invalid("GROUP_LEASE_EXPIRED")
        }
    }

    fun queue(traffic: Traffic) {
        step = ControlStep.admission
        queuedAt = clock()
        if (epoch?.current == true) load = traffic.snapshot()
    }
    fun mark(completed: ControlStep, now: Long = clock()) {
        if (completed == ControlStep.admission) queuedMS = queuedAt?.let { now - it }
        points?.set(completed.ordinal, now)
        step = ControlStep.entries.getOrNull(completed.ordinal + 1) ?: completed
    }
    fun finish(window: SampleWindow?, error: Throwable?, cancelledBy: EndSource? = null) {
        if (epoch == null || !epoch.current) return
        val done = clock()
        val outcome = when {
            error is CancellationException && error !is TimeoutCancellationException -> LogOutcome.cancelled
            error != null || stop != null -> LogOutcome.failed
            else -> LogOutcome.succeeded
        }
        val duration = done - started
        window?.add(epoch, done, duration, outcome, queuedMS, load)
        if (outcome == LogOutcome.succeeded && duration < 250 &&
            wake - due < 50 && (queuedMS ?: 0) < 50 && (old == null || old - done > 300)) return
        val failure = stop ?: when (outcome) {
            LogOutcome.cancelled -> ControlStop.cancelled
            LogOutcome.failed -> ControlStop.failed
            else -> null
        }
        epoch.record(NetworkDetail.Control(kind, attempt, round, wake, due, started, done, old, ttl,
            step.takeIf { failure != null }, failure, cancelledBy, load, queuedMS, checkNotNull(points).copyOf()),
            outcome, (error as? Exception)?.takeUnless { outcome == LogOutcome.cancelled }?.clientFailure()?.code)
    }
}
