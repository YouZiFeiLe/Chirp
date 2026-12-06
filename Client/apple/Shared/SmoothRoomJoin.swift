import Foundation
import ChirpMLS

struct JoinConsent: Codable, Equatable, Sendable {
    let base: UInt64, groupID: String, roster: String, entrant: String, firstSlot: Int32
    let identity: String, version: Int64, expires: Int64, approved: Bool
    var signature = ""
    enum CodingKeys: String, CodingKey {
        case base = "base_generation", groupID = "group_id", roster = "roster_hash", firstSlot = "first_slot", expires = "expires_at"
        case entrant, identity, version, approved, signature
    }
    var message: Data {
        V5Crypto.message("Chirp smooth join consent v1", [String(base), groupID, roster, entrant, String(firstSlot), identity,
                                                          String(version), String(expires), String(approved)])
    }
    func validate(target: JoinTarget, signer: String, leafKey: String, now: Int64) throws {
        guard base == target.base, groupID == target.groupID, roster == target.roster, entrant == target.entrant,
              firstSlot == target.slot, identity == signer, version >= 0, expires > now, expires <= now + 120 else { throw V5IdentityError.invalid }
        try V5Crypto.verify(key: leafKey, signature: signature, message: message)
    }
}

struct JoinCandidate: Decodable, Sendable {
    let generation: UInt64, entrant: String, firstSlot: Int32, phase: String, leader: String, members: [MLSPeer]
    let consents: [String: JoinConsent]?, welcome: String?, confirmation: String?
    enum CodingKeys: String, CodingKey { case generation, entrant, firstSlot = "first_slot", phase, leader, members, consents, welcome, confirmation }
}

enum AdmissionProgress: Equatable {
    case preparing
    case queued(position: Int, deadline: ContinuousClock.Instant)
    case full(retryAt: ContinuousClock.Instant, deadline: ContinuousClock.Instant)
    case candidate(String)
    case fallback(deadline: ContinuousClock.Instant, rejected: Bool)
    case committing
}

typealias AdmissionUpdate = @MainActor (AdmissionProgress) async throws -> Void

struct JoinQueueWait: Equatable, Sendable {
    let position: Int
    let retry: Duration
}

struct JoinReply: Decodable {
    let roomID: String, protocolName: String, serverID: String, sessionID: String, generation: UInt64, status: String
    let candidate: JoinCandidate?, rotationRevision: UInt64?, committed: GroupSnapshot?
    let queue: JoinQueueWait?
    enum CodingKeys: String, CodingKey {
        case roomID = "room_id", protocolName = "protocol", serverID = "server_id", sessionID = "session_id", generation
        case status = "join_status", candidate = "join_candidate", rotationRevision = "rotation_revision"
        case position = "queue_position", retry = "retry_after_ms", idle = "queue_idle_ms"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roomID = try c.decode(String.self, forKey: .roomID); protocolName = try c.decode(String.self, forKey: .protocolName)
        serverID = try c.decode(String.self, forKey: .serverID); sessionID = try c.decode(String.self, forKey: .sessionID)
        generation = try c.decode(UInt64.self, forKey: .generation); status = try c.decode(String.self, forKey: .status)
        rotationRevision = try c.decodeIfPresent(UInt64.self, forKey: .rotationRevision)
        candidate = try c.decodeIfPresent(JoinCandidate.self, forKey: .candidate)
        committed = status == "committed" ? try GroupSnapshot(from: decoder) : nil
        if status == "busy" {
            let position = try c.decode(Int.self, forKey: .position)
            let retry = try c.decode(Int.self, forKey: .retry)
            let idle = try c.decode(Int.self, forKey: .idle)
            guard (1...64).contains(position), retry > 0, retry < idle, candidate == nil else {
                throw ClientFailure(.invalidGroupResponse)
            }
            queue = JoinQueueWait(position: position, retry: .milliseconds(retry))
        } else {
            guard !c.contains(.position), !c.contains(.retry), !c.contains(.idle) else { throw ClientFailure(.invalidGroupResponse) }
            queue = nil
        }
    }
}

