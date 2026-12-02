import Foundation
import ChirpMLS
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
#endif

@Test func onlyAnExactCurrentRoundCanGrantMediaPermission() throws {
    let expected = GroupSnapshot(roomID: "friends", protocolName: VoiceRooms.keyProtocol, serverID: "server", sessionID: "session",
                                 generation: 3, phase: "ready", leader: "member", members: [], welcome: "", confirmation: "confirmed", revision: 9, suspended: false)
    func pulse(room: String = "friends", server: String = "server", generation: UInt64 = 3, revision: UInt64 = 9,
               phase: String = "ready", suspended: Bool = false, lease: Int = 3000) -> GroupPulse {
        GroupPulse(roomID: room, protocolName: VoiceRooms.keyProtocol, serverID: server, sessionID: "session", generation: generation,
                   revision: revision, phase: phase, suspended: suspended, leaseMS: lease)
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
                      confirmation: "confirmed", revision: revision, suspended: false)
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
