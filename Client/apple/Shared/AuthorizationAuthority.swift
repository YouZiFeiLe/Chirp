import ChirpMLS
import Foundation

struct AuthorizationTrust: Codable, Sendable {
    let publicKey: String
    enum CodingKeys: String, CodingKey { case publicKey = "public_key" }

    func configuration(origin: String) throws -> AuthorizationConfiguration {
        let server = try ServerAddress.origin(origin)
        let configuration = AuthorizationConfiguration(origin: ServerAddress.identityOrigin(server),
            url: server.appendingPathComponent("authorization"), publicKey: publicKey)
        try configuration.validateApplicationEndpoint()
        return configuration
    }
}

// Addresses are session state derived from a validated connection, never bundled trust data.
struct AuthorizationConfiguration: Sendable {
    let origin: String
    let url: URL
    let publicKey: String

    func validate(origin expected: String) throws {
        guard origin == expected else { throw V5IdentityError.untrusted }
        _ = try V5Crypto.bytes(publicKey, count: 32)
        _ = try ServerAddress.validate(url.absoluteString)
        guard url.query == nil, url.fragment == nil else { throw V5IdentityError.invalid }
    }

    // Production authorization is served by the application. The pinned key
    // authenticates snapshots; it cannot prove freshness against a compromised server.
    func validateApplicationEndpoint() throws {
        let application = try ServerAddress.origin(origin)
        guard ServerAddress.sameOrigin(application, url), url.path == "/authorization" else { throw V5IdentityError.untrusted }
        try validate(origin: origin)
    }

    static func bundled(origin: String) throws -> Self {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let file = bundle.url(forResource: "AuthorizationTrust", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let trust = try? JSONDecoder().decode(AuthorizationTrust.self, from: data) else {
            throw IdentitySetupError.invalid("未配置服务端 V5 授权签名公钥，无法开放聊天。请安装包含正确授权公钥的客户端。")
        }
        return try trust.configuration(origin: origin)
    }
}

struct AuthorizationEvent: Codable, Sendable {
    let origin: String
    let version: Int64
    let previousHash: String
    let operation: String
    let signer: V5Device
    var targetKey = ""
    var social: SocialIdentityEvent?
    var socialHash: String?
    var signature = ""
    var message: Data {
        V5Crypto.message("Chirp authorization event v5", [origin, String(version), previousHash, operation, signer.digest, targetKey, social?.digest ?? socialHash ?? ""])
    }
    var digest: String { V5Crypto.hash(V5Crypto.record("Chirp authorization event digest v5", [message, Data(signature.utf8)])) }
    enum CodingKeys: String, CodingKey { case origin, version, previousHash = "previous_hash", operation, signer, targetKey = "target_key", social, socialHash = "social_hash", signature }
}

struct AuthorizationRecord: Codable, Sendable {
    let event: AuthorizationEvent
    let acceptedAt: Int64
    enum CodingKeys: String, CodingKey { case event, acceptedAt = "accepted_at" }
}

struct AuthorizationAccount: Codable, Sendable {
    let root: String
    let records: [AuthorizationRecord]
}

struct AuthorizationCheckpoint: Codable, Sendable, Equatable {
    let version: Int64
    let hash: String
    let receipt: String

    func validate() throws {
        guard (0...8192).contains(version) else { throw V5IdentityError.changed }
        if version == 0 {
            guard hash.isEmpty, receipt.isEmpty else { throw V5IdentityError.changed }
        } else {
            _ = try V5Crypto.bytes(hash, count: 32)
            _ = try V5Crypto.bytes(receipt, count: 32)
        }
    }
}

struct AuthorizedAccount: Sendable {
    let root: String
    private(set) var checkpoint = AuthorizationCheckpoint(version: 0, hash: "", receipt: "")
    private(set) var devices: [String: V5Device] = [:]
    private(set) var revoked: Set<String> = []
    private(set) var social: [SocialIdentityEvent] = []
    fileprivate var verifiedAt: Int64 = 0
    fileprivate var verifiedOrigin = ""
    fileprivate var verificationKey = ""
    fileprivate var privateView = false
    private var lastAcceptedAt: Int64 = 0
    fileprivate var canResumeView: Bool { privateView ? hasCompleteSocial : social.isEmpty }
    var cursor: AuthorizationCursor {
        AuthorizationCursor(version: checkpoint.version, receipt: checkpoint.receipt, privateView: privateView)
    }
    private var socialVersion: Int64 = 0
    private var socialHead = ""
    private(set) var hasCompleteSocial = true

    func active(_ device: V5Device, now: Int64 = Int64(Date().timeIntervalSince1970)) -> Bool {
        activeAt(device, now: max(now, verifiedAt))
    }

