import ChirpMLS
import CryptoKit
import Foundation
import Observation
import Security

@MainActor
protocol IdentityPersistence {
    func load() throws -> Data?
    func save(_ data: Data) throws
    func clear() throws
}


@MainActor
final class MemoryIdentityPersistence: IdentityPersistence {
    var data: Data?
    func load() throws -> Data? { data }
    func save(_ data: Data) throws { self.data = data }
    func clear() throws { data = nil }
}

@MainActor
final class KeychainIdentityPersistence: IdentityPersistence {
    private let service: String
    init(service: String = "cn.youzifeile.chirp.identity.v5") { self.service = service }
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "device-and-trust", kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }
    func load() throws -> Data? {
        var request = query; request[kSecReturnData as String] = true; request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw V5IdentityError.invalid }
        return data
    }
    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw V5IdentityError.invalid }
    }
    func save(_ data: Data) throws {
        let updates: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if status == errSecItemNotFound {
            var request = query; updates.forEach { request[$0.key] = $0.value }
            guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw V5IdentityError.invalid }
        } else if status != errSecSuccess { throw V5IdentityError.invalid }
    }
}

private struct StoredIdentity: Codable {
    var version = 5
    var privateKey: Data
    var bound = false
    var device: V5Device?
}

private struct IdentityVault: Codable {
    var activeScope = ""
    var identities: [String: StoredIdentity] = [:]
    var enrollmentCandidates: [String: StoredIdentity] = [:]
}

// This application-lifetime owner intentionally survives logout and SSO kicks.
// Only temporary MLS material belongs to LoginSession/GroupSession teardown.
@MainActor @Observable
final class DeviceIdentityStore {
    private let persistence: any IdentityPersistence
    private var state: StoredIdentity?
    private var vault = IdentityVault()
    private(set) var currentScope = ""
    private(set) var failure: ClientFailure?
    private(set) var revision: UInt64 = 0

    init(persistence: any IdentityPersistence) {
        self.persistence = persistence
        do {
            if let data = try persistence.load() {
                let loaded = try JSONDecoder().decode(IdentityVault.self, from: data)
                guard loaded.activeScope.isEmpty ? loaded.identities.isEmpty : loaded.identities[loaded.activeScope] != nil,
                      loaded.enrollmentCandidates.values.allSatisfy({ !$0.bound }) else { throw V5IdentityError.invalid }
                for (scope, value) in Array(loaded.identities) + Array(loaded.enrollmentCandidates) {
                    let parts = scope.split(separator: "|", omittingEmptySubsequences: false)
                    guard parts.count == 2, !parts[1].isEmpty,
                          try ServerAddress.identityOrigin(ServerAddress.origin(String(parts[0]))) == String(parts[0]),
                          value.version == 5, value.privateKey.count == 32, !value.bound || value.device != nil else {
                        throw V5IdentityError.invalid
                    }
                    if let device = value.device {
                        guard try Curve25519.Signing.PrivateKey(rawRepresentation: value.privateKey).publicKey.rawRepresentation.base64EncodedString() == device.leafKey else { throw V5IdentityError.wrongDevice }
                    }
                }
                vault = loaded; currentScope = loaded.activeScope; state = loaded.identities[currentScope]
            }
        } catch { failure = ClientFailure(.v5IdentityInvalid) }
    }

    var isEnrolled: Bool { state?.device != nil && failure == nil }
    var device: V5Device? { state?.device }
    var fingerprint: String { guard let key = state?.device?.accountKey else { return "" }; return (try? V5Crypto.fingerprint(key)) ?? "" }
    var canEnroll: Bool { isBound && state?.device?.certificates.last?.canEnroll == true }