struct JoinTarget {
    let roomID: String, serverID: String, sessionID: String, base: UInt64, generation: UInt64
    let entrant: String, roster: String, slot: Int32
    var groupID: String { "\(roomID)/\(serverID)/\(sessionID)/\(generation)" }
}

// Candidate proofs and MLS materials have no access to an active media adapter.
@MainActor
final class SmoothJoinRound {
    let target: JoinTarget
    let policy: V5RoomPolicy
    let binding: V5EntryBinding
    let native: MLSClient
    let social: SocialIdentity
    let device: DeviceIdentityStore
    let resident: Bool
    let observation = UUID()
    let deadline = ContinuousClock.now.advanced(by: .seconds(18))
    private var observed = false
    private var vote: JoinConsent?
    private(set) var consents: [String: JoinConsent] = [:]
    private(set) var package = "", confirmation = ""
    private var welcome = ""
    private(set) var acknowledged = false
    private(set) var lifetime = KeyLifetime()

    init(roomID: String, serverID: String, sessionID: String, base: UInt64, candidate: JoinCandidate,
         policy: V5RoomPolicy, binding: V5EntryBinding, native: MLSClient, social: SocialIdentity, device: DeviceIdentityStore, resident: Bool) throws {
        try policy.validate()
        guard roomID == policy.roomID, !sessionID.isEmpty, !serverID.isEmpty, base > 0,
              candidate.generation > base, (0...1).contains(candidate.firstSlot) else { throw V5IdentityError.invalid }
        self.policy = policy; self.binding = binding; self.native = native; self.social = social; self.device = device; self.resident = resident
        target = JoinTarget(roomID: roomID, serverID: serverID, sessionID: sessionID, base: base, generation: candidate.generation,
                            entrant: candidate.entrant, roster: V5Crypto.rosterHash(candidate.members.compactMap(\.binding)), slot: candidate.firstSlot)
        try validateMembers(candidate.members, leader: candidate.leader)
    }

    func request(_ op: String, entryID: String) -> GroupRequest {
        GroupRequest(roomID: target.roomID, entryID: entryID, serverID: target.serverID, sessionID: target.sessionID,
                     generation: target.base, operation: op, joinGeneration: target.generation)
    }
    func release() { social.releaseCandidate(observation) }

    private func validateMembers(_ peers: [MLSPeer], leader: String) throws {
        let ids = peers.map(\.identity)
        guard peers.count >= 2, ids == ids.sorted(), ids.first == leader, ids.contains(target.entrant),
              (binding.identity != target.entrant) == resident, peers.first(where: { $0.identity == binding.identity })?.binding == binding,
              Set(peers.map(\.publicKey)).count == peers.count, V5Crypto.rosterHash(peers.compactMap(\.binding)) == target.roster else { throw V5IdentityError.changed }
        _ = try V5Crypto.validateRoster(peers, policy: policy, groupID: target.groupID, epoch: 0)
    }

    // The coordinator omits KeyPackage bytes after publishing the Welcome. Its signed offers remain.
    private func validatePublishedOffers(_ peers: [MLSPeer], confirmation: String) throws {
        _ = try V5Crypto.bytes(confirmation, count: 32)
        for peer in peers {
            guard let offer = peer.offer, offer.groupID == target.groupID, offer.keyEpoch == 0,
                  offer.policyHash == policy.digest, offer.rosterHash == target.roster else { throw V5IdentityError.invalid }
            _ = try V5Crypto.bytes(offer.keyPackageHash, count: 32)
            try V5Crypto.verify(key: peer.publicKey, signature: offer.signature, message: offer.message)
            if let ready = peer.ready {
                guard ready.groupID == target.groupID, ready.keyEpoch == 0, ready.policyHash == policy.digest,
                      ready.rosterHash == target.roster, ready.confirmation == confirmation else { throw V5IdentityError.invalid }
                try V5Crypto.verify(key: peer.publicKey, signature: ready.signature, message: ready.message)
            }
        }
    }

