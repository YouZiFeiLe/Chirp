import Foundation
import Synchronization
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
#endif

func setFixtureMaintenance(_ url: URL, path: String, revision: UInt64, minutes: Int) async throws -> MaintenanceWindow {
    try #require(url.scheme == "http" && url.host == "localhost" && path.hasPrefix("test/maintenance/"))
    var request = URLRequest(url: url.appendingPathComponent(path))
    request.httpMethod = "POST"
    request.httpBody = try JSONSerialization.data(withJSONObject: ["revision": Int(revision), "minutes": minutes])
    let (data, response) = try await URLSession.shared.data(for: request)
    try #require((response as? HTTPURLResponse)?.statusCode == 200)
    let window = try JSONDecoder().decode(MaintenanceWindow.self, from: data)
    try #require(window.isValid && window.active == (minutes > 0) && window.revision > revision)
    return window
}

@MainActor private final class StateSnapshotGate {
    var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async { entered = true; await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(); continuation = nil }
}

private final class StateFeedFixture: Sendable {
    struct Reply: Sendable { let snapshot: ClientStateSnapshot; var gate: StateSnapshotGate? }
    struct State {
        var replies: [Reply]
        var snapshots = 0, connections = 0, sources = 0, closes = 0
        var continuations: [AsyncThrowingStream<HTTPEvent, Error>.Continuation] = []
    }
    let state: Mutex<State>
    init(_ replies: [Reply]) { state = Mutex(State(replies: replies)) }
    func source(_ login: ClientSession) -> ClientStateSource {
        state.withLock { $0.sources += 1 }
        return ClientStateSource(snapshot: { [self] in
            let reply = state.withLock { value in
                value.snapshots += 1
                return value.replies.count > 1 ? value.replies.removeFirst() : value.replies[0]
            }
            await reply.gate?.wait()
            return reply.snapshot
        }, connect: { [self] in
            let pair = AsyncThrowingStream<HTTPEvent, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
            state.withLock { $0.connections += 1; $0.continuations.append(pair.continuation) }
            return ClientStateStream(events: pair.stream, cancel: { pair.continuation.finish() })
        }, close: { [self] in state.withLock { $0.closes += 1 } })
    }
    func hint(_ revision: UInt64, server: String = "server-one") throws {
        let data = try JSONSerialization.data(withJSONObject: ["server_id": server, "revision": revision])
        state.withLock { $0.continuations.last }?.yield(HTTPEvent(name: "state", data: data))
    }
    func disconnect() { state.withLock { $0.continuations.last }?.finish(throwing: URLError(.networkConnectionLost)) }
}

private func stateLogin(_ marker: String = "a") throws -> ClientSession {
    try ClientSession(data: JSONSerialization.data(withJSONObject: [
        "device_identity": fixtureDeviceJSON(),
        "member": ["id": "member_test", "display_name": "Member"],
        "credential": "chirp_" + String(repeating: marker, count: 43),
        "participant_identity": "member_test.login_" + marker, "expires_at": Date().timeIntervalSince1970 + 3600,
    ]), connection: testServerConnection)
}

private func stateSnapshot(_ revision: UInt64, server: String = "server-one", name: String = "Room",
                           time: Int64 = 1_800_000_000,
                           window: MaintenanceWindow = .init(revision: 0, active: false, startedAt: 0, deadlineAt: 0)) -> ClientStateSnapshot {
    ClientStateSnapshot(serverID: server, revision: revision, serverTime: time, maintenance: window,
        rooms: [RoomOverview(roomID: "friends", displayName: name, description: "随时聊聊。", keyProtocol: VoiceRooms.keyProtocol, maxParticipants: 0,
                             participants: [], mediaStatus: "available", passwordRequired: false, isDefault: true)],
        members: [MemberProfile(id: "member_test", displayName: name, profileRevision: Int64(revision), avatarRevision: nil)])
}

