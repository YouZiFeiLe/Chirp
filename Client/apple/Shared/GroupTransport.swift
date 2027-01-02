import ChirpMLS
import Foundation

extension ClientFailure {
    // A denial or identity failure always wins, even with an unexpected
    // HTTP status. Only these request-local failures can spare a live round.
    var isTransientRoomFailure: Bool {
        let transient = httpStatus == 409 || httpStatus == 429 || httpStatus == 503
        switch ClientErrorCode(rawValue: code) {
        case .tunnelBusy, .networkTimeout, .networkFailure, .networkUnavailable: return httpStatus == nil || transient
        case .conflict, .maintenance, .httpFailure, .internalError: return transient
        default: return false
        }
    }

    var canRetryPermit: Bool {
        if httpStatus != nil { return self == ClientFailure(.tunnelBusy, httpStatus: 429) }
        switch ClientErrorCode(rawValue: code) {
        case .networkTimeout, .networkFailure, .networkUnavailable, .tunnelBusy, .groupLeaseExpired: return true
        default: return false
        }
    }
}

struct RoundReplacement: Error {
    let round: String
    let hash: Data
}

struct MediaPermit {
    static let refreshMS: UInt64 = 1_000
    static let maximumMS: UInt64 = 3_000

    let deadline: ContinuousClock.Instant
    let boxes: CBOR
    let trustBoxes: CBOR
    let ttl: UInt64
    let rotation: RoomRotation

    init(_ response: CBOR, round: String, peerCount: Int, requested: ContinuousClock.Instant,
         now: ContinuousClock.Instant = .now) throws {
        guard case .map(let fields) = response, fields.count == 8, fields["round"] == .text(round), fields["refresh_ms"] == .uint(Self.refreshMS),
              case .uint(let ms) = fields["ttl_ms"], case .array(let reports) = fields["audio_boxes"],
              (0..<10).contains(peerCount), reports.count == peerCount,
              reports.allSatisfy({ $0 == .null || (try? $0.blob.count) == 37 }),
              let trust = fields["trust_boxes"], trust.validBoxes(count: peerCount, size: 42, optional: true),
              let details = fields["rotation"] else {
            throw ClientFailure(.invalidMediaLease)
        }
        deadline = try mediaDeadline(requestStartedAt: requested, milliseconds: ms, now: now)
        do {
            rotation = try RoomRotation(details, round: round, requested: requested, expires: deadline)
        } catch {
            throw ClientFailure(.invalidMediaLease)
        }
        guard rotation.members == peerCount + 1 else { throw ClientFailure(.invalidMediaLease) }
        trustBoxes = trust
        boxes = .array(reports)
        ttl = ms
    }
}

extension APIClient {
    func sendPair(_ admission: RoomAdmission, session: Data, round: String, peer: Data, flight: Int, data: Data,
                  recheck: (() throws -> Void)? = nil) async throws {
        _ = try await group(admission, "pair", round: round, fields: [
            "session": .bytes(session), "peer": .text(peer.hexString), "flight": .uint(UInt64(flight)), "data": .bytes(data)
        ], recheck: recheck)
    }

    func group(_ admission: RoomAdmission, _ op: String, round: String? = nil,
               fields: [String: CBOR] = [:], deadline: ContinuousClock.Instant? = nil,
               recheck: (() throws -> Void)? = nil) async throws -> CBOR {
        var q = admission.fields
        if let round { q["round"] = .text(round) }
        // Empty creator packages and singleton tags are omitted on the wire.
        for (key, value) in fields where value != .bytes(Data()) { q[key] = value }
        return try await post("/room/group/" + op, q, deadline: deadline, recheck: recheck)
    }