    func locallyApproved(_ peers: [MLSPeer]) throws -> Bool {
        guard social.voiceAllowed, social.failure == nil else { throw V5IdentityError.expired }
        var approved = true
        for peer in peers {
            let account = MemberProfile.memberID(for: peer.identity)
            guard let device = peer.binding?.device, social.deviceAuthorized(device), !social.blocked(accountID: account, device: device) else { throw V5IdentityError.untrusted }
            if peer.identity != binding.identity && !social.hasTrustRecord(accountID: account, device: device) { approved = false }
        }
        return approved
    }

    func step(_ c: JoinCandidate, entryID: String, current: GroupSnapshot?) async throws -> GroupRequest? {
        try Task.checkCancellation()
        guard deadline > .now, c.generation == target.generation, c.entrant == target.entrant, c.firstSlot == target.slot,
              ["trust", "finishing_rotation", "collecting", "welcoming", "confirming", "ready"].contains(c.phase) else { throw ClientFailure(.groupMembershipLost) }
        try validateMembers(c.members, leader: c.leader)
        if let current {
            let epoch = current.rotation.flatMap { $0.phase == "switching" ? $0.epoch : nil } ?? current.keyEpoch ?? 0
            guard current.generation == target.base, current.sessionID == target.sessionID, current.serverID == target.serverID,
                  target.slot == (current.slot(for: epoch) ^ 1),
                  Set(c.members.filter { $0.identity != c.entrant }.compactMap { $0.binding?.digest }) == current.rosterBindings else { throw V5IdentityError.changed }
        }
        let now = Int64(Date().timeIntervalSince1970)
        let votes = c.consents ?? [:]
        guard Set(votes.keys).isSubset(of: c.members.map(\.identity)), c.phase == "trust" || votes.count == c.members.count else { throw V5IdentityError.invalid }
        for peer in c.members {
            if let v = votes[peer.identity] { try v.validate(target: target, signer: peer.identity, leafKey: peer.binding!.device.leafKey, now: now); guard v.approved else { throw V5IdentityError.untrusted } }
        }
        if !observed { try await social.observeCandidate(observation, members: c.members); observed = true }
        try Task.checkCancellation()
        guard deadline > .now else { throw ClientFailure(.groupUpdateTimedOut) }
        let approved = try locallyApproved(c.members)
        if vote?.approved != approved {
            var v = JoinConsent(base: target.base, groupID: target.groupID, roster: target.roster, entrant: target.entrant,
                                firstSlot: target.slot, identity: binding.identity, version: social.verifiedSocialVersion, expires: now + 90, approved: approved)
            v.signature = try device.signIdentityMessage(v.message); vote = v
        }
        if votes[binding.identity] != vote {
            var r = request("admit_consent", entryID: entryID); r.consent = vote; return r
        }
        guard approved, c.phase != "trust", c.phase != "finishing_rotation", current?.rotation == nil else { return nil }
        consents = votes
        guard let own = c.members.first(where: { $0.identity == binding.identity }) else { throw V5IdentityError.changed }
        if c.phase == "collecting" {
            if package.isEmpty { package = try await (resident ? native.stagedKeyPackage() : native.keyPackage()) }
            if !own.keyPackage.isEmpty { guard package == own.keyPackage else { throw V5IdentityError.changed }; return nil }
            guard let bytes = Data(base64Encoded: package) else { throw V5IdentityError.invalid }
            var offer = V5RoundProof(groupID: target.groupID, keyEpoch: 0, policyHash: policy.digest, rosterHash: target.roster, keyPackageHash: V5Crypto.hash(bytes))
            offer.signature = try await native.sign(offer.message)
            var r = request("admit_package", entryID: entryID); r.keyPackage = package; r.offer = offer; return r
        }
        guard let bytes = Data(base64Encoded: package), !bytes.isEmpty,
              own.offer?.keyPackageHash == V5Crypto.hash(bytes) else { throw V5IdentityError.changed }
        if c.phase == "welcoming" {
            guard own.keyPackage == package, c.members.allSatisfy({ !$0.keyPackage.isEmpty }) else { throw V5IdentityError.changed }
        } else {
            try validatePublishedOffers(c.members, confirmation: c.confirmation ?? "")
        }
        if c.phase == "welcoming" && c.leader != binding.identity { return nil }
        if confirmation.isEmpty {
            try await native.approve(groupID: target.groupID, members: c.members, authorizationHash: social.authorizationHash(for: c.members))
            lifetime.begin()
            if c.phase == "welcoming" {
                let result = try await (resident ? native.createStaged(groupID: target.groupID, members: c.members, keyEpoch: 0) : native.create(groupID: target.groupID, members: c.members))
                welcome = result.welcome; confirmation = result.confirmation
            } else {
                guard let welcome = c.welcome, !welcome.isEmpty else { throw V5IdentityError.invalid }
                confirmation = try await (resident ? native.joinStaged(groupID: target.groupID, members: c.members, welcome: welcome, keyEpoch: 0) : native.join(groupID: target.groupID, members: c.members, welcome: welcome))
            }
        }
        if c.phase == "welcoming" {
            var r = request("admit_publish", entryID: entryID); r.welcome = welcome; r.confirmation = confirmation; return r
        }
        guard !confirmation.isEmpty, confirmation == c.confirmation else { throw ClientFailure(.groupConfirmationMismatch) }
        if !acknowledged {
            _ = try await native.keyLifetimeMilliseconds(staged: resident)
            for peer in c.members {
                var key = try await native.senderKey(for: peer.identity, staged: resident)
                key.resetBytes(in: 0..<key.count)
            }
            acknowledged = true
        }
        if own.ready == nil {
            var ready = V5ReadyProof(groupID: target.groupID, keyEpoch: 0, policyHash: policy.digest, rosterHash: target.roster, confirmation: confirmation)
            ready.signature = try await native.sign(ready.message)
            var r = request("admit_ack", entryID: entryID); r.confirmation = confirmation; r.ready = ready; return r
        }
        if c.phase == "ready" {
            _ = try V5Crypto.validateRoster(c.members, policy: policy, groupID: target.groupID, epoch: 0, confirmation: confirmation)
            if !resident { return request("admit_commit", entryID: entryID) }
        }
        return nil
    }

