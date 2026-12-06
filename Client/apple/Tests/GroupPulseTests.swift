import Foundation
import ChirpMLS
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
#endif

private let pulsePolicy = V5RoomPolicy.mutual(origin: "https://keys.example.test:443", roomID: "friends")
private let pulseInformation = GroupRoomInformation(serverTimeMS: 1_800_000_000_000, rotationIntervalMS: 60_000,
                                                     keyEpoch: 0, memberCount: 1, updateReason: "initial_connection")

@Test func queueRepliesRequireAValidPositionAndTimeToRefreshBeforeEviction() throws {
    func reply(_ position: Int, retry: Int = 500, idle: Int? = 4_000, status: String = "busy") throws -> JoinReply {
        var body: [String: Any] = ["room_id": "friends", "protocol": VoiceRooms.keyProtocol, "server_id": "server",
            "session_id": "session", "generation": 1, "join_status": status, "queue_position": position, "retry_after_ms": retry]
        body["queue_idle_ms"] = idle
        return try JSONDecoder().decode(JoinReply.self, from: JSONSerialization.data(withJSONObject: body))
    }
    #expect(try reply(64).queue == JoinQueueWait(position: 64, retry: .milliseconds(500)))
    #expect(throws: ClientFailure.self) { try reply(0) }
    #expect(throws: ClientFailure.self) { try reply(65) }
    #expect(throws: ClientFailure.self) { try reply(1, retry: -1) }
    #expect(throws: ClientFailure.self) { try reply(1, retry: 4_000) }
    #expect(throws: DecodingError.self) { try reply(1, idle: nil) }
    #expect(throws: ClientFailure.self) { try reply(1, status: "fallback") }
}

@Test func onlyAnExactCurrentRoundCanGrantMediaPermission() throws {
    let expected = GroupSnapshot(roomID: "friends", protocolName: VoiceRooms.keyProtocol, serverID: "server", sessionID: "session",
                                 generation: 3, phase: "ready", leader: "member", members: [], welcome: "", confirmation: "confirmed", revision: 9, suspended: false, identityPolicy: pulsePolicy, roomInformation: pulseInformation)
    func pulse(room: String = "friends", server: String = "server", generation: UInt64 = 3, revision: UInt64 = 9,
               phase: String = "ready", suspended: Bool = false, lease: Int = 3000) -> GroupPulse {
        GroupPulse(roomID: room, protocolName: VoiceRooms.keyProtocol, serverID: server, sessionID: "session", generation: generation,
                   revision: revision, phase: phase, suspended: suspended, leaseMS: lease, roomInformation: pulseInformation)
    }
    try pulse().validate(expected: expected, grantingLease: true)
    // A notification/heartbeat can announce a later generation, but cannot
    // authorize it before its complete snapshot and key installation.
    try pulse(generation: 4, revision: 10, phase: "collecting", lease: 0).validate(expected: expected, grantingLease: false)
    for reply in [pulse(room: "other"), pulse(server: "restarted"), pulse(generation: 4), pulse(generation: 4, revision: 10),
                  pulse(revision: 10), pulse(revision: 8), pulse(phase: "confirming"), pulse(suspended: true), pulse(lease: 0), pulse(lease: 3001)] {
        #expect(throws: (any Error).self) { try reply.validate(expected: expected, grantingLease: true) }
    }
    #expect(throws: (any Error).self) { try pulse().validate(expected: expected, grantingLease: false) }
}

@Test func snapshotsCannotSubstituteDevicesWithinAGeneration() throws {
    let policy = V5RoomPolicy.mutual(origin: "https://keys.example.test:443", roomID: "friends")
    func member(_ label: String) throws -> MLSPeer {
        let device = try V5TestIdentity(label)
        let binding = try device.binding(policy: policy, identity: "peer", mlsKey: device.device.leafKey)
        return MLSPeer(identity: "peer", name: "Peer", publicKey: binding.mlsKey, keyPackage: "", binding: binding)
    }
    let first = try member("original"), other = try member("replacement")
    func snapshot(_ generation: UInt64, _ revision: UInt64, _ peer: MLSPeer) -> GroupSnapshot {
        GroupSnapshot(roomID: "friends", protocolName: VoiceRooms.keyProtocol, serverID: "server", sessionID: "session",
                      generation: generation, phase: "ready", leader: "peer", members: [peer], welcome: "",
                      confirmation: "confirmed", revision: revision, suspended: false, identityPolicy: pulsePolicy, roomInformation: pulseInformation)
    }
    let current = snapshot(3, 9, first)
    #expect(try snapshot(2, 8, other).isStale(comparedTo: current))
    #expect(try !snapshot(4, 10, other).isStale(comparedTo: current))
    for conflict in [snapshot(3, 8, other), snapshot(3, 9, other), snapshot(3, 10, other), snapshot(4, 9, first)] {
        #expect(throws: ClientFailure(.groupMembershipLost)) { try conflict.isStale(comparedTo: current) }
    }
}

