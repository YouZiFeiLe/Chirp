import Foundation
import Observation
import ChirpMLS

/// Display only. Media leases, credentials and signed proofs enforce their own deadlines.
struct ServerTimeSample: Equatable, Sendable {
    let seconds: Int64
    let sampledAt: ContinuousClock.Instant

    static func valid(_ seconds: Int64) -> Bool { (1...253_402_300_799).contains(seconds) }

    func remaining(until expiry: Int64, at now: ContinuousClock.Instant = .now) -> Int {
        let elapsed = max(0, sampledAt.duration(to: now).components.seconds)
        return Int(max(0, expiry - seconds - elapsed))
    }
}

struct MaintenanceWindow: Decodable, Equatable, Sendable {
    let revision: UInt64
    let active: Bool
    let startedAt: Int64
    let deadlineAt: Int64

    enum CodingKeys: String, CodingKey {
        case revision, active, startedAt = "started_at", deadlineAt = "deadline_at"
    }

    var isValid: Bool {
        active ? ServerTimeSample.valid(startedAt) && ServerTimeSample.valid(deadlineAt) && deadlineAt > startedAt
               : startedAt == 0 && deadlineAt == 0
    }
}

struct PersonalDiagnostics: Decodable, Sendable {
    enum Stream: String, Decodable, Sendable { case connected, grace, disconnected, unavailable, unknown }

    struct Admission: Decodable, Sendable {
        let roomID: String
        let entryID: String
        let expiresAt: Int64
        let attachmentStream: Stream
        let uploads: Int
        let pausedUploads: Int
        let pendingDownloads: Int

        enum CodingKeys: String, CodingKey {
            case roomID = "room_id", entryID = "entry_id", expiresAt = "admission_expires_at"
            case attachmentStream = "attachment_stream", uploads, pausedUploads = "paused_uploads", pendingDownloads = "pending_downloads"
        }
    }

    let serverTime: Int64
    let credentialExpiresAt: Int64
    let deviceExpiresAt: Int64
    let admission: Admission?

    enum CodingKeys: String, CodingKey {
        case serverTime = "server_time", credentialExpiresAt = "credential_expires_at", deviceExpiresAt = "device_expires_at", admission
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        serverTime = try values.decode(Int64.self, forKey: .serverTime)
        credentialExpiresAt = try values.decode(Int64.self, forKey: .credentialExpiresAt)
        deviceExpiresAt = try values.decode(Int64.self, forKey: .deviceExpiresAt)
        admission = try values.decode(Admission?.self, forKey: .admission)
        guard ServerTimeSample.valid(serverTime), ServerTimeSample.valid(credentialExpiresAt),
              ServerTimeSample.valid(deviceExpiresAt), credentialExpiresAt > serverTime, deviceExpiresAt > serverTime else {
            throw ClientFailure(.invalidResponse)
        }
        if let admission {
            guard VoiceRooms.validID(admission.roomID), VoiceRooms.validID(admission.entryID),
                  ServerTimeSample.valid(admission.expiresAt), admission.expiresAt > serverTime,
                  admission.uploads >= 0, admission.pausedUploads >= 0, admission.pendingDownloads >= 0 else {
                throw ClientFailure(.invalidResponse)
            }
        }
    }
}

struct DiagnosticReport: Sendable {
    let diagnostics: PersonalDiagnostics
    let clock: ServerTimeSample
    let requestID: String?
}

struct ExpiryNotice: Identifiable, Equatable {
    enum Subject: String { case login, device }
    let id: String
    let subject: Subject
    let expiresAt: Int64
    let threshold: Int
    var urgent: Bool { threshold == (subject == .login ? 300 : 86_400) }

    static func due(_ subject: Subject, login: ClientSession, expiresAt: Int64, remaining: Int) -> Self? {
        let thresholds = subject == .login ? [300, 1_800] : [86_400, 604_800]
        guard remaining > 0, let threshold = thresholds.first(where: { remaining <= $0 }) else { return nil }
        // A restored login has a new bearer. Persist only an opaque acknowledgement key.
        let scope = subject == .login ? login.participantIdentity : login.deviceIdentity.leafKey
        let key = [login.connection.apiURL.absoluteString, login.connection.passkeyOrigin.absoluteString,
                   login.member.id, subject.rawValue, scope, String(expiresAt), String(threshold)]
        let id = V5Crypto.hash(V5Crypto.message("Chirp local reminder", key))
        return Self(id: id, subject: subject, expiresAt: expiresAt, threshold: threshold)
    }
}

