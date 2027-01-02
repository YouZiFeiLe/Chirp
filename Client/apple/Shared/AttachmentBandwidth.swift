import Foundation

enum AttachmentNetworkPolicy: Int, Sendable, Comparable {
    case normal, constrained, limited, paused
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    var recovered: Self {
        switch self {
        case .paused: .limited
        case .limited: .constrained
        case .constrained, .normal: .normal
        }
    }

    static func forCall(phase: CallPhase, tracks: [CallTrackDiagnostic]) -> Self {
        guard phase == .active else { return .paused }
        let audible = tracks.filter { $0.subscribed && !$0.muted }
        if audible.contains(where: { $0.quality == .lost }) { return .paused }
        if audible.contains(where: { $0.quality == .poor || ($0.jitterMS ?? 0) >= 40 }) { return .constrained }
        return .normal
    }
}

enum AttachmentDirection: Sendable, Hashable { case upload, download }

extension CallReceptionSample {
    // WebRTC counters are cumulative and can reset when a publication changes.
    // Compare only adjacent, fresh snapshots of the same audible track.
    func hasRecentLoss(since old: Self) -> Bool {
        guard round != nil, old.round == round, sampledAt > old.sampledAt, old.isCurrent(at: sampledAt) else { return false }
        for track in tracks where track.subscribed && !track.muted {
            guard let before = old.tracks.first(where: { $0.id == track.id && $0.entryID == track.entryID }),
                  before.subscribed, !before.muted,
                  let packets = track.packetsReceived, let prior = before.packetsReceived, packets >= prior,
                  let lost = track.packetsLost, let previous = before.packetsLost, previous >= 0, lost >= previous
            else { continue }
            let missing = Double(lost - previous)
            let total = Double(packets - prior) + missing
            if total >= 20, missing >= 2, missing >= total * 0.05 { return true }
        }
        return false
    }
}

/// Per-direction admission budgets include retries. Uploads do not consume the
/// download allowance; unused time never accumulates burst credit.
actor AttachmentBandwidth {
    private var policy: AttachmentNetworkPolicy = .normal
    private var queues: [AttachmentDirection: [UUID]] = [.upload: [], .download: []]
    private var next: [AttachmentDirection: ContinuousClock.Instant] = [.upload: .now, .download: .now]
    private let normalRate: Int
    private let constrainedRate: Int
    private let control: (@MainActor @Sendable () -> AttachmentNetworkPolicy)?
    init(normalRate: Int = 8 * 1_024 * 1_024, constrainedRate: Int = 512 * 1_024,
         control: (@MainActor @Sendable () -> AttachmentNetworkPolicy)? = nil) {
        self.normalRate = max(1, normalRate); self.constrainedRate = max(1, constrainedRate)
        self.control = control
    }
    func update(_ policy: AttachmentNetworkPolicy) {
        self.policy = policy
        // Re-evaluate queued work promptly after a route/quality change, with
        // no stored burst credit and no reservation for a canceled request.
        if policy == .paused {
            next[.upload] = .now.advanced(by: .milliseconds(100))
            next[.download] = .now.advanced(by: .milliseconds(100))
        }
    }
    func acquire(_ bytes: Int, deadline: ContinuousClock.Instant,
                 check: (@Sendable () async throws -> Void)? = nil) async throws {
        _ = try await acquire(upTo: bytes, direction: .upload, deadline: deadline, check: check)
    }

    /// Check before spending a transfer ticket, and again after awaiting it.
    /// A paused upload must not open a socket with an idle request body.
    func waitUntilActive(deadline: ContinuousClock.Instant,
                         check: @Sendable () async throws -> Void) async throws {
        while true {
            try Task.checkCancellation()
            try await check()
            let pressure = await control?() ?? .normal
            try Task.checkCancellation()
            let now = ContinuousClock.now
            guard now < deadline else { throw URLError(.timedOut) }
            if max(policy, pressure) != .paused { return }
            try await Task.sleep(until: min(deadline, now + .milliseconds(100)), clock: .continuous)
        }
    }

    func acquire(upTo bytes: Int, direction: AttachmentDirection,
                 deadline: ContinuousClock.Instant, check: (@Sendable () async throws -> Void)? = nil) async throws -> Int {
        guard bytes > 0, bytes <= AttachmentTransport.chunkBytes, queues[direction, default: []].count < 8 else { throw ClientFailure(.attachmentBusy) }
        let id = UUID(); queues[direction, default: []].append(id)
        defer { queues[direction]?.removeAll { $0 == id } }
        while true {
            try Task.checkCancellation()
            try await check?()
            let pressure = await control?() ?? .normal
            let effective = max(policy, pressure)
            try Task.checkCancellation()
            let now = ContinuousClock.now
            guard now < deadline else { throw URLError(.timedOut) }
            var wake = min(deadline, now.advanced(by: .milliseconds(effective == .paused ? 100 : 25)))
            if effective != .paused, queues[direction]?.first == id {
                let available = next[direction, default: now]
                if now >= available {
                    let rate = effective == .limited ? min(constrainedRate, 256 * 1024) :
                        (effective == .constrained ? constrainedRate : normalRate)
                    let burst = effective == .limited ? 32 * 1024 : (effective == .constrained ? 64 * 1024 : 128 * 1024)
                    let count = direction == .download ? min(bytes, burst) : bytes
                    next[direction] = now.advanced(by: .seconds(Double(count) / Double(rate)))
                    return count
                }
                wake = min(wake, available)
            }
            try await Task.sleep(until: wake)
        }
    }
}