@Test func smoothJoinConsentMatchesCrossPlatformVectorAndRejectsSubstitutions() throws {
    let target = JoinTarget(roomID: "lobby", serverID: "server", sessionID: "session", base: 41, generation: 42, entrant: "c.login.entry",
                            roster: "xoNvetHE2oqZfACaS0sSDCN7GZNpMjnhlNYwfZ0LjDo=", slot: 1)
    let signer = "a.login.entry", leaf = "A6EHv/POEL4dcN0Y50vAmWfk1jCbpQ1fHdyGZBJVMbg="
    var vote = JoinConsent(base: 41, groupID: target.groupID, roster: target.roster, entrant: target.entrant, firstSlot: 1,
                           identity: signer, version: 9, expires: 2_000_000_000, approved: true)
    vote.signature = try V5Crypto.sign(Data(0..<32), vote.message)
    #expect(V5Crypto.hash(vote.message) == "3M/GLSIQE0K2rxR4G7PMfJexKiCDSVZGntZmmwq43+U=")
    let now = vote.expires - 90
    try vote.validate(target: target, signer: signer, leafKey: leaf, now: now)
    // CryptoKit can use randomized Ed25519 nonces. Verify the Go/Kotlin signature over the exact same bytes as well.
    vote.signature = "8DMEYwG5a18ogOHF5AtVcQR43ph4byxmt2eUPby7HWF3GCe49Mg64i2F7F68ISdyTDm3W6CYQwuqAYwVKmlGCQ=="
    try vote.validate(target: target, signer: signer, leafKey: leaf, now: now)
    #expect(throws: (any Error).self) { try vote.validate(target: target, signer: signer, leafKey: leaf, now: vote.expires) }
    #expect(throws: (any Error).self) { try vote.validate(target: target, signer: signer, leafKey: leaf, now: vote.expires - 121) }
    let original = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(vote)) as? [String: Any])
    for (field, replacement): (String, Any) in ["base_generation": 40, "first_slot": 0, "entrant": signer, "group_id": "other",
                                                 "roster_hash": "", "identity": target.entrant, "version": 10,
                                                 "expires_at": now + 89, "approved": false, "signature": leaf] {
        var wire = original; wire[field] = replacement
        let altered = try JSONDecoder().decode(JoinConsent.self, from: JSONSerialization.data(withJSONObject: wire))
        #expect(throws: (any Error).self) { try altered.validate(target: target, signer: signer, leafKey: leaf, now: now) }
    }
}

@Test func membershipHandoffRequiresOverlappingKeysAndLeases() {
    let now = ContinuousClock.now
    for (oldKey, oldLease, newKey, newLease) in [(0, 3, 120, 3), (120, 0, 120, 3), (120, 3, 0, 3), (120, 3, 120, 0)] {
        let gate = MediaContentGate()
        gate.install(keyDeadline: now.advanced(by: .seconds(oldKey)))
        _ = gate.authorize(until: now.advanced(by: .seconds(oldLease)), now: now.advanced(by: .seconds(-1)))
        #expect(!gate.handoff(keyDeadline: now.advanced(by: .seconds(newKey)), lease: now.advanced(by: .seconds(newLease)), now: now))
    }
}

@Test func mediaLeaseCannotBeExtendedByDelayedReplies() throws {
    var lease = MediaLease()
    let started = ContinuousClock.now
    try lease.renew(requestStartedAt: started, milliseconds: 3000)
    #expect(lease.isValid(at: started.advanced(by: .milliseconds(2900))))
    #expect(!lease.isValid(at: started.advanced(by: .seconds(3))))
    #expect(!lease.isValid(at: started.advanced(by: .seconds(5))))
    #expect(throws: (any Error).self) { try lease.renew(requestStartedAt: started, milliseconds: 3001) }
    lease.revoke()
    #expect(!lease.isValid(at: started))
}

@Test func groupConfigurationRequiresBothTransitionsAndTheExactMutualPolicy() throws {
    let config: [String: Any] = [
        "room_id": "friends", "protocol": VoiceRooms.keyProtocol, "server_id": "server",
        "heartbeat_ms": 2000, "lease_refresh_ms": 1000, "max_lease_ms": 3000,
        "smooth_rotation": true, "smooth_join": true,
        "identity_policy": try JSONSerialization.jsonObject(with: JSONEncoder().encode(pulsePolicy))
    ]
    func validate(_ values: [String: Any], origin: String = "https://keys.example.test") throws {
        let value = try JSONDecoder().decode(GroupConfiguration.self, from: JSONSerialization.data(withJSONObject: values))
        try value.validate(roomID: "friends", passkeyOrigin: #require(URL(string: origin)))
    }
    try validate(config)
    for field in ["smooth_join", "smooth_rotation", "identity_policy"] {
        var changed = config
        changed[field] = nil
        #expect(throws: (any Error).self) { try validate(changed) }
        changed[field] = false
        #expect(throws: (any Error).self) { try validate(changed) }
    }
    #expect(throws: (any Error).self) { try validate(config, origin: "https://other.example.test") }
}