    private func persist(_ next: StoredIdentity) throws {
        guard failure == nil, !currentScope.isEmpty else { throw V5IdentityError.invalid }
        var updated = vault; updated.activeScope = currentScope; updated.identities[currentScope] = next
        try persistence.save(JSONEncoder().encode(updated))
        vault = updated; state = next; revision &+= 1
    }
    private func requireState() throws -> StoredIdentity {
        guard failure == nil else { throw V5IdentityError.invalid }
        return state ?? StoredIdentity(privateKey: Curve25519.Signing.PrivateKey().rawRepresentation)
    }
    func requireDevice() throws -> V5Device {
        guard failure == nil, let value = state?.device else { throw V5IdentityError.notEnrolled }
        try value.validate()
        return value
    }

    var savedScopes: [String] { vault.identities.keys.sorted() }
    var isBound: Bool { state?.bound == true && isEnrolled }
    func select(origin: String, accountID: String) throws {
        guard failure == nil else { throw IdentitySetupError.invalid("本机身份存储损坏，请恢复或清空本机数据，不能自动重建账号根。") }
        guard !accountID.isEmpty, !accountID.contains("|"),
              try ServerAddress.identityOrigin(ServerAddress.origin(origin)) == origin else { throw V5IdentityError.invalid }
        currentScope = origin + "|" + accountID; state = vault.identities[currentScope]; revision &+= 1
    }
    func selectSavedScope(_ scope: String) throws {
        guard vault.identities[scope] != nil, failure == nil else { throw V5IdentityError.invalid }
        currentScope = scope; state = vault.identities[scope]; revision &+= 1
    }
    func clearAll() throws {
        try persistence.clear(); state = nil; vault = IdentityVault(); currentScope = ""; failure = nil; revision &+= 1
    }
    func makeCandidate(rootSeed: Data) throws -> V5Device {
        let root = try Curve25519.Signing.PrivateKey(rawRepresentation: rootSeed)
        let key = Curve25519.Signing.PrivateKey()
        let accountKey = root.publicKey.rawRepresentation.base64EncodedString()
        let now = Int64(Date().timeIntervalSince1970)
        var certificate = V5Certificate(accountKey: accountKey, deviceKey: key.publicKey.rawRepresentation.base64EncodedString(), issuerKey: accountKey, parentHash: "", serial: V5Crypto.random(16).base64EncodedString(), canEnroll: true, notBefore: now, notAfter: now + V5Crypto.deviceLifetime)
        certificate.signature = try V5Crypto.sign(rootSeed, certificate.message)
        let device = V5Device(accountKey: accountKey, certificates: [certificate])
        try persist(StoredIdentity(privateKey: key.rawRepresentation, bound: false, device: device))
        return device
    }
    func markBound() throws { guard var value = state, value.device != nil else { throw V5IdentityError.notEnrolled }; value.bound = true; try persist(value) }
    // Recovery/enrollment cannot overwrite the active key until the server has
    // accepted its replacement. Persist candidates separately for lost replies.
    func enrollmentCandidate() throws -> DeviceIdentityStore {
        guard failure == nil else { throw V5IdentityError.invalid }
        let candidate = DeviceIdentityStore(persistence: MemoryIdentityPersistence())
        candidate.currentScope = currentScope
        candidate.state = vault.enrollmentCandidates[currentScope]
        candidate.vault.identities[currentScope] = candidate.state
        return candidate
    }
    func saveEnrollmentCandidate(_ candidate: DeviceIdentityStore) throws {
        guard failure == nil, candidate.failure == nil, candidate.currentScope == currentScope,
              var value = candidate.state else { throw V5IdentityError.invalid }
        value.bound = false
        var updated = vault
        updated.enrollmentCandidates[currentScope] = value
        try persistence.save(JSONEncoder().encode(updated)); vault = updated
    }
    func activateEnrollmentCandidate(_ candidate: DeviceIdentityStore) throws {
        guard failure == nil, candidate.currentScope == currentScope,
              var value = candidate.state, try candidate.requireDevice() == vault.enrollmentCandidates[currentScope]?.device else { throw V5IdentityError.invalid }
        value.bound = true
        var updated = vault; updated.activeScope = currentScope; updated.identities[currentScope] = value
        updated.enrollmentCandidates.removeValue(forKey: currentScope)
        try persistence.save(JSONEncoder().encode(updated))
        vault = updated; state = value; revision &+= 1
    }
    func signIdentityMessage(_ message: Data) throws -> String {
        guard let value = state, failure == nil else { throw V5IdentityError.notEnrolled }
        return try V5Crypto.sign(value.privateKey, message)
    }

