import Foundation

enum ControlKind: String, Encodable, Sendable {
    case permit, heartbeat, directory, status, profiles
    var room: Bool { self == .permit || self == .heartbeat }

    static func directoryRead(_ path: String) -> Self? {
        switch path {
        case "/status/targets": .directory
        case "/status": .status
        case "/profiles": .profiles
        default: nil
        }
    }
}

enum RoomEndSource: String, Encodable, Sendable {
    case user, system, authorization, denied, leaseExpired, roundExpired, heartbeat, roomStream
    case tunnel, signal, permit, removal, protocolFailure, backlog, unknown

    static func specific(_ failure: ClientFailure) -> Self? {
        switch ClientErrorCode(rawValue: failure.code) {
        case .authorizationStale, .identityChanged, .identityBlacklisted, .identityExpired, .loginExpired: .authorization
        case .denied: .denied
        case .httpFailure where failure.httpStatus == 403: .denied
        case .tunnelBusy where failure.httpStatus == nil: .backlog
        default: nil
        }
    }
}

// Only relative milliseconds, counts and closed enums cross the log boundary.
// Absence of a socket acknowledgement must not be represented as a zero wait.
struct ControlTiming: Encodable, Sendable {
    let kind: ControlKind
    var wakeLateMS: Int?
    var ticketMS: Int?
    var queueMS: Int?
    var admittedMS: Int?
    var writerMS: Int?
    var writtenMS: Int?
    var headersMS: Int?
    var responseMS: Int?
    var resumedMS: Int?
    var nativeMS: Int?
    var totalMS = 0
    var oldRemainingMS: Int?
    var hardRemainingMS: Int?
    var ttlMS: UInt64?
    var newRemainingMS: Int?
    var streams: Int?
    var queued: Int?
    var shadowAdvanceMS: Int?
    var scheduledAdvanceMS: Int?
}

struct ControlSummary: Encodable, Sendable {
    let kind: ControlKind
    var count = 0
    var maxTotalMS = 0
    var maxQueueMS = 0
    var maxWakeLateMS = 0
    var maxStreams = 0
    var maxQueued = 0
    var minOldRemainingMS: Int?
    var shadowEarlier = 0
    var maxShadowAdvanceMS = 0
    var scheduledEarlier = 0
    var maxScheduledAdvanceMS = 0
}

struct RoomEndDetails: Encodable, Sendable {
    let source: RoomEndSource
    let remainingMS: Int?
    let hardRemainingMS: Int?
    let permitAgeMS: Int?
    let heartbeatAgeMS: Int?
    let maxEventWaitMS: Int?
    let maxEventWorkMS: Int?
    let maxPreparationWaitMS: Int?
}

enum MicrophoneOrigin: String, Encodable, Sendable {
    case entry, user, window, background, permission, interruption, inputLost, sleep
}

struct MicrophoneDecision: Encodable, Sendable {
    let origin: MicrophoneOrigin
    let opening: Bool
    let admitted: Bool
    let authorized: Bool
    let transitioning: Bool
}

func milliseconds(_ duration: Duration) -> Int { Int(duration / .milliseconds(1)) }

@MainActor final class ControlRequest {
    typealias Instant = ContinuousClock.Instant
    let start: Instant
    let generation: UInt64
    let previous: Instant?
    let hard: Instant?
    var timing: ControlTiming
    var waitingSince: Instant?
    var ordinary = false

    init(_ kind: ControlKind, start: Instant = .now, scheduled: Instant? = nil, previous: Instant? = nil,
         hard: Instant? = nil, log: ClientLog = .shared) {
        self.start = start
        self.previous = previous
        self.hard = hard
        generation = log.recordingGeneration
        timing = ControlTiming(kind: kind)
        timing.wakeLateMS = scheduled.map { max(0, milliseconds($0.duration(to: start))) }
    }

    func elapsed(_ now: Instant = .now) -> Int { milliseconds(start.duration(to: now)) }

    func admitted(used: Int, queued: Int, at now: Instant = .now) {
        timing.admittedMS = elapsed(now)
        timing.queueMS = waitingSince.map { milliseconds($0.duration(to: now)) }
        timing.streams = max(timing.streams ?? 0, used)
        timing.queued = max(timing.queued ?? 0, queued)
    }
}

/// A window contains only aggregate values. A consent change invalidates
/// queued samples and the entire old window, including its peaks.
@MainActor final class NetworkDiagnostics {
    private struct Window {
        let generation: UInt64
        let since: ContinuousClock.Instant
        var summary: ControlSummary
    }
    let log: ClientLog
    private var windows = [ControlKind: Window]()

    init(_ log: ClientLog = .shared) { self.log = log }