    func validateCommit(_ state: GroupSnapshot) throws {
        guard acknowledged, lifetime.isValid(), state.groupID == target.groupID, state.joinSource == target.base,
              state.firstSlot ?? 0 == target.slot, state.keyEpoch ?? 0 == 0, state.identityPolicy == policy,
              state.phase == "ready", !state.suspended, !confirmation.isEmpty, confirmation == state.confirmation,
              consents.count == state.members.count else { throw ClientFailure(.groupConfirmationMismatch) }
        try validateMembers(state.members, leader: state.leader)
        try validatePublishedOffers(state.members, confirmation: confirmation)
        _ = try V5Crypto.validateRoster(state.members, policy: policy, groupID: target.groupID, epoch: 0, confirmation: confirmation)
        guard try locallyApproved(state.members) else { throw V5IdentityError.untrusted }
        for peer in state.members {
            guard let v = consents[peer.identity], v.approved else { throw V5IdentityError.untrusted }
            try v.validate(target: target, signer: peer.identity, leafKey: peer.binding!.device.leafKey, now: Int64(Date().timeIntervalSince1970))
        }
    }
}

struct RoomReservation: Decodable, Sendable {
    let roomID: String, entryID: String, identity: String, displayName: String, livekitURL: String
    let sequence: Int64, expires: Int64
    enum CodingKeys: String, CodingKey {
        case roomID = "room_id", entryID = "entry_id", identity = "participant_identity", displayName = "display_name"
        case livekitURL = "livekit_url", sequence = "join_sequence", expires = "admission_expires_at"
    }
    func response(token: String) -> JoinResponse {
        JoinResponse(livekitURL: livekitURL, roomID: roomID, displayName: displayName, entryID: entryID, joinSequence: sequence,
                     admissionExpiresAt: expires, participantIdentity: identity, token: token, keyProtocol: VoiceRooms.keyProtocol,
                     mediaTransport: "udp", e2eeRequired: true)
    }
}