    func preparePairingKey(replacing: Bool = false) throws -> String {
        let value = try replacing ? StoredIdentity(privateKey: Curve25519.Signing.PrivateKey().rawRepresentation, bound: false) : requireState()
        guard value.device == nil else { throw V5IdentityError.changed }
        try persist(value)
        return try Curve25519.Signing.PrivateKey(rawRepresentation: value.privateKey).publicKey.rawRepresentation.base64EncodedString()
    }

    // Called only after the pairing session has verified both SAS MACs and the
    // user has confirmed the exact candidate. Never import private root keys.
    func issuePairedDevice(_ request: DevicePairingRequest, issuer: V5Device, canEnroll: Bool) throws -> V5Device {
        try request.validate()
        guard currentScope == request.origin + "|" + request.accountID, try requireDevice() == issuer,
              issuer.accountKey == request.accountKey, self.canEnroll,
              issuer.certificates.count < V5Crypto.maxChain, issuer.leafKey != request.deviceKey else { throw V5IdentityError.untrusted }
        let now = Int64(Date().timeIntervalSince1970)
        var certificate = V5Certificate(accountKey: issuer.accountKey, deviceKey: request.deviceKey, issuerKey: issuer.leafKey,
            parentHash: issuer.certificates.last!.digest, serial: V5Crypto.random(16).base64EncodedString(), canEnroll: canEnroll,
            notBefore: now, notAfter: min(now + V5Crypto.deviceLifetime, issuer.notAfter))
        certificate.signature = try signIdentityMessage(certificate.message)
        let device = V5Device(accountKey: issuer.accountKey, certificates: issuer.certificates + [certificate])
        try device.validate()
        return device
    }

    func acceptPairedDevice(_ approval: DevicePairingApproval, request: DevicePairingRequest, issuer: V5Device) throws {
        try request.validate(); try approval.validate(request: request, issuer: issuer)
        var value = try requireState()
        guard currentScope == request.origin + "|" + request.accountID, value.device == nil,
              try Curve25519.Signing.PrivateKey(rawRepresentation: value.privateKey).publicKey.rawRepresentation.base64EncodedString() == request.deviceKey else { throw V5IdentityError.wrongDevice }
        value.device = approval.device
        try persist(value)
    }

    func entryBinding(login: ClientSession, admission: RoomAdmission, mlsKey: String, policy: V5RoomPolicy) throws -> V5EntryBinding {
        let device = try requireDevice()
        guard let value = state, login.deviceIdentity == device else { throw V5IdentityError.wrongDevice }
        guard policy == .mutual(origin: ServerAddress.identityOrigin(login.connection.passkeyOrigin), roomID: admission.roomID) else {
            throw V5IdentityError.untrusted
        }
        let now = Int64(Date().timeIntervalSince1970)
        var binding = V5EntryBinding(device: device, origin: policy.origin, roomID: admission.roomID, trustID: policy.trustID, policyHash: policy.digest,
            identity: admission.identity, mlsKey: mlsKey, nonce: V5Crypto.random().base64EncodedString(), notBefore: now,
            notAfter: min(now + V5Crypto.entryLifetime, Int64(login.expiresAt.timeIntervalSince1970), device.notAfter))
        binding.signature = try V5Crypto.sign(value.privateKey, binding.message)
        try binding.validate(policy: policy)
        return binding
    }
}
