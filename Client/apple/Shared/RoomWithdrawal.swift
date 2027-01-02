import Foundation

/// One login owns one exact receipt. Cancelling a join only cancels its wait,
/// never the original release or the draining of the old audio device.
@MainActor final class RoomWithdrawal {
    typealias Instant = ContinuousClock.Instant
    let loginID: UUID
    let place: RoomAdmission
    private(set) var outcome: Result<ReleasedPlace, ClientFailure>?
    private(set) var drained = true
    private var waiters = [UUID: CheckedContinuation<Void, Error>]()
    private var attempt = 0

    init(_ api: APIClient, _ place: RoomAdmission) {
        self.loginID = api.loginID
        self.place = place
    }

    fileprivate func issue(_ api: APIClient, closing stream: Task<Void, Never>? = nil,
                           until deadline: Instant? = nil) -> Task<ReleasedPlace, Error> {
        attempt += 1
        outcome = nil
        return Task {
            let span = ClientLog.shared.begin()
            defer { stream?.cancel(); notify() }
            do {
                let receipt = try await api.leaveRoom(place, until: deadline)
                outcome = .success(receipt)
                ClientLog.shared.finish(span, .room, "release")
                return receipt
            } catch {
                outcome = .failure(.capture(error))
                ClientLog.shared.finish(span, .room, "release", error: error)
                throw error
            }
        }
    }

    func draining(_ task: Task<Void, Never>) {
        drained = false
        Task {
            await task.value
            drained = true
            notify()
        }
    }

    private func notify() {
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    private func waitForChange(until end: Instant) async throws {
        let id = UUID()
        let timer = Task {
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            waiters.removeValue(forKey: id)?.resume(throwing: URLError(.timedOut))
        }
        defer { timer.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters[id] = $0 }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
        try Task.checkCancellation()
    }

    func waitForAudio(until end: Instant) async throws {
        while !drained {
            guard Instant.now < end else { throw URLError(.timedOut) }
            try await waitForChange(until: end)
        }
    }

    func confirm(on api: APIClient, retry: Bool = true, until end: Instant = .now + .seconds(5)) async throws {
        try Task.checkCancellation()
        guard api.loginID == loginID, api.isOpen, api.withdrawal === self else { throw ClientFailure(.groupStateChanged) }
        guard Instant.now < end else { throw URLError(.timedOut) }
        // Only a new join attempt can recheck an already failed release.
        // A failure while we wait ends this attempt without an inline retry.
        if retry, drained, case .failure = outcome { _ = issue(api, until: end) }
        let current = attempt
        while outcome == nil || !drained {
            try await waitForChange(until: end)
            guard Instant.now < end else { throw URLError(.timedOut) }
        }
        guard attempt == current, api.isOpen, api.withdrawal === self, let outcome else {
            throw ClientFailure(.groupStateChanged)
        }
        _ = try outcome.get()
    }
}

extension APIClient {
    func withdraw(_ place: RoomAdmission, closing stream: Task<Void, Never>? = nil) -> Task<ReleasedPlace, Error> {
        let release = RoomWithdrawal(self, place)
        withdrawal = release
        return release.issue(self, closing: stream)
    }
}

/// A remembered mute can only narrow the ordinary explicit-join behavior.
/// Never store a command to open the microphone or a transferable admission.
struct RoomMicrophoneChoice {
    private var mutedRoom: String?

    func allowsEntry(in room: String) -> Bool { mutedRoom != room }

    mutating func entered(_ room: String) {
        if mutedRoom != room { mutedRoom = nil }
    }

    mutating func left(_ room: String, admitted: Bool, failure: ClientFailure?, confirmedOpen: Bool) {
        guard admitted else { return }
        guard let failure else { mutedRoom = nil; return }
        let recoverable: [ClientErrorCode] = [.networkFailure, .networkUnavailable, .networkTimeout, .voiceDisconnected,
                                                .groupUnavailable, .groupLeaseExpired]
        mutedRoom = confirmedOpen && recoverable.contains(where: { $0.rawValue == failure.code }) ? nil : room
    }
}
