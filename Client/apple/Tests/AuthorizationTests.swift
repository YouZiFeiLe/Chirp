import ChirpMLS
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
#endif

@Test func statusRequiresAuthenticatedServerKeyAndSite() throws {
    let n = try v6Core(), d = try v6Device(n)
    let id = try n.verify(d.bundle).id
    #expect(throws: MLSError.self) { try n.status(d.bundle.chain[0], account: d.bundle.account, device: id, root: d.bundle.root,
                                                 nonce: MLSClient.randomID(), floor: 1) }
    let alien = try MLSClient(sid: MLSClient.randomID(), origin: n.origin)
    #expect(throws: MLSError.self) { try alien.verify(d.bundle) }
}

@MainActor @Test func missingLocalDeviceStopsLoginWithoutReportingPermanentRevocation() async throws {
    let core = try v6Core(), local = try v6Device(core)
    let own = try TrustedDevice(local.bundle, core.verify(local.bundle))
    await #expect(throws: ClientFailure(.identityChanged)) {
        try await AuthorizationRefresh.read(own: own, core: core, targets: { [] },
                                            status: { _, _, _ in throw ClientFailure(.unexpected) })
    }
}

#if DEBUG
private func profileRow(_ account: Data) -> CBOR {
    .map(["account": .bytes(account), "display_name": .text("Member"), "profile_revision": .uint(1)])
}

@MainActor @Test func absentAccountsKeepOnlyExistingPinsWithoutGrantingTrust() async throws {
    let core = try v6Core(), local = try v6Device(core), other = try core.newAccount()
    let own = try TrustedDevice(local.bundle, core.verify(local.bundle))
    let phone = try other.issueDevice().bundle, desktop = try other.issueDevice().bundle
    let a = try TrustedDevice(phone, core.verify(phone)), b = try TrustedDevice(desktop, core.verify(desktop))
    let active = try v6Device(core), peer = try TrustedDevice(active.bundle, core.verify(active.bundle))
    let friend = try peer.named("Current")
    var book = TrustBook()
    try book.pin([a, b, peer])
    try book.verify(a.named("Former"), previousLabel: nil)
    try book.verify(friend, previousLabel: nil)
    var reads = 0
    let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { path, body, _ in
        #expect(path == "/profiles" && body == .map([:]))
        reads += 1
        return (200, .array([profileRow(own.account), profileRow(peer.account)]))
    }
    defer { api.close() }
    let present = AuthorizationRefresh(sid: core.sid, origin: core.origin, expires: .max, own: own,
        allowed: [own.id: (own, local.bundle), peer.id: (peer, active.bundle), a.id: (a, phone), b.id: (b, desktop)])
    var current = AuthorizationRefresh(sid: core.sid, origin: core.origin, expires: .max, own: own,
        allowed: [own.id: (own, local.bundle), peer.id: (peer, active.bundle)])
    #expect(throws: ClientFailure(.directoryInvalid)) { try book.validate(previous: book, directory: current) }
    let profiles = try await current.checkPresence(of: book, previous: nil, on: api)
    #expect(profiles?.members.count == 2 && reads == 1 && current.unlistedAccounts == [a.account])
    try book.validate(previous: book, directory: current)
    #expect(book.friends(identities: current.identities, removed: [:]).devices == [friend])
    #expect(current.denied.isEmpty && current.revokedDevices.isEmpty && current.bannedAccounts.isEmpty)

    var edited = book
    try edited.rename(friend, to: "Updated")
    try edited.validate(previous: book, directory: current)
    #expect(edited.records[a.id] == book.records[a.id] && edited.records[b.id] == book.records[b.id])
    try edited.verify(b.named("Former"), previousLabel: "Former")
    #expect(throws: ClientFailure(.directoryInvalid)) { try edited.validate(previous: book, directory: current) }
    let newDevice = try other.issueDevice().bundle
    var added = book
    try added.pin([TrustedDevice(newDevice, core.verify(newDevice))])
    #expect(throws: ClientFailure(.directoryInvalid)) { try added.validate(previous: book, directory: current) }
    #expect(throws: ClientFailure(.identityChanged)) { try TrustBook().validate(previous: book, directory: current) }
    var returning = present
    let extra = try await returning.checkPresence(of: book, previous: current, on: api)
    #expect(extra == nil && reads == 1 && returning.unlistedAccounts.isEmpty)
    try book.validate(previous: book, directory: returning)
    #expect(book.friends(identities: returning.identities, removed: [:]).devices.count == 2)
}

@MainActor @Test func missingDevicesRequireTwoConsistentCompleteLists() async throws {
    let core = try v6Core(), local = try v6Device(core), other = try core.newAccount()
    let own = try TrustedDevice(local.bundle, core.verify(local.bundle))
    let phone = try other.issueDevice().bundle, desktop = try other.issueDevice().bundle
    let a = try TrustedDevice(phone, core.verify(phone)), b = try TrustedDevice(desktop, core.verify(desktop))
    var book = TrustBook()
    try book.pin([a])
    var reads = 0
    let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { path, body, _ in
        #expect(path == "/profiles" && body == .map([:]))
        reads += 1
        let me = profileRow(own.account)
        switch reads {
        case 1: return (200, .array([me, profileRow(a.account)]))
        case 2: return (200, .array([me, me]))
        case 3: throw URLError(.timedOut)
        default: return (200, .array([me]))
        }
    }
    defer { api.close() }
    let old = AuthorizationRefresh(sid: core.sid, origin: core.origin, expires: .max, own: own,
                                   denied: [a.id: a], allowed: [own.id: (own, local.bundle)])
    var partial = AuthorizationRefresh(sid: core.sid, origin: core.origin, expires: .max, own: own,
                                       allowed: [own.id: (own, local.bundle), b.id: (b, desktop)])
    var absent = AuthorizationRefresh(sid: core.sid, origin: core.origin, expires: .max, own: own,
                                      allowed: [own.id: (own, local.bundle)])
    for (pins, previous) in [(book, nil), (TrustBook(), Optional(old))] {
        await #expect(throws: ClientFailure(.directoryInvalid)) {
            try await partial.checkPresence(of: pins, previous: previous, on: api)
        }
    }
    #expect(reads == 0)
    await #expect(throws: ClientFailure(.directoryInvalid)) {
        try await absent.checkPresence(of: book, previous: nil, on: api)
    }
    await #expect(throws: MLSError.self) { try await absent.checkPresence(of: book, previous: old, on: api) }
    await #expect(throws: URLError.self) { try await absent.checkPresence(of: book, previous: old, on: api) }
    #expect(absent.unlistedAccounts.isEmpty)
    _ = try await absent.checkPresence(of: book, previous: old, on: api)
    try book.validate(previous: book, directory: absent)
    #expect(absent.unlistedAccounts == [a.account] && reads == 4)
}
#endif