    private func activeAt(_ device: V5Device, now: Int64) -> Bool {
        devices[device.leafKey] == device && !revoked.contains(device.leafKey) && (try? device.validate(now: now)) != nil
    }

    static func verify(_ account: AuthorizationAccount, origin: String, issuedAt: Int64,
                       previous: AuthorizationCheckpoint?, prior: Self? = nil) throws -> Self {
        _ = try V5Crypto.bytes(account.root, count: 32)
        guard account.records.count <= 8192 else { throw V5IdentityError.invalid }
        if let previous {
            try previous.validate()
            guard previous.version <= account.records.count else { throw V5IdentityError.changed }
        }
        if let prior, issuedAt < prior.verifiedAt { throw V5IdentityError.changed }
        return try Self(root: account.root).applying(account.records, origin: origin, issuedAt: issuedAt, checking: previous)
    }

    fileprivate func applying(_ records: [AuthorizationRecord], origin: String, issuedAt: Int64,
                              checking previous: AuthorizationCheckpoint? = nil) throws -> Self {
        guard records.count <= 8192 - checkpoint.version, issuedAt >= verifiedAt else { throw V5IdentityError.changed }
        var state = self
        for record in records {
            let e = record.event
            guard record.acceptedAt > 0, record.acceptedAt >= state.lastAcceptedAt, record.acceptedAt <= issuedAt,
                  e.origin == origin, e.signer.accountKey == state.root,
                  e.version == state.checkpoint.version + 1, e.previousHash == state.checkpoint.hash else { throw V5IdentityError.changed }
            try e.signer.validate(now: record.acceptedAt)
            try V5Crypto.verify(key: e.signer.leafKey, signature: e.signature, message: e.message)
            guard e.operation == "revoke" || e.version <= 4096 else { throw V5IdentityError.invalid }
            switch e.operation {
            case "enroll":
                guard e.social == nil, e.socialHash == nil, e.targetKey.isEmpty, state.devices.count < 128, state.devices[e.signer.leafKey] == nil,
                      !state.revoked.contains(e.signer.leafKey) else { throw V5IdentityError.untrusted }
                if e.signer.certificates.count > 1 {
                    let issuer = V5Device(accountKey: state.root, certificates: Array(e.signer.certificates.dropLast()))
                    guard state.activeAt(issuer, now: record.acceptedAt), issuer.certificates.last?.canEnroll == true else { throw V5IdentityError.untrusted }
                } else {
                    guard e.signer.certificates.first?.issuerKey == state.root else { throw V5IdentityError.untrusted }
                }
                state.devices[e.signer.leafKey] = e.signer
            case "revoke":
                guard e.social == nil, e.socialHash == nil, state.activeAt(e.signer, now: record.acceptedAt), e.signer.certificates.last?.canEnroll == true,
                      state.devices[e.targetKey] != nil, !state.revoked.contains(e.targetKey) else { throw V5IdentityError.untrusted }
                state.revoked.insert(e.targetKey)
            case "social":
                guard e.targetKey.isEmpty, state.activeAt(e.signer, now: record.acceptedAt) else { throw V5IdentityError.untrusted }
                if let social = e.social {
                    guard e.socialHash == nil,
                          social.signer == e.signer, social.origin == origin,
                          social.version == state.socialVersion + 1, social.previousHash == state.socialHead,
                          !social.accountID.isEmpty, !social.friendID.isEmpty, social.accountID.utf8.count <= 128,
                          social.friendID.utf8.count <= 128, social.name.utf8.count <= 320 else { throw V5IdentityError.untrusted }
                    _ = try V5Crypto.bytes(social.friendKey, count: 32)
                    switch social.operation {
                    case "friend", "remove_friend": guard social.deviceKey.isEmpty else { throw V5IdentityError.invalid }
                    case "trust", "untrust": _ = try V5Crypto.bytes(social.deviceKey, count: 32)
                    default: throw V5IdentityError.invalid
                    }
                    try V5Crypto.verify(key: social.signer.leafKey, signature: social.signature, message: social.message)
                    state.social.append(social)
                    state.socialHead = social.digest
                } else {
                    guard let hash = e.socialHash else { throw V5IdentityError.invalid }
                    _ = try V5Crypto.bytes(hash, count: 32)
                    state.socialHead = hash; state.hasCompleteSocial = false
                }
                state.socialVersion += 1
            default: throw V5IdentityError.invalid
            }
            let hash = e.digest
            let receipt = V5Crypto.hash(V5Crypto.message("Chirp authorization receipt v5",
                [state.checkpoint.receipt, hash, String(record.acceptedAt)]))
            state.checkpoint = AuthorizationCheckpoint(version: e.version, hash: hash, receipt: receipt)
            if let previous, previous.version == e.version, state.checkpoint != previous { throw V5IdentityError.changed }
            state.lastAcceptedAt = record.acceptedAt
        }
        // A rolled-back local wall clock cannot make a certificate older than
        // the authority's fresh, signed snapshot valid again.
        state.verifiedAt = issuedAt
        return state
    }
}

struct AuthorizationCursor: Codable, Sendable, Equatable {
    let version: Int64
    let receipt: String
    let privateView: Bool
    enum CodingKeys: String, CodingKey { case version, receipt, privateView = "private" }
}

struct AuthorizationChanges: Codable, Sendable {
    let root: String
    let base: AuthorizationCursor
    let head: AuthorizationCursor
    let records: [AuthorizationRecord]
}

typealias AuthorizationSnapshot = AuthorizationSnapshotBody<AuthorizationAccount>

struct AuthorizationSnapshotBody<Account: Codable & Sendable>: Codable, Sendable {
    let `protocol`: Int
    let origin: String
    let nonce: String
    let issuedAt: Int64
    let accounts: [Account]
    enum CodingKeys: String, CodingKey { case `protocol`, origin, nonce, issuedAt = "issued_at", accounts }