    func permit(_ admission: RoomAdmission, session: Data, round: String, boxes: CBOR, trustBoxes: CBOR,
                requested: ContinuousClock.Instant = .now, until limit: ContinuousClock.Instant? = nil,
                timing: ControlRequest? = nil, recheck: (() throws -> Void)? = nil) async throws -> MediaPermit {
        var fields = admission.fields
        fields["session"] = .bytes(session)
        fields["round"] = .text(round)
        fields["audio_boxes"] = boxes
        let peerCount = try boxes.items.count
        guard boxes.validBoxes(count: peerCount, size: 37, optional: true),
              try boxes.items.allSatisfy({ $0 == .null }) || boxes.items.allSatisfy({ $0 != .null }),
              trustBoxes.validBoxes(count: peerCount, size: 42) else { throw ClientFailure(.invalidMediaLease) }
        fields["trust_boxes"] = trustBoxes
        let end = requested + .milliseconds(MediaPermit.maximumMS)
        let (status, response) = try await request("/room/group/permit", .map(fields),
                                                  deadline: min(end, limit ?? end), recheck: recheck, timing: timing)
        if status == 409, case .map(let reply) = response, reply["code"] == .text("ROUND_REPLACED") {
            guard Set(reply.keys) == ["code", "session", "entry_id", "round", "replacement", "hash"],
                  reply["session"] == .bytes(session), reply["entry_id"] == .text(admission.entryID),
                  reply["round"] == .text(round), case .text(let next) = reply["replacement"], next != round,
                  (try? Data(hex: next, count: 32)) != nil, case .bytes(let hash) = reply["hash"], hash.count == 48
            else { throw ClientFailure(.invalidMediaLease) }
            throw RoundReplacement(round: next, hash: hash)
        }
        guard status == 200 else { throw failure(status, response) }
        guard case .map(let reply) = response, reply["session"] == .bytes(session),
              reply["entry_id"] == .text(admission.entryID) else { throw ClientFailure(.invalidMediaLease) }
        return try MediaPermit(response, round: round, peerCount: peerCount, requested: requested)
    }
}

enum ReleasedPlace: String { case reservation, admission, absent }

extension APIClient {
    func leaveRoom(_ admission: RoomAdmission, until deadline: ContinuousClock.Instant? = nil) async throws -> ReleasedPlace {
        // A lost reply can be checked by repeating this exact idempotent
        // withdrawal. "absent" confirms release but says nothing about order.
        let reply: CBOR
        do { reply = try await post("/room/leave", admission.fields, deadline: deadline) }
        catch {
            let failure = ClientFailure.capture(error)
            guard isOpen, failure.isTransientRoomFailure else { throw error }
            reply = try await post("/room/leave", admission.fields, deadline: deadline)
        }
        guard case .map(let fields) = reply, fields.count == 2, fields["entry_id"] == .text(admission.entryID),
              case .text(let value) = fields["released"], let released = ReleasedPlace(rawValue: value)
        else { throw ClientFailure(.invalidResponse) }
        return released
    }
}

/// One sender per visible request and roster revision. Sequence numbers belong
/// to a direction of one pair. Assign them before suspending for any HTTP I/O.
@MainActor final class WaitingReports {
    private struct Answer {
        let peer: RoomMember
        let result: TrustResult
        let sequence: UInt64
        var acknowledged = false

        var wire: CBOR {
            .map(["peer": .text(peer.entry.hexString), "device": .bytes(peer.device),
                  "seq": .uint(sequence), "result": .text(result.rawValue)])
        }
    }

    let session: Data
    let revision: UInt64
    private var answers = [Data: Answer]()
    private var sending: Task<Void, Never>?
    var isSending: Bool { sending != nil }

    init(_ snapshot: GroupSnapshot) {
        session = snapshot.session
        revision = snapshot.revision
    }

    func cancel() {
        sending?.cancel()
        sending = nil
    }

    func update(_ request: WaitingRequest, api: APIClient, admission: RoomAdmission, trust: RoomTrust,
                retryPending: Bool, failed: @escaping (Error) -> Void) throws {
        let peers = request.id == admission.entry ? request.pairs.map(\.member) : [request.applicant]
        var changed = false
        for peer in peers {
            let result = trust.result(for: peer)
            let old = answers[peer.entry]
            guard old?.result != result else { continue }
            let previous = old?.sequence ?? 0
            guard previous < UInt64.max else { throw MLSError.invalid }
            answers[peer.entry] = Answer(peer: peer, result: result, sequence: previous + 1)
            changed = true
        }
        if changed { cancel() }
        guard !isSending, changed || retryPending else { return }
        let pending = peers.compactMap { answers[$0.entry] }.filter { !$0.acknowledged }
        guard !pending.isEmpty else { return }
        let fields: [String: CBOR] = [
            "session": .bytes(session), "roster_revision": .uint(revision), "request_id": .text(request.id.hexString),
            "results": .array(pending.map(\.wire))
        ]
        let deadline = min(request.expires, trust.expires)
        sending = Task { [weak self] in
            guard !Task.isCancelled else { return }
            guard deadline > .now else { self?.sending = nil; return }
            do {
                let reply = try await api.group(admission, "report", fields: fields,
                                                deadline: min(deadline, .now + .seconds(30))) {
                    guard trust.current, deadline > .now else { throw URLError(.timedOut) }
                }
                guard !Task.isCancelled, let self else { return }
                guard trust.current, deadline > .now else { sending = nil; return }
                guard reply == .map([:]) else { throw ClientFailure(.invalidResponse) }
                for answer in pending { answers[answer.peer.entry]?.acknowledged = true }
                sending = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                sending = nil
                // A withdrawal or roster change can overtake this request.
                // Only the room stream/heartbeat decides our own membership.
                let failure = ClientFailure.capture(error)
                if failure.isTransientRoomFailure || (failure.httpStatus == 403 && failure.code == ClientErrorCode.denied.rawValue) { return }
                failed(error)
            }
        }
    }
}