@MainActor
extension RoomIdentity {
    func coordinateAdmission(api: APIClient, login: ClientSession, roomID: String, sequence: Int64,
                             password: String?, progress: AdmissionUpdate) async throws -> (JoinResponse, SmoothJoinRound?) {
        async let configuration = api.groupConfiguration(roomID: roomID, login: login)
        let proof = try await api.preflight(roomID: roomID, sequence: sequence, password: password)
        try proof.validate(roomID: roomID, sequence: sequence, login: login)
        let config = try await configuration
        try config.validate(roomID: roomID, passkeyOrigin: login.connection.passkeyOrigin)
        let policy = config.identityPolicy
        try await progress(.preparing)
        try Task.checkCancellation()
        // A reserve may succeed before a lost response. Resolve it using the same proof even on cancellation.
        let reservation = try await Task {
            do { return try await api.reserve(roomID: roomID, sequence: sequence, proof: proof.proof) }
            catch is URLError { return try await api.reserve(roomID: roomID, sequence: sequence, proof: proof.proof) }
        }.value
        let reserved = reservation.response(token: "")
        guard reserved.matchesAdmission(roomID: roomID, sequence: sequence, login: login) else { throw ClientFailure(.invalidAdmission) }
        let proofDeadline = ContinuousClock.now.advanced(by: .seconds(Double(proof.expiresAt) - Date().timeIntervalSince1970))
        let rejected: Bool
        do {
            try Task.checkCancellation()
            try reserved.validate(roomID: roomID, sequence: sequence, login: login)
            guard reservation.expires <= Int64(Date().timeIntervalSince1970) + 30 else { throw ClientFailure(.invalidAdmission) }
            _ = try ServerAddress.validate(reservation.livekitURL, websocket: true)
            switch try await prepareReservation(reserved, config: config, policy: policy, login: login, progress: progress) {
            case let .fallback(wasRejected):
                rejected = wasRejected
            case let .committed(round):
                do {
                    let token = try await api.freshMediaToken(reserved.admission)
                    try Task.checkCancellation()
                    return (reservation.response(token: token), round)
                } catch {
                    round.release()
                    throw error
                }
            }
        } catch {
            await Task { try? await api.leave(reserved.admission) }.value
            throw error
        }
        await Task { try? await api.leave(reserved.admission) }.value
        try Task.checkCancellation()
        try await progress(.fallback(deadline: proofDeadline, rejected: rejected))
        guard social.voiceAllowed else { throw V5IdentityError.expired }
        try await progress(.committing)
        return (try await api.completeJoin(proof, roomID: roomID, sequence: sequence, login: login), nil)
    }

    private enum ReservationResult {
        case committed(SmoothJoinRound)
        case fallback(rejected: Bool)
    }