    func validate(configuration: AuthorizationConfiguration, challenge: String, roots: [String], accountRoots: [String]) throws {
        guard self.protocol == 5, origin == configuration.origin, nonce == challenge, issuedAt > 0,
              accountRoots.count == roots.count, Set(accountRoots) == Set(roots) else { throw V5IdentityError.changed }
    }
}

struct AuthorizationEnvelope: Codable, Sendable {
    let payload: String
    let signature: String
    var kind: String? = nil

    func verify(configuration: AuthorizationConfiguration, nonce: String, roots: [String],
                checkpoints: [String: AuthorizationCheckpoint], prior: [String: AuthorizedAccount] = [:],
                reader: V5Device? = nil) throws -> [String: AuthorizedAccount] {
        guard let data = Data(base64Encoded: payload), data.count <= 6 * 1024 * 1024,
              data.base64EncodedString() == payload, kind == nil || kind == "changes" else { throw V5IdentityError.invalid }
        let domain = kind == nil ? "Chirp authorization snapshot v5" : "Chirp authorization changes v5"
        try V5Crypto.verify(key: configuration.publicKey, signature: signature,
            message: V5Crypto.message(domain, [configuration.origin, nonce, V5Crypto.hash(data)]))

        func isPrivate(_ state: AuthorizedAccount) -> Bool {
            guard let reader, reader.accountKey == state.root else { return false }
            return state.active(reader, now: state.verifiedAt)
        }
        var verified: [String: AuthorizedAccount] = [:]
        if kind == "changes" {
            let snapshot = try JSONDecoder().decode(AuthorizationSnapshotBody<AuthorizationChanges>.self, from: data)
            try snapshot.validate(configuration: configuration, challenge: nonce, roots: roots, accountRoots: snapshot.accounts.map(\.root))
            for change in snapshot.accounts {
                guard let base = prior[change.root], base.canResumeView, base.root == change.root, base.verifiedOrigin == configuration.origin,
                      base.verificationKey == configuration.publicKey, checkpoints[change.root] == base.checkpoint,
                      change.base == base.cursor, change.head.privateView == base.privateView,
                      change.head.version >= base.checkpoint.version, change.head.version <= 8192,
                      change.records.count == change.head.version - base.checkpoint.version,
                      change.records.allSatisfy({ $0.event.operation != "social" || ($0.event.social != nil) == base.privateView })
                else { throw V5IdentityError.changed }
                let state = try base.applying(change.records, origin: configuration.origin, issuedAt: snapshot.issuedAt)
                guard state.cursor == change.head, isPrivate(state) == base.privateView else { throw V5IdentityError.changed }
                verified[change.root] = state
            }
        } else {
            let snapshot = try JSONDecoder().decode(AuthorizationSnapshot.self, from: data)
            try snapshot.validate(configuration: configuration, challenge: nonce, roots: roots, accountRoots: snapshot.accounts.map(\.root))
            for account in snapshot.accounts {
                var state = try AuthorizedAccount.verify(account, origin: configuration.origin, issuedAt: snapshot.issuedAt,
                    previous: checkpoints[account.root], prior: prior[account.root])
                state.verifiedOrigin = configuration.origin
                state.verificationKey = configuration.publicKey
                state.privateView = isPrivate(state)
                guard state.canResumeView else { throw V5IdentityError.changed }
                verified[account.root] = state
            }
        }
        return verified
    }
}

final class AuthorizationAPI: Sendable {
    let configuration: AuthorizationConfiguration
    private let session: HTTPDataSession
    private let now: @Sendable () -> ContinuousClock.Instant
    private let device: V5Device?
    private let signer: (@MainActor @Sendable (Data) throws -> String)?
    init(configuration: AuthorizationConfiguration, network: URLSessionConfiguration? = nil,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, device: V5Device? = nil,
         signer: (@MainActor @Sendable (Data) throws -> String)? = nil) throws {
        try configuration.validate(origin: configuration.origin)
        self.configuration = configuration
        self.now = now
        self.device = device; self.signer = signer
        let network = network ?? .ephemeral
        network.httpCookieStorage = nil; network.urlCache = nil
        network.timeoutIntervalForRequest = 10; network.timeoutIntervalForResource = 15
        session = HTTPDataSession(configuration: network)
    }
    deinit { session.close() }

