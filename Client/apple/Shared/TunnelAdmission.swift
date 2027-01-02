import Foundation

/// Owns slots before HTTP/2 encoding. Once encoded, TLS bytes must stay in
/// their original order. Reducing SETTINGS never evicts an existing stream.
@MainActor final class TunnelAdmission {
    typealias Instant = ContinuousClock.Instant

    @MainActor final class Slot {
        fileprivate let priority: Int
        fileprivate let long: Bool
        fileprivate let room: Bool
        fileprivate let permit: Bool
        fileprivate let since: Instant
        fileprivate let deadline: Instant
        fileprivate var ready: CheckedContinuation<Void, Error>?
        fileprivate var timeout: Task<Void, Never>?
        fileprivate var held = false
        fileprivate var stalled = false
        fileprivate var control: Bool { !long && priority <= 1 }

        fileprivate init(_ path: String, long: Bool, deadline: Instant) {
            self.long = long
            self.deadline = deadline
            since = .now
            room = long && path != "/events"
            permit = path == "/room/group/permit"
            switch path {
            case "/room/group/permit", "/room/heartbeat", "/room/leave": priority = 0
            case "/room/group/chat", "/status", "/status/targets", "/me": priority = 2
            case "/profiles", "/profile/avatar", "/files/catalog", "/files/ticket": priority = 4
            default: priority = long || path.hasPrefix("/room/group/") ? 1 : 3
            }
        }

        fileprivate func rank(at now: Instant) -> Int {
            if priority == 0 && deadline <= now + .milliseconds(100) { return -2 }
            return since + .seconds(1) <= now ? -1 : priority
        }
    }

    private var waiting = [Slot]()
    private var closed = false
    private var limit = 32
    private(set) var used = 0
    private var longStreams = 0
    private var roomStreams = 0
    private var ordinary = 0
    private var stalledPermits = 0
    var queued: Int { waiting.count }

    func negotiate(_ maxStreams: Int) {
        let next = min(32, max(0, maxStreams))
        guard next != limit else { return }
        limit = next
        dispatch()
    }

    func close() {
        closed = true
        let pending = waiting
        waiting.removeAll()
        for slot in pending { resume(slot, error: ClientFailure(.networkFailure)) }
    }

    private func allowed(_ slot: Slot) -> Bool {
        // A long stream must never use the last short request position.
        if slot.long { return longStreams + (slot.held ? 0 : 1) < limit }
        if slot.control || roomStreams == 0 { return true }
        let others = ordinary - (slot.held ? 1 : 0)
        if slot.priority == 4 && stalledPermits > 0 && others > 0 { return false }
        let short = limit - longStreams
        return others < short - min(4, short / 2)
    }

    private func take(_ slot: Slot, at now: Instant) {
        slot.held = true
        used += 1
        if slot.long { longStreams += 1 } else if !slot.control { ordinary += 1 }
        if slot.room { roomStreams += 1 }
        if slot.permit && slot.since + .milliseconds(50) < now {
            slot.stalled = true
            stalledPermits += 1
        }
    }

    private func resume(_ slot: Slot, error: Error? = nil) {
        slot.timeout?.cancel()
        slot.timeout = nil
        let continuation = slot.ready
        slot.ready = nil
        if let error { continuation?.resume(throwing: error) }
        else { continuation?.resume() }
    }

    private func dispatch() {
        guard !closed else { return }
        while used < limit && !waiting.isEmpty {
            let now = Instant.now
            var first: Int?
            for (i, item) in waiting.enumerated() where allowed(item) {
                if let first {
                    let other = waiting[first]
                    guard (item.rank(at: now), item.deadline, item.since) <
                            (other.rank(at: now), other.deadline, other.since) else { continue }
                }
                first = i
            }
            guard let first else { return }
            let slot = waiting.remove(at: first)
            if slot.deadline <= now {
                resume(slot, error: URLError(.timedOut))
            } else {
                take(slot, at: now)
                resume(slot)
            }
        }
    }

    private func abandon(_ slot: Slot, _ error: Error) {
        guard let i = waiting.firstIndex(where: { $0 === slot }) else { return }
        waiting.remove(at: i)
        resume(slot, error: error)
    }

    func acquire(_ path: String, long: Bool = false, until deadline: Instant) async throws -> Slot {
        try Task.checkCancellation()
        guard !closed else { throw ClientFailure(.networkFailure) }
        let slot = Slot(path, long: long, deadline: deadline)
        guard slot.since < deadline else { throw URLError(.timedOut) }
        if waiting.isEmpty && used < limit && allowed(slot) {
            take(slot, at: slot.since)
            return slot
        }
        while true {
            guard waiting.count < (slot.control ? 72 : 64) else { throw ClientFailure(.tunnelBusy) }
            try await wait(for: slot)
            // No bytes have been encoded yet. A lower SETTINGS limit can
            // overtake the continuation, including a reduction to zero.
            do {
                try Task.checkCancellation()
                guard !closed else { throw ClientFailure(.networkFailure) }
                guard Instant.now < deadline else { throw URLError(.timedOut) }
                if used <= limit, allowed(slot) { return slot }
            } catch {
                release(slot)
                throw error
            }
            release(slot)
        }
    }

    private func wait(for slot: Slot) async throws {
        let deadline = slot.deadline
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                slot.ready = continuation
                waiting.append(slot)
                slot.timeout = Task { [weak self, weak slot] in
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    if let slot { self?.abandon(slot, URLError(.timedOut)) }
                }
                dispatch()
            }
        } onCancel: {
            Task { @MainActor in self.abandon(slot, CancellationError()) }
        }
    }

    func release(_ slot: Slot) {
        guard slot.held else { return }
        slot.held = false
        used -= 1
        if slot.long { longStreams -= 1 } else if !slot.control { ordinary -= 1 }
        if slot.room { roomStreams -= 1 }
        if slot.stalled { stalledPermits -= 1; slot.stalled = false }
        dispatch()
    }
}