    func finish(_ request: ControlRequest, error: Error? = nil, now: ContinuousClock.Instant = .now) {
        let generation = request.generation
        guard generation != 0, generation == log.recordingGeneration else { return }
        var row = request.timing
        row.totalMS = request.elapsed(now)
        if row.admittedMS == nil, let since = request.waitingSince {
            row.queueMS = milliseconds(since.duration(to: now))
        }
        row.oldRemainingMS = request.previous.map { milliseconds(now.duration(to: $0)) }
        row.hardRemainingMS = request.hard.map { milliseconds(now.duration(to: $0)) }
        let kind = row.kind
        if error != nil || row.totalMS >= (kind == .permit ? 250 : 500) ||
            (row.queueMS ?? 0) > 50 || (row.oldRemainingMS ?? 300) < 300 || (row.wakeLateMS ?? 0) >= 50 {
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
            log.record(kind.room ? .room : .account, kind.room ? "control" : "directoryRead",
                       outcome: cancelled ? .cancelled : (error == nil ? .succeeded : .failed),
                       failure: cancelled ? nil : error.map { .capture($0) }, details: .control(row), generation: generation)
            return
        }
        if let old = windows[kind], old.generation != generation || old.since + .seconds(60) <= now {
            flush(kind)
        }
        var window = windows[kind] ?? Window(generation: generation, since: now, summary: ControlSummary(kind: kind))
        window.summary.count += 1
        window.summary.maxTotalMS = max(window.summary.maxTotalMS, row.totalMS)
        window.summary.maxQueueMS = max(window.summary.maxQueueMS, row.queueMS ?? 0)
        window.summary.maxWakeLateMS = max(window.summary.maxWakeLateMS, row.wakeLateMS ?? 0)
        window.summary.maxStreams = max(window.summary.maxStreams, row.streams ?? 0)
        window.summary.maxQueued = max(window.summary.maxQueued, row.queued ?? 0)
        if let advance = row.shadowAdvanceMS, advance > 0 {
            window.summary.shadowEarlier += 1
            window.summary.maxShadowAdvanceMS = max(window.summary.maxShadowAdvanceMS, advance)
        }
        if let advance = row.scheduledAdvanceMS, advance > 0 {
            window.summary.scheduledEarlier += 1
            window.summary.maxScheduledAdvanceMS = max(window.summary.maxScheduledAdvanceMS, advance)
        }
        if let margin = row.oldRemainingMS {
            window.summary.minOldRemainingMS = min(window.summary.minOldRemainingMS ?? margin, margin)
        }
        windows[kind] = window
        if window.summary.count >= 128 { flush(kind) }
    }

    func flush(_ kind: ControlKind) {
        guard let old = windows.removeValue(forKey: kind) else { return }
        log.record(kind.room ? .room : .account, kind.room ? "controlSummary" : "directorySummary",
                   outcome: .succeeded, details: .controlSummary(old.summary), generation: old.generation)
    }

    func flushAll() { for kind in Array(windows.keys) { flush(kind) } }
}

/// One live schedule per room, independent of the diagnostic recording switch.
/// A separate instance compares design A against the original schedule.
@MainActor final class PermitCadence {
    typealias Instant = ContinuousClock.Instant
    enum Target {
        case macOS, iOS, shadowA
        #if os(macOS)
        static let platform = Self.macOS
        #else
        static let platform = Self.iOS
        #endif
    }
    private let target: Target
    private var starts = [Instant]()
    private var recent = [Duration]()
    private var cooldown: Instant?
    private var successes = 0

    init(_ target: Target = .platform) { self.target = target }

    func resetRound() {
        starts.removeAll()
        recent.removeAll()
    }

    func start(_ time: Instant) {
        starts.append(time)
        if starts.count > 7 { starts.removeFirst() }
    }

    func failed(busy: Bool, at now: Instant) {
        recent.removeAll()
        successes = 0
        if busy { cooldown = now + .seconds(10) }
    }

    func next(start: Instant, done: Instant, planned: Instant) -> Instant {
        successes = min(3, successes + 1)
        recent.append(start.duration(to: done))
        if recent.count > 4 { recent.removeFirst() }
        if let cooldown {
            guard successes >= 3, done >= cooldown else { return planned }
            self.cooldown = nil
        }
        let slow = recent.contains(where: { $0 >= .milliseconds(500) }) ||
            recent.filter({ $0 >= .milliseconds(250) }).count >= 2
        if target == .shadowA && !slow { return planned }
        let interval = target == .iOS && !slow ? 850 : 800
        let candidate = min(planned, max(start + .milliseconds(interval), done + .milliseconds(150)))
        if starts.count == 7, let first = starts.first, first > candidate - .seconds(5) { return planned }
        return candidate
    }
}

/// Scoped to one admission. Old completions cannot relax a later round's
/// pressure. Never use a transport measurement to extend a media deadline.
@MainActor final class RoomNetwork {
    typealias Instant = ContinuousClock.Instant
    private var permit: ControlRequest?
    private var heartbeat: ControlRequest?
    let cadence = PermitCadence()
    private var comparison = PermitCadence(.shadowA)
    private var level = AttachmentNetworkPolicy.normal
    private var healthy = 0
    private var pausedUntil: Instant?
    private(set) var firstEnd: RoomEndSource?
    let diagnostics: NetworkDiagnostics
    private var measurements: UInt64 = 0
    private var maxEventWaitMS: Int?
    private var maxEventWorkMS: Int?
    private var maxPreparationWaitMS: Int?