    private func prepareReservation(_ reserved: JoinResponse, config: GroupConfiguration, policy: V5RoomPolicy, login: ClientSession,
                                    progress: AdmissionUpdate) async throws -> ReservationResult {
        let admission = reserved.admission
        let native = try MLSClient(identity: admission.identity)
        let publicKey = try await native.publicKey()
        let binding = try identity.entryBinding(login: login, admission: admission, mlsKey: publicKey, policy: policy)
        try await native.authorize(policy: policy, origin: policy.origin, roomID: admission.roomID)
        let transport = GroupTransport(baseURL: login.connection.endpoints.groupBaseURL, login: login, admission: admission, native: native, publicKey: publicKey)
        defer { transport.close() }
        let end = ContinuousClock.now.advanced(by: .seconds(min(20, Double(reserved.admissionExpiresAt) - Date().timeIntervalSince1970)))
        let initial = GroupRequest(roomID: admission.roomID, entryID: admission.entryID, serverID: config.serverID,
                                   operation: "admit_prepare", smoothRotation: true, smoothJoin: true, binding: binding)
        var action = initial, round: SmoothJoinRound?, transferred = false
        var commitSent = false
        defer { if !transferred { round?.release() } }
        do {
            while end > .now {
                try Task.checkCancellation()
                guard social.voiceAllowed else { throw V5IdentityError.expired }
                if action.operation == "admit_commit", !commitSent {
                    try await progress(.committing)
                    commitSent = true
                }
                let reply: JoinReply
                do { reply = try await transport.admissionAction(action, until: end) }
                catch let failure as ClientFailure where failure.code == ClientErrorCode.joinQueueFull.rawValue
                    && failure.httpStatus == 429 && action.operation == "admit_prepare" && round == nil {
                    let retryAt = min(end, .now.advanced(by: .seconds(min(failure.retryAfter ?? 1, 30))))
                    try await progress(.full(retryAt: retryAt, deadline: end))
                    try await Task.sleep(until: retryAt)
                    continue
                } catch {
                    try Task.checkCancellation()
                    guard (commitSent || action.operation == "admit_prepare"),
                          error is URLError || (error as? GroupRequestError)?.temporarilyUnavailable == true else { throw error }
                    // A commit may have succeeded just before maintenance began.
                    // Query only our signed target. A still-pending round can commit again.
                    if commitSent, let round { action = round.request("admit_status", entryID: admission.entryID) }
                    try await Task.sleep(until: min(end, .now.advanced(by: .milliseconds(50)))); continue
                }
                try Task.checkCancellation()
                guard end > .now else { throw ClientFailure(.joinWaitExpired) }
                switch reply.status {
                case "busy" where round == nil && action.operation == "admit_prepare":
                    guard let queue = reply.queue else { throw ClientFailure(.invalidGroupResponse) }
                    let retryAt = ContinuousClock.now.advanced(by: min(queue.retry, .seconds(30)))
                    try await progress(.queued(position: queue.position, deadline: end))
                    try await Task.sleep(until: min(end, retryAt))
                case "fallback" where round == nil && reply.candidate == nil: return .fallback(rejected: false)
                case "pending":
                    guard let c = reply.candidate else { throw ClientFailure(.invalidGroupResponse) }
                    if round == nil {
                        round = try SmoothJoinRound(roomID: admission.roomID, serverID: config.serverID, sessionID: reply.sessionID, base: reply.generation,
                                                    candidate: c, policy: policy, binding: binding, native: native, social: social, device: identity, resident: false)
                    }
                    guard let round, round.target.sessionID == reply.sessionID, round.target.base == reply.generation,
                          round.target.generation == c.generation else { throw V5IdentityError.changed }
                    if c.phase == "fallback", !commitSent { return .fallback(rejected: true) }
                    if !commitSent { try await progress(.candidate(c.phase)) }
                    if let next = try await round.step(c, entryID: admission.entryID, current: nil) { action = next }
                    else { action = round.request("admit_status", entryID: admission.entryID); action.revision = reply.rotationRevision }
                case "committed":
                    guard commitSent, let round, let state = reply.committed else { throw V5IdentityError.changed }
                    try round.validateCommit(state)
                    transferred = true; return .committed(round)
                case "aborted": throw ClientFailure(.admissionExpired)
                default: throw ClientFailure(.invalidGroupResponse)
                }
            }
            throw ClientFailure(.joinWaitExpired)
        } catch {
            // Zero removes only a wait. The outer exact leave also covers promotion,
            // a lost prepare reply, and a commit that raced cancellation.
            let cancel = round?.request("admit_cancel", entryID: admission.entryID)
                ?? GroupRequest(roomID: admission.roomID, entryID: admission.entryID, serverID: config.serverID,
                                operation: "admit_cancel", joinGeneration: 0)
            _ = await Task { try? await transport.admissionAction(cancel) }.value
            throw error
        }
    }
}

@MainActor
struct SmoothJoinCallbacks {
    let social: SocialIdentity
    var committed: SmoothJoinRound?
    let adopt: (GroupSnapshot, SmoothJoinRound) throws -> Void
    let handoff: (MLSClient, GroupSnapshot, ContinuousClock.Instant, @escaping @MainActor () -> Bool) async throws -> Void
    let didHandoff: (GroupSnapshot) -> Void
}