@MainActor @Observable
final class ServiceFeedback {
    typealias Fetch = @Sendable (ClientSession) async throws -> DiagnosticReport
    private let fetch: Fetch
    private let defaults: UserDefaults
    private static let dismissedKey = "dismissedExpiryReminders"
    private var dismissed: [String]
    private var login: ClientSession?
    private var admission: RoomAdmission?
    private var sampledAdmission: PersonalDiagnostics.Admission?
    private var windows: Set<UUID> = []
    private var pages: Set<UUID> = []
    @ObservationIgnored private var task: Task<Void, Never>?
    private(set) var report: DiagnosticReport?
    private(set) var failed = false
    private(set) var clock: ServerTimeSample?
    private(set) var maintenanceDeadline: Int64?
    var clockChanged: ((ServerTimeSample?) -> Void)?

    init(defaults: UserDefaults = .standard, fetch: @escaping Fetch = { login in
        let api = APIClient(baseURL: login.connection.apiURL, credential: login.credential)
        defer { api.close() }
        return try await api.diagnostics()
    }) {
        self.defaults = defaults
        self.fetch = fetch
        dismissed = defaults.stringArray(forKey: Self.dismissedKey) ?? []
    }

    func reset(for login: ClientSession?) {
        self.login = login
        admission = nil
        sampledAdmission = nil
        report = nil
        failed = false
        maintenanceDeadline = nil
        clock = nil
        clockChanged?(nil)
        refresh()
    }

    func updateDirectory(_ window: MaintenanceWindow, time: ServerTimeSample) {
        maintenanceDeadline = window.active ? window.deadlineAt : nil
        sample(time)
    }

    private func sample(_ time: ServerTimeSample) {
        if let clock, time.sampledAt < clock.sampledAt { return }
        clock = time
        clockChanged?(time)
    }

    func setAdmission(_ value: RoomAdmission?) {
        guard admission != value else { return }
        admission = value
        sampledAdmission = nil
        refresh()
    }

    func setVisible(_ id: UUID, _ visible: Bool, diagnostics: Bool = false) {
        if visible {
            let added = diagnostics ? pages.insert(id).inserted : windows.insert(id).inserted
            if added { refresh() }
            return
        }
        if diagnostics { pages.remove(id) } else { windows.remove(id) }
        if windows.isEmpty && pages.isEmpty { task?.cancel() }
    }

    func refresh() {
        task?.cancel()
        guard let login else { return }
        task = Task { [weak self, fetch] in
            while !Task.isCancelled {
                do {
                    let report = try await fetch(login)
                    try Task.checkCancellation()
                    self?.apply(report)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.failed = true
                }
                guard let delay = self?.refreshInterval else { return }
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
    }

    private func apply(_ value: DiagnosticReport) {
        report = value
        failed = false
        sample(value.clock)
        sampledAdmission = value.diagnostics.admission.flatMap {
            $0.roomID == admission?.roomID && $0.entryID == admission?.entryID ? $0 : nil
        }
    }

    private var refreshInterval: Duration? {
        if !pages.isEmpty { return .seconds(5) }
        if windows.isEmpty { return nil }
        return .seconds(failed ? 5 : 60)
    }

    func matchingAdmission(at now: ContinuousClock.Instant = .now) -> PersonalDiagnostics.Admission? {
        guard !failed, let report, let value = sampledAdmission, now >= report.clock.sampledAt,
              report.clock.sampledAt.duration(to: now) < .seconds(15),
              report.clock.remaining(until: value.expiresAt, at: now) > 0 else { return nil }
        return value
    }

    func notices(at now: ContinuousClock.Instant = .now) -> [ExpiryNotice] {
        guard let login, let report else { return [] }
        let deadlines: [(ExpiryNotice.Subject, Int64)] = [
            (.login, report.diagnostics.credentialExpiresAt), (.device, report.diagnostics.deviceExpiresAt)
        ]
        return deadlines.compactMap { subject, expiry in
            let remaining = report.clock.remaining(until: expiry, at: now)
            guard let notice = ExpiryNotice.due(subject, login: login, expiresAt: expiry, remaining: remaining),
                  !dismissed.contains(notice.id) else { return nil }
            return notice
        }
    }

    func dismiss(_ notice: ExpiryNotice) {
        guard !dismissed.contains(notice.id) else { return }
        dismissed = Array((dismissed + [notice.id]).suffix(128))
        defaults.set(dismissed, forKey: Self.dismissedKey)
    }

    func clearReminders() {
        dismissed.removeAll()
        defaults.removeObject(forKey: Self.dismissedKey)
    }
}