    func snapshot(roots: [String], checkpoints: [String: AuthorizationCheckpoint], prior: [String: AuthorizedAccount] = [:]) async throws -> (accounts: [String: AuthorizedAccount], deadline: ContinuousClock.Instant) {
        guard !roots.isEmpty, Set(roots).count == roots.count else { throw V5IdentityError.invalid }
        var accounts: [String: AuthorizedAccount] = [:]
        var deadline = now().advanced(by: .seconds(60))
        // Each account is at most 2 MiB. Batching keeps complete history within
        // the signed response limit without accepting a truncated prefix.
        for start in stride(from: 0, to: roots.count, by: 2) {
            let result = try await snapshotBatch(roots: Array(roots[start..<min(start + 2, roots.count)]), checkpoints: checkpoints, prior: prior)
            accounts.merge(result.accounts) { _, new in new }; deadline = min(deadline, result.deadline)
        }
        guard deadline > now() else { throw V5IdentityError.expired }
        return (accounts, deadline)
    }

    private func snapshotBatch(roots: [String], checkpoints: [String: AuthorizationCheckpoint], prior: [String: AuthorizedAccount]) async throws -> (accounts: [String: AuthorizedAccount], deadline: ContinuousClock.Instant) {
        struct Request: Encodable {
            let origin: String; let nonce: String; let roots: [String]
            var device: V5Device?; var signedAt: Int64?; var signature: String?
            enum CodingKeys: String, CodingKey { case origin, nonce, roots, device, signedAt = "signed_at", signature }
        }
        guard !roots.isEmpty, roots.count <= 2, Set(roots).count == roots.count else { throw V5IdentityError.invalid }
        let nonce = V5Crypto.random().base64EncodedString(), started = now()
        var request = Request(origin: configuration.origin, nonce: nonce, roots: roots)
        if let device, let signer {
            let signedAt = Int64(Date().timeIntervalSince1970)
            request.device = device; request.signedAt = signedAt
            request.signature = try await signer(V5Crypto.message("Chirp authorization read v5",
                [configuration.origin, nonce, device.digest, String(signedAt)] + roots.sorted()))
        }
        // Only a fully verified in-memory state can serve as a base. A persisted
        // checkpoint alone still requires reading and verifying the whole log.
        var bases: [String: AuthorizedAccount] = [:]
        for root in roots {
            if let state = prior[root], state.canResumeView, state.root == root, state.verifiedOrigin == configuration.origin,
               state.verificationKey == configuration.publicKey, checkpoints[root] == state.checkpoint {
                bases[root] = state
            }
        }
        let cursors = bases.count == roots.count ? try JSONEncoder().encode(bases.mapValues(\.cursor)).base64EncodedString() : nil
        let data = try await post("snapshot", body: JSONEncoder().encode(request), cursors: cursors)
        let envelope = try JSONDecoder().decode(AuthorizationEnvelope.self, from: data)
        let accounts = try envelope.verify(configuration: configuration, nonce: nonce, roots: roots, checkpoints: checkpoints,
            prior: bases, reader: signer == nil ? nil : device)
        // With cursors the only full-batch response is a change in reader permissions.
        if cursors != nil, envelope.kind == nil,
           !accounts.contains(where: { bases[$0.key]?.privateView != $0.value.privateView }) {
            throw V5IdentityError.changed
        }
        let deadline = started.advanced(by: .seconds(60))
        guard deadline > now() else { throw V5IdentityError.expired }
        return (accounts, deadline)
    }

    func append(_ event: AuthorizationEvent) async throws { _ = try await post("append", body: JSONEncoder().encode(event)) }

    private func post(_ path: String, body: Data, cursors: String? = nil, operation: StaticString = #function) async throws -> Data {
        var request = URLRequest(url: configuration.url.appendingPathComponent("v5/" + path))
        request.httpMethod = "POST"; request.httpBody = body
        if let cursors { request.setValue(cursors, forHTTPHeaderField: "Chirp-Authorization-Cursors") }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request, maxBytes: 9 * 1024 * 1024, operation: operation)
        guard let response = response as? HTTPURLResponse else { throw V5IdentityError.invalid }
        guard response.statusCode == (path == "append" ? 204 : 200) else {
            throw ClientFailure.response(data: data, status: response.statusCode)
        }
        return data
    }
}
