import Foundation

struct RoomRejoinDetails: Encodable, Sendable {
    let cause: RecoverableRoomLoss
    let attempt: Int
    let loginRestored: Bool
}

/// Terminal reasons form a closed allowlist. A refused or malformed request,
/// a normal stream EOF and a user cancellation are never transport evidence.
enum RecoverableRoomLoss: String, Encodable, Sendable {
    case tunnel, transport, signal, lease

    static func transport(_ failure: ClientFailure) -> Bool {
        guard failure.httpStatus == nil else { return false }
        switch ClientErrorCode(rawValue: failure.code) {
        case .networkFailure, .networkTimeout, .networkUnavailable: return true
        default: return false
        }
    }

    /// Check the underlying error before mapping it to a user-facing code.
    /// In particular ClientFailure.capture maps all URL errors to a small
    /// set of codes, including cancellation and certificate failures.
    @MainActor static func isNetworkError(_ error: any Error) -> Bool {
        if let failure = error as? ClientFailure { return transport(failure) }
        return (error as? URLError)?.code != .cancelled && ApplicationSession.transportInterrupted(error)
    }

    static func classify(_ source: RoomEndSource?, _ failure: ClientFailure?,
                         signalLost: Bool = false) -> Self? {
        guard let failure, failure.httpStatus == nil else { return nil }
        switch source {
        case .leaseExpired where failure == ClientFailure(.groupLeaseExpired): return .lease
        case .tunnel where transport(failure): return .tunnel
        case .signal where signalLost:
            return failure == ClientFailure(.voiceDisconnected) || failure == ClientFailure(.voiceConnectionFailed) ? .signal : nil
        case .heartbeat, .roomStream, .permit: return transport(failure) ? .transport : nil
        default: return nil
        }
    }
}

/// Scoped to one explicit visit. Keep only the information needed for a
/// fresh preflight. Never persist the password or reuse a preflight ticket.
@MainActor final class RoomVisit {
    let site: ServerConnection
    let owner: TrustedDevice
    let roomID: String
    private let name: String
    private let locked: Bool
    private var secret: Data
    let audio: CallAudioController
    let makeController: @MainActor () -> CallController

    init(site: ServerConnection, owner: TrustedDevice, room: LobbyRoom, password: String,
         audio: CallAudioController, makeController: @escaping @MainActor () -> CallController) {
        self.site = site
        self.owner = owner
        roomID = room.id
        name = room.name
        locked = room.passwordRequired
        secret = locked ? Data(password.utf8) : Data()
        self.audio = audio
        self.makeController = makeController
    }

    var password: String { String(decoding: secret, as: UTF8.self) }

    func matches(_ room: LobbyRoom) -> Bool {
        room.id == roomID && room.name == name && room.passwordRequired == locked
    }

    isolated deinit { secret.resetBytes(in: secret.indices) }
}

/// One budget spans login changes, reservation, waiting, key installation
/// and media startup. A reservation alone never resets the counter.
@MainActor final class RoomRejoin {
    typealias Instant = ContinuousClock.Instant
    static let maximum = 3
    private static let delays: [Duration] = [.milliseconds(400), .seconds(1), .seconds(2)]
    let visit: RoomVisit
    let deadline: Instant
    let cause: RecoverableRoomLoss
    private(set) var attempts = 0
    private(set) var prior: RoomWithdrawal
    private(set) var entries: Set<Data>
    private var wasAdmitted: Bool
    private let inputGeneration: UUID
    private let interruptionGeneration: UUID
    private var open: Bool
    private(set) var attemptDeadline: Instant?
    var timer: Task<Void, Never>?
    var span: ClientLog.Span?

    init(visit: RoomVisit, cause: RecoverableRoomLoss, prior: RoomWithdrawal, open: Bool, now: Instant = .now) {
        self.visit = visit
        self.cause = cause
        self.prior = prior
        wasAdmitted = true
        entries = [prior.place.entry]
        self.open = open
        inputGeneration = visit.audio.inputGeneration
        interruptionGeneration = visit.audio.interruptionGeneration
        deadline = now + .seconds(60)
    }

    var openMicrophone: Bool { open && visit.audio.inputGeneration == inputGeneration }
    var interrupted: Bool { visit.audio.interruptionGeneration != interruptionGeneration }
    func mute() { open = false }

    func lost(_ place: RoomWithdrawal, admitted: Bool) {
        prior = place
        wasAdmitted = admitted
        entries.insert(place.place.entry)
    }

    func delay(at now: Instant = .now) throws -> Duration {
        guard attempts < Self.maximum, now + Self.delays[attempts] < deadline else {
            throw ClientFailure(.networkTimeout)
        }
        return Self.delays[attempts]
    }

    func begin(at now: Instant = .now) throws {
        guard attempts < Self.maximum, now < deadline else { throw ClientFailure(.networkTimeout) }
        attempts += 1
        attemptDeadline = min(deadline, now + .seconds(20))
    }

    func endAttempt() { attemptDeadline = nil }

    /// A remote kick can close voice before it closes the ordered stream.
    /// On a surviving login, require proof that *our* leave removed the old
    /// place. Matching "absent" cannot distinguish an earlier kick from EOF.
    func checkRelease(on api: APIClient) throws {
        // Resuming a login cannot undo negative evidence already received on
        // the old tunnel. A lost reply on that tunnel is never replayed here.
        if case .success(let kind) = prior.outcome, kind == .absent || (wasAdmitted && kind != .admission) {
            throw ClientFailure(.groupStateChanged)
        }
        if case .failure(let failure) = prior.outcome, !RecoverableRoomLoss.transport(failure) { throw failure }
        guard prior.loginID == api.loginID else { return }
        guard api.withdrawal === prior, prior.drained, case .success = prior.outcome else {
            throw ClientFailure(.groupStateChanged)
        }
    }

    isolated deinit { timer?.cancel() }
}