/// One frozen confirmation. A late completion for a rejected submission must
/// never turn a queued retry into evidence that the relay received it.
@MainActor final class RoundConfirmation {
    private final class Attempt { var sent = false }
    private var current = Attempt()
    var possible: Bool { current.sent }
    private(set) var finished = false

    func confirm(recheck: () throws -> Void,
                 send: @MainActor (@escaping () -> Void) async throws -> Void) async throws {
        guard !finished else { return }
        for index in 0...1 {
            try Task.checkCancellation()
            try recheck()
            let previous = current
            let attempt = Attempt()
            attempt.sent = previous.sent
            current = attempt
            do {
                try await send { attempt.sent = true }
                try Task.checkCancellation()
                guard possible else { throw ClientFailure(.groupStateChanged) }
                finished = true
                return
            } catch {
                try Task.checkCancellation()
                let failure = ClientFailure.capture(error)
                if failure == ClientFailure(.tunnelBusy, httpStatus: 429) {
                    current = previous
                    if possible { finished = true; return }
                    guard index == 0 else { throw error }
                    try await Task.sleep(for: .milliseconds(250))
                } else if (500...599).contains(failure.httpStatus ?? 0) ||
                          failure == ClientFailure(.conflict, httpStatus: 409) ||
                          (failure.httpStatus == nil && failure.isTransientRoomFailure) {
                    if index == 1 {
                        guard possible else { throw error }
                        finished = true
                    }
                } else { throw error }
            }
        }
    }
}

/// The scheduling state belongs to exactly one active round. Coalesce local
/// edits and refresh the short proof quickly following a continuous rotation.
@MainActor final class PermitLoop {
    typealias Instant = ContinuousClock.Instant
    private var quick: Int
    var ordinary: Bool { quick == 0 && !wake }
    private let cadence: PermitCadence
    private var ordinaryInFlight = false
    private var backoff = false
    private var wake = false
    private var sleeper: Task<Void, Never>?
    private(set) var next = Instant.now
    private(set) var inFlight = false
    private(set) var completions: UInt64 = 0
    var job: Task<Void, Never>?

    init(continuous: Bool, peers: Int, cadence: PermitCadence = PermitCadence()) {
        quick = continuous && peers > 0 ? 4 : 0
        self.cadence = cadence
    }
    func cancel() {
        job?.cancel()
        job = nil
        sleeper?.cancel()
    }
    func dueSoon(at now: Instant, lease: Instant?) -> Bool {
        inFlight || next <= now + .milliseconds(300) || (lease ?? now) <= now + .milliseconds(1300)
    }
    func notifyChange() {
        guard !backoff, quick == 0 || (quick == 1 && inFlight) else { return }
        wake = true
        sleeper?.cancel()
    }
    func begin(at start: Instant = .now) {
        // All tickets consume the rolling budget, including rapid exchanges
        // and user wakeups. Only ordinary successes adjust the next timer.
        cadence.start(start)
        ordinaryInFlight = ordinary
        inFlight = true
        wake = false
        backoff = false
    }
    @discardableResult
    func complete(start: Instant, done: Instant, success: Bool, evidence: Instant?, busy: Bool = false) -> Instant {
        inFlight = false
        completions &+= 1
        backoff = !success
        if quick > 1, success {
            quick -= 1
            next = max(done, start + .milliseconds((4 - quick) * 100))
        } else {
            let earliest = done + .milliseconds(150)
            next = max(earliest, start + .seconds(1))
            if quick == 0, success, let evidence, evidence > done + .milliseconds(300) {
                // A 300 ms link still needs time to process and publish the
                // reply. Move only the next regular request, never the
                // expiry or any of the four single-flight rotation requests.
                let lead = min(.milliseconds(500), max(.milliseconds(300), start.duration(to: done) + .milliseconds(50)))
                next = min(next, max(earliest, evidence - lead))
            }
            quick = 0
            if backoff { wake = false }
        }
        let baseline = next
        if !success { cadence.failed(busy: busy, at: done) }
        else if ordinaryInFlight { next = cadence.next(start: start, done: done, planned: baseline) }
        return baseline
    }
    func pause() async {
        guard !wake, !Task.isCancelled, next > .now else { return }
        let sleep = Task<Void, Never> { [next] in
            do { try await Task.sleep(until: next, clock: .continuous) } catch {}
        }
        sleeper = sleep
        await sleep.value
        sleeper = nil
    }
}
