import ChirpMLS
import CryptoKit
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
#endif

@MainActor func testIdentityStore(_ label: String, fixture: V5TestIdentity? = nil) throws -> DeviceIdentityStore {
    let fixture = try fixture ?? V5TestIdentity(label)
    let persistence = MemoryIdentityPersistence()
    let scope = "https://keys.example.test:443|" + label
    let value: [String: Any] = ["version": 5, "bound": true, "privateKey": fixture.key.base64EncodedString(),
                                "device": try JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture.device))]
    persistence.data = try JSONSerialization.data(withJSONObject: [
        "activeScope": scope, "identities": [scope: value], "enrollmentCandidates": [:]
    ])
    return DeviceIdentityStore(persistence: persistence)
}

@MainActor private final class FailingIdentityPersistence: IdentityPersistence {
    var data: Data?
    func clear() throws { data = nil }
    var rejectSave = false
    func load() throws -> Data? { data }
    func save(_ data: Data) throws {
        if rejectSave { throw CocoaError(.fileWriteUnknown) }
        self.data = data
    }
}

@Test @MainActor func enrollmentCandidatesStayScopedAndCommitAtomically() throws {
    let disk = FailingIdentityPersistence(), identity = DeviceIdentityStore(persistence: disk)
    let origin = "https://candidate.test:443", account = "member_candidate"
    try identity.select(origin: origin, accountID: account)
    let seed = Curve25519.Signing.PrivateKey().rawRepresentation
    let original = try identity.makeCandidate(rootSeed: seed); try identity.markBound()
    let candidate = try identity.enrollmentCandidate()
    let replacement = try candidate.makeCandidate(rootSeed: seed)
    disk.rejectSave = true
    #expect(throws: (any Error).self) { try identity.saveEnrollmentCandidate(candidate) }
    #expect(identity.device == original && identity.isBound)
    disk.rejectSave = false; try identity.saveEnrollmentCandidate(candidate)
    disk.rejectSave = true
    #expect(throws: (any Error).self) { try identity.activateEnrollmentCandidate(candidate) }
    #expect(identity.device == original && identity.isBound)
    let restored = DeviceIdentityStore(persistence: disk)
    try restored.select(origin: origin, accountID: account)
    #expect(restored.device == original && restored.isBound)
    #expect(try restored.enrollmentCandidate().device == replacement)
    disk.rejectSave = false
    try restored.select(origin: origin, accountID: "member_other")
    #expect(try restored.enrollmentCandidate().device == nil)
    #expect(throws: (any Error).self) { try restored.activateEnrollmentCandidate(candidate) }
    try restored.select(origin: origin, accountID: account)
    try restored.activateEnrollmentCandidate(candidate)
    #expect(restored.device == replacement && restored.isBound)
    #expect(try restored.enrollmentCandidate().device == nil)
    #expect(DeviceIdentityStore(persistence: disk).device == replacement)
}

@Test @MainActor func corruptedIdentityStorageDoesNotSilentlyGenerateANewIdentity() throws {
    let disk = MemoryIdentityPersistence(); disk.data = Data("corrupt identity storage".utf8)
    let identity = DeviceIdentityStore(persistence: disk)
    #expect(!identity.isEnrolled && identity.failure != nil)
    #expect(throws: (any Error).self) { try identity.select(origin: "https://fixture.test:443", accountID: "member_fixture") }
    #expect(disk.data == Data("corrupt identity storage".utf8))
}

@Test @MainActor func identityRequiresAccountScopeAndBindingState() throws {
    let disk = MemoryIdentityPersistence()
    let identity = DeviceIdentityStore(persistence: disk)
    let seed = V5Crypto.random()
    #expect(throws: V5IdentityError.self) { try identity.makeCandidate(rootSeed: seed) }
    try identity.select(origin: "https://fixture.test:443", accountID: "member_test")
    _ = try identity.makeCandidate(rootSeed: seed)
    #expect(!identity.canEnroll)
    try identity.markBound()
    #expect(identity.canEnroll)
    let data = try #require(disk.data)
    #expect(!String(decoding: data, as: UTF8.self).contains(seed.base64EncodedString()))
    for missing in ["enrollmentCandidates", "bound", "version"] {
        var record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if missing == "enrollmentCandidates" {
            record.removeValue(forKey: missing)
        } else {
            var identities = try #require(record["identities"] as? [String: [String: Any]])
            identities[identity.currentScope]?.removeValue(forKey: missing)
            record["identities"] = identities
        }
        let invalid = try JSONSerialization.data(withJSONObject: record)
        disk.data = invalid
        let reloaded = DeviceIdentityStore(persistence: disk)
        #expect(reloaded.failure != nil && !reloaded.isBound)
        #expect(throws: V5IdentityError.self) { try reloaded.makeCandidate(rootSeed: seed) }
        #expect(disk.data == invalid)
    }
}