@MainActor private func waitForState(_ predicate: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !predicate() {
        guard ContinuousClock.now < deadline else { throw NSError(domain: "state synchronization timeout", code: 1) }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor @Test func directoryResamplesWithoutReleasingMaintenanceAtTheDeadlineOrOnRollback() async throws {
    let active = MaintenanceWindow(revision: 1, active: true, startedAt: 100, deadlineAt: 160)
    let ended = MaintenanceWindow(revision: 2, active: false, startedAt: 0, deadlineAt: 0)
    let fixture = StateFeedFixture([
        .init(snapshot: stateSnapshot(2, time: 120, window: active)),
        .init(snapshot: stateSnapshot(2, time: 180, window: active)),
        .init(snapshot: stateSnapshot(1)),
        .init(snapshot: stateSnapshot(3, time: 200, window: ended))
    ])
    let directory = RoomDirectory()
    let sync = ClientStateSync(directory: directory, profiles: MemberProfiles(), makeSource: { fixture.source($0) }) { _ in
        Issue.record("Invalidated a valid login")
    }
    let feedback = ServiceFeedback()
    sync.onSnapshot = feedback.updateDirectory
    sync.reset(for: try stateLogin())
    sync.setVisible(UUID(), true)
    defer { sync.reset(for: nil) }
    try await waitForState { feedback.clock?.seconds == 120 }
    sync.refresh()
    try await waitForState { feedback.clock?.seconds == 180 }
    #expect(feedback.clock?.remaining(until: active.deadlineAt) == 0 && feedback.maintenanceDeadline == 160)
    sync.refresh()
    try await waitForState { !directory.isFresh }
    #expect(feedback.maintenanceDeadline == 160)
    try await waitForState { directory.isFresh && feedback.maintenanceDeadline == nil }
    #expect(feedback.clock?.seconds == 200)
}

private func diagnosticFixture(at start: ContinuousClock.Instant = .now, entry: String = "entry-a") throws -> DiagnosticReport {
    let body: [String: Any] = [
        "server_time": 100, "credential_expires_at": 1_900, "device_expires_at": 604_900,
        "admission": ["room_id": "friends", "entry_id": entry, "admission_expires_at": 130,
                      "attachment_stream": "grace", "uploads": 1, "paused_uploads": 2, "pending_downloads": 3]
    ]
    let data = try JSONSerialization.data(withJSONObject: body)
    return DiagnosticReport(diagnostics: try JSONDecoder().decode(PersonalDiagnostics.self, from: data),
                            clock: ServerTimeSample(seconds: 100, sampledAt: start), requestID: entry)
}

@MainActor @Test func expiryRemindersFollowServerTimeAndDeduplicateByLoginDeviceDeadlineAndThreshold() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let start = ContinuousClock.now, sample = try diagnosticFixture(at: start)
    let login = try stateLogin()
    let feedback = ServiceFeedback(defaults: defaults) { _ in sample }
    feedback.reset(for: login)
    try await waitForState { feedback.report != nil }
    let notices = feedback.notices(at: start)
    #expect(notices.map(\.threshold) == [1_800, 604_800])
    for notice in notices { feedback.dismiss(notice) }
    let restored = ServiceFeedback(defaults: defaults) { _ in sample }
    restored.reset(for: login)
    try await waitForState { restored.report != nil }
    #expect(restored.notices(at: start).isEmpty)
    #expect(restored.notices(at: start.advanced(by: .seconds(1_500))).map(\.threshold) == [300])
    #expect(restored.notices(at: start.advanced(by: .seconds(518_400))).map(\.threshold) == [86_400])
    #expect(restored.notices(at: start.advanced(by: .seconds(604_800))).isEmpty)
    let changed = ExpiryNotice.due(.login, login: login, expiresAt: 1_901, remaining: 1_800)
    #expect(changed?.id != notices.first?.id)
    restored.reset(for: try stateLogin("b"))
    try await waitForState { restored.report != nil }
    #expect(restored.notices(at: start).map(\.subject) == [.login])
    restored.reset(for: nil)
    #expect(restored.notices(at: start).isEmpty)
}

@MainActor @Test func diagnosticsRejectRetiredLoginsUnmatchedEntriesFailedAndStaleSamples() async throws {
    let old = try stateLogin(), new = try stateLogin("b"), gate = StateSnapshotGate()
    let start = ContinuousClock.now
    let first = try diagnosticFixture(at: start, entry: "retired"), current = try diagnosticFixture(at: start)
    let fail = Mutex(false)
    let feedback = ServiceFeedback { login in
        if login.credential == old.credential { await gate.wait(); return first }
        if fail.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
        return current
    }
    defer { gate.release(); feedback.reset(for: nil) }
    feedback.reset(for: old)
    try await waitForState { gate.entered }
    feedback.reset(for: new)
    feedback.setAdmission(RoomAdmission(roomID: "friends", entryID: "entry-a", identity: "a"))
    try await waitForState { feedback.matchingAdmission(at: start) != nil }
    gate.release()
    await Task.yield()
    #expect(feedback.report?.requestID == "entry-a")
    #expect(feedback.matchingAdmission(at: start)?.attachmentStream == .grace)
    #expect(feedback.matchingAdmission(at: start.advanced(by: .seconds(15))) == nil)
    fail.withLock { $0 = true }
    feedback.refresh()
    try await waitForState { feedback.failed }
    #expect(feedback.matchingAdmission(at: start) == nil)
    fail.withLock { $0 = false }
    feedback.setAdmission(RoomAdmission(roomID: "friends", entryID: "entry-b", identity: "b"))
    try await waitForState { !feedback.failed }
    #expect(feedback.matchingAdmission(at: start) == nil)
    feedback.setAdmission(RoomAdmission(roomID: "other", entryID: "entry-a", identity: "a"))
    #expect(feedback.matchingAdmission(at: start) == nil)
}

@MainActor @Test func foregroundWindowsShareOneFeedAndReconnectFromAFullSnapshot() async throws {
    let login = try stateLogin(), directory = RoomDirectory(), profiles = MemberProfiles()
    profiles.reset(credential: login.credential, server: login.connection.apiURL)
    let fixture = StateFeedFixture([.init(snapshot: stateSnapshot(2)), .init(snapshot: stateSnapshot(4, name: "Updated")),
                                    .init(snapshot: stateSnapshot(1, server: "server-restarted", name: "Restarted"))])
    var invalid: ClientFailure?
    let sync = ClientStateSync(directory: directory, profiles: profiles, makeSource: { fixture.source($0) }) { invalid = $0 }
    let one = UUID(), two = UUID()
    sync.reset(for: login); sync.setVisible(one, true); sync.setVisible(two, true)
    defer { sync.reset(for: nil); profiles.reset(credential: nil, server: nil) }
    try await waitForState { directory.isFresh }
    #expect(fixture.state.withLock { $0.sources == 1 && $0.connections == 1 && $0.snapshots == 1 })
    try fixture.hint(2); try fixture.hint(1)
    try await Task.sleep(for: .milliseconds(30))
    #expect(fixture.state.withLock { $0.snapshots } == 1)
    try fixture.hint(4)
    try await waitForState { directory.rooms.first?.displayName == "Updated" }
    #expect(profiles.members["member_test"]?.displayName == "Updated")
    try fixture.hint(3)
    try await Task.sleep(for: .milliseconds(30))
    #expect(fixture.state.withLock { $0.snapshots } == 2)
    sync.setVisible(one, false)
    #expect(fixture.state.withLock { $0.closes } == 0)
    fixture.disconnect()
    try await waitForState { !directory.isFresh }
    try await waitForState { directory.rooms.first?.displayName == "Restarted" && directory.isFresh }
    #expect(fixture.state.withLock { $0.connections == 2 && $0.snapshots == 3 })
    #expect(invalid == nil)
    sync.setVisible(two, false)
    #expect(!directory.isFresh && fixture.state.withLock { $0.closes } == 1)
}

@MainActor @Test func lateSnapshotsFromRetiredLoginCannotOverwriteTheNewAccount() async throws {
    let old = try stateLogin(), new = try stateLogin("b"), directory = RoomDirectory(), profiles = MemberProfiles(), gate = StateSnapshotGate()
    profiles.reset(credential: old.credential, server: old.connection.apiURL)
    let fixture = StateFeedFixture([.init(snapshot: stateSnapshot(9, name: "Retired"), gate: gate), .init(snapshot: stateSnapshot(1, name: "New login"))])
    let sync = ClientStateSync(directory: directory, profiles: profiles, makeSource: { fixture.source($0) }) { _ in Issue.record("Unexpected invalidation") }
    defer { sync.reset(for: nil); profiles.reset(credential: nil, server: nil) }
    sync.setVisible(UUID(), true); sync.reset(for: old)
    try await waitForState { gate.entered }
    profiles.reset(credential: new.credential, server: new.connection.apiURL); sync.reset(for: new)
    try await waitForState { directory.isFresh }
    gate.release()
    try await Task.sleep(for: .milliseconds(30))
    #expect(directory.rooms.first?.displayName == "New login" && profiles.members["member_test"]?.displayName == "New login")
    #expect(fixture.state.withLock { $0.sources == 2 && $0.closes == 1 })
}

@MainActor @Test func olderSnapshotsAreRejectedBeforeApplyingAndRevocationInvalidatesLogin() async throws {
    let login = try stateLogin(), directory = RoomDirectory(), profiles = MemberProfiles()
    profiles.reset(credential: login.credential, server: login.connection.apiURL)
    let fixture = StateFeedFixture([.init(snapshot: stateSnapshot(5, name: "Current")), .init(snapshot: stateSnapshot(4, name: "Stale"))])
    var invalid: ClientFailure?
    let sync = ClientStateSync(directory: directory, profiles: profiles, makeSource: { fixture.source($0) }) { invalid = $0 }
    defer { sync.reset(for: nil); profiles.reset(credential: nil, server: nil) }
    sync.setVisible(UUID(), true); sync.reset(for: login)
    try await waitForState { directory.isFresh }
    try fixture.hint(6)
    try await waitForState { !directory.isFresh }
    #expect(directory.rooms.first?.displayName == "Current" && profiles.members["member_test"]?.displayName == "Current")
    // Reconnect also preserves the minimum accepted version for this server.
    try await waitForState { fixture.state.withLock { $0.connections >= 2 && $0.snapshots >= 3 } }
    #expect(directory.rooms.first?.displayName == "Current")
    sync.reset(for: nil)
    fixture.state.withLock { $0.replies = [.init(snapshot: stateSnapshot(7))] }
    sync.reset(for: login)
    try await waitForState { directory.isFresh }
    fixture.state.withLock { $0.continuations.last }?.yield(HTTPEvent(name: "revoked", data: Data("{}".utf8)))
    try await waitForState { invalid != nil }
    #expect(invalid?.code == "UNAUTHORIZED")
}