    init(_ diagnostics: NetworkDiagnostics) { self.diagnostics = diagnostics }

    private func recording() -> Bool {
        let current = diagnostics.log.recordingGeneration
        if measurements != current {
            measurements = current
            comparison = PermitCadence(.shadowA)
            maxEventWaitMS = nil
            maxEventWorkMS = nil
            maxPreparationWaitMS = nil
        }
        return current != 0
    }

    func event(received: Instant, started: Instant) {
        guard recording() else { return }
        maxEventWaitMS = max(maxEventWaitMS ?? 0, milliseconds(received.duration(to: started)))
        maxEventWorkMS = max(maxEventWorkMS ?? 0, milliseconds(started.duration(to: .now)))
    }

    func preparation(wait: Duration) {
        guard recording() else { return }
        maxPreparationWaitMS = max(maxPreparationWaitMS ?? 0, milliseconds(wait))
    }

    func begin(_ request: ControlRequest) {
        if request.timing.kind == .permit {
            if recording(), request.generation == measurements { comparison.start(request.start) }
            permit = request
        }
        else { heartbeat = request }
    }

    func retirePermit() {
        if let permit { diagnostics.finish(permit, error: CancellationError()) }
        permit = nil
        cadence.resetRound()
        comparison.resetRound()
    }

    private func restrict(_ next: AttachmentNetworkPolicy) {
        level = max(level, next)
        healthy = 0
    }

    func policy(lease: Instant?, at now: Instant = .now) -> AttachmentNetworkPolicy {
        guard firstEnd == nil, let lease, lease > now else { return .paused }
        let renewal = permit?.elapsed(now) ?? 0, beat = heartbeat?.elapsed(now) ?? 0
        if renewal >= 1000 || beat >= 1000 || lease <= now + .seconds(1) { restrict(.paused) }
        else if renewal >= 250 || beat >= 500 { restrict(.limited) }
        else if let permit, (permit.timing.queueMS ?? renewal) > 50 { restrict(.constrained) }
        return level
    }

    func finish(_ request: ControlRequest, error: Error? = nil, at now: Instant = .now, planned: Instant? = nil) {
        let renewal = permit === request
        guard renewal || heartbeat === request else { return }
        if renewal {
            permit = nil
            if recording(), request.generation == measurements {
                if let error {
                    comparison.failed(busy: ClientFailure.capture(error).httpStatus == 429, at: now)
                } else if request.ordinary, let planned {
                    let shadow = comparison.next(start: request.start, done: now, planned: planned)
                    request.timing.shadowAdvanceMS = milliseconds(shadow.duration(to: planned))
                }
            }
        } else { heartbeat = nil }
        diagnostics.finish(request, error: error, now: now)
        let elapsed = request.elapsed(now)
        if error != nil || elapsed >= 1000 {
            restrict(.paused)
            pausedUntil = now + .seconds(2)
        } else if elapsed >= (renewal ? 250 : 500) {
            restrict(.limited)
        } else if renewal, let queued = request.timing.queueMS, queued > 50 {
            restrict(.constrained)
        } else if renewal && request.ordinary && level != .normal {
            healthy = (request.timing.queueMS ?? 20) < 20 ? healthy + 1 : 0
            if healthy >= 3 && (pausedUntil ?? now) <= now {
                level = level.recovered
                healthy = 0
            }
        }
    }

    func end(_ source: RoomEndSource, failure: ClientFailure?, lease: Instant?, hard: Instant?, at now: Instant = .now) {
        guard firstEnd == nil else { return }
        firstEnd = source
        _ = recording()
        let row = RoomEndDetails(source: source, remainingMS: lease.map { milliseconds(now.duration(to: $0)) },
                                 hardRemainingMS: hard.map { milliseconds(now.duration(to: $0)) },
                                 permitAgeMS: permit?.generation == measurements ? permit?.elapsed(now) : nil,
                                 heartbeatAgeMS: heartbeat?.generation == measurements ? heartbeat?.elapsed(now) : nil,
                                 maxEventWaitMS: maxEventWaitMS, maxEventWorkMS: maxEventWorkMS,
                                 maxPreparationWaitMS: maxPreparationWaitMS)
        diagnostics.log.record(.room, "ended", outcome: failure == nil ? .succeeded : .failed,
                               failure: failure, details: .roomEnd(row), generation: measurements)
        if let permit { diagnostics.finish(permit, error: CancellationError(), now: now) }
        if let heartbeat { diagnostics.finish(heartbeat, error: CancellationError(), now: now) }
        permit = nil
        heartbeat = nil
        diagnostics.flush(.permit)
        diagnostics.flush(.heartbeat)
    }
}
