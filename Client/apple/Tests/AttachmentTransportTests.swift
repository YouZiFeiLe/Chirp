import Foundation
import CryptoKit
import Synchronization
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
#endif

private final class ChunkURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        let status: Int
        var range: String? = nil
        let body: Data
        var declaredLength: Int? = nil
    }

    struct Script {
        var replies: [Reply] = []
        var requests: [URLRequest] = []
    }
    static let script = Mutex(Script())
    static var requests: [URLRequest] { script.withLock { $0.requests } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.script.withLock { script -> Reply? in
            script.requests.append(request)
            return script.replies.isEmpty ? nil : script.replies.removeFirst()
        }
        guard let reply, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        var headers = ["Content-Type": "application/octet-stream"]
        headers["Content-Range"] = reply.range
        headers["Content-Length"] = reply.declaredLength.map { String($0) }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite(.serialized) struct AttachmentRangeTests {
    private let id = String(repeating: "a", count: 32)
    private let normalPart = 128 * 1024

    private func transport(_ replies: [ChunkURLProtocol.Reply], bandwidth: AttachmentBandwidth = AttachmentBandwidth()) -> AttachmentTransport {
        ChunkURLProtocol.script.withLock { $0 = .init(replies: replies) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChunkURLProtocol.self]
        return AttachmentTransport(baseURL: URL(string: "https://attachment-range.invalid")!, credential: "test",
                                   admission: .init(roomID: "friends", entryID: "entry", identity: "alice.login.entry"),
                                   configuration: configuration, bandwidth: bandwidth)
    }

    @Test(arguments: [AttachmentNetworkPolicy.normal, .constrained])
    func assemblesRangesAndShortTail(policy: AttachmentNetworkPolicy) async throws {
        let bandwidth = AttachmentBandwidth()
        await bandwidth.update(policy)
        let count = policy == .normal ? normalPart : 64 * 1024
        let head = Data(repeating: 4, count: count), tail = Data([7, 8, 9]), length = count + tail.count
        let first = "0-\(count - 1)", last = "\(count)-\(length - 1)"
        let client = transport([.init(status: 206, range: "bytes \(first)/\(length)", body: head),
                                .init(status: 206, range: "bytes \(last)/\(length)", body: tail),
                                .init(status: 206, range: "bytes 0-2/3", body: tail)], bandwidth: bandwidth)
        defer { client.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        let data = try await client.downloadChunk(id, index: 0, length: length, deadline: deadline, check: {})
        #expect(data == head + tail)
        #expect(try await client.downloadChunk(id, index: 1, length: tail.count, deadline: deadline, check: {}) == tail)
        let requests = ChunkURLProtocol.requests
        #expect(requests.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=\(first)", "bytes=\(last)", "bytes=0-2"])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "X-Chirp-Entry") == "entry" &&
                                      $0.value(forHTTPHeaderField: "Authorization") == "Bearer test" })
    }

    @Test func wholeResponsesNeverReplaceAPrefixOrDisableRange() async throws {
        let whole = Data(repeating: 7, count: normalPart + 1)
        let client = transport([.init(status: 206, range: "bytes 0-\(normalPart - 1)/\(whole.count)", body: whole.dropLast()),
                                .init(status: 200, body: whole), .init(status: 200, body: Data([1]))])
        defer { client.close() }
        for length in [whole.count, 1] {
            await #expect(throws: ClientFailure(.attachmentIntegrity)) {
                try await client.downloadChunk(id, index: 0, length: length, deadline: .now.advanced(by: .seconds(3)), check: {})
            }
        }
        #expect(ChunkURLProtocol.requests.map { $0.value(forHTTPHeaderField: "Range") } ==
                ["bytes=0-\(normalPart - 1)", "bytes=\(normalPart)-\(normalPart)", "bytes=0-0"])
    }

    @Test func rejectsInvalidRangeHeadersAndBodyLengths() async throws {
        let length = normalPart + 1, part = Data(repeating: 1, count: normalPart)
        let expected = "bytes 0-\(normalPart - 1)/\(length)"
        let invalid: [ChunkURLProtocol.Reply] = [
            .init(status: 206, body: part),
            .init(status: 206, range: "bytes 1-\(normalPart)/\(length)", body: part),
            .init(status: 206, range: "bytes 0-\(normalPart)/\(length)", body: part),
            .init(status: 206, range: "bytes 0-\(normalPart - 1)/\(length + 1)", body: part),
            .init(status: 206, range: expected, body: part, declaredLength: normalPart - 1),
            .init(status: 206, range: expected, body: part.dropLast()),
            .init(status: 206, range: expected, body: part + Data([0])),
            .init(status: 200, body: part), .init(status: 201, body: part)
        ]
        for reply in invalid {
            let client = transport([reply])
            defer { client.close() }
            do {
                _ = try await client.downloadChunk(id, index: 0, length: length, deadline: .now.advanced(by: .seconds(2)), check: {})
                Issue.record("Accepted an invalid chunk response")
            } catch let error as ClientFailure { #expect(error.code == ClientErrorCode.attachmentIntegrity.rawValue) }
            #expect(ChunkURLProtocol.requests.count == 1)
        }
    }

    @Test(arguments: [206, 503])
    func checksPermissionBeforeTheNextPartAndBeforeRetry(status: Int) async throws {
        let length = normalPart + 1, bytes = Data(repeating: 1, count: normalPart)
        let client = transport([.init(status: status, range: "bytes 0-\(normalPart - 1)/\(length)", body: status == 206 ? bytes : Data())])
        defer { client.close() }
        do {
            _ = try await client.downloadChunk(id, index: 0, length: length, deadline: .now.advanced(by: .seconds(3))) {
                if !ChunkURLProtocol.requests.isEmpty { throw CancellationError() }
            }
            Issue.record("Continued downloading after loss of permission")
        } catch is CancellationError {}
        #expect(ChunkURLProtocol.requests.count == 1)
    }

    @Test func retryResizesTheRangeAndConsumesDownloadBudget() async throws {
        let small = 64 * 1024, length = normalPart + 1
        let bandwidth = AttachmentBandwidth(normalRate: normalPart * 2, constrainedRate: small * 4)
        let first = "0-\(small - 1)", second = "\(small)-\(normalPart - 1)", tail = "\(normalPart)-\(normalPart)"
        let data = Data(repeating: 8, count: small)
        let client = transport([.init(status: 503, body: Data()),
                                .init(status: 206, range: "bytes \(first)/\(length)", body: data),
                                .init(status: 206, range: "bytes \(second)/\(length)", body: data),
                                .init(status: 206, range: "bytes \(tail)/\(length)", body: Data([9]))], bandwidth: bandwidth)
        defer { client.close() }
        let start = ContinuousClock.now
        let result = try await client.downloadChunk(id, index: 0, length: length, deadline: start.advanced(by: .seconds(5))) {
            if ChunkURLProtocol.requests.count == 1 { await bandwidth.update(.constrained) }
        }
        #expect(result == data + data + Data([9]))
        #expect(ChunkURLProtocol.requests.map { $0.value(forHTTPHeaderField: "Range") } ==
                ["bytes=0-\(normalPart - 1)", "bytes=\(first)", "bytes=\(second)", "bytes=\(tail)"])
        #expect(start.duration(to: .now) >= .milliseconds(990))
    }
}

@Suite(.serialized) struct AttachmentHTTPTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CHIRP_ATTACHMENT_TEST_CONFIG"] != nil))
    func interoperabilityAndFailureRecovery() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["CHIRP_ATTACHMENT_TEST_CONFIG"])
        struct Client: Decodable {
            let credential: String; let room_id: String; let entry_id: String; let identity: String
            var admission: RoomAdmission { RoomAdmission(roomID: room_id, entryID: entry_id, identity: identity) }
        }
        struct Fixture: Decodable { let url: URL; let clients: [Client]; let maintenance_path: String }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(filePath: path)))
        let a = fixture.clients[0], b = fixture.clients[1], late = fixture.clients[2]
        let budget = AttachmentBandwidth()
        let sender = AttachmentTransport(baseURL: fixture.url, credential: a.credential, admission: a.admission, bandwidth: budget)
        let receiver = AttachmentTransport(baseURL: fixture.url, credential: b.credential, admission: b.admission, bandwidth: budget)
        let outsider = AttachmentTransport(baseURL: fixture.url, credential: late.credential, admission: late.admission)
        let senderAPI = APIClient(baseURL: fixture.url, credential: a.credential)
        let receiverAPI = APIClient(baseURL: fixture.url, credential: b.credential)
        defer { senderAPI.close(); receiverAPI.close() }
        let control = URLSession(configuration: .ephemeral)
        defer { sender.close(); receiver.close(); outsider.close(); control.invalidateAndCancel() }
        func fault(method: String, path: String, kind: String, remaining: Int) async throws {
            var request = URLRequest(url: fixture.url.appendingPathComponent("test/fault")); request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: ["method": method, "path": path, "kind": kind, "remaining": remaining])
            let (_, response) = try await control.data(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 204)
        }
        @Sendable func counts() async throws -> [String: [Int]] {
            let (data,_) = try await control.data(from: fixture.url.appendingPathComponent("test/requests"))
            return try JSONDecoder().decode([String:[Int]].self, from: data)
        }
        let senderEvents = sender.events(), receiverEvents = receiver.events()
        defer { senderEvents.cancel(); receiverEvents.cancel() }
        var senderIterator = senderEvents.events.makeAsyncIterator()
        var receiverIterator = receiverEvents.events.makeAsyncIterator()
        _ = try await senderIterator.next(); _ = try await receiverIterator.next()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = Data(repeating: 0x78, count: AttachmentTransport.chunkBytes * 3 + 19)
        let source = root.appendingPathComponent("original"); try original.write(to: source)
        let cache = AttachmentCache(directory: root.appendingPathComponent("cache", isDirectory: true))
        let alice = try cache.begin(), bob = try cache.begin()
        let metadata = AttachmentInfo(version: 1, id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            roomID: a.room_id, sender: a.identity, name: "interop.bin", mimeType: "application/octet-stream",
            size: Int64(original.count), digest: String(repeating: "0", count: 64), hasThumbnail: false)
        let key = Data(repeating: 3, count: 32)
        try alice.register(metadata, key: key)
        let info = try AttachmentCrypto.encrypt(source: source, info: metadata, lease: alice)
        let sealed = try Data(contentsOf: alice.url(info.id))
        try FileManager.default.removeItem(at: source)
        try bob.register(info, key: key)
        let remote = try await sender.create(info, recipients: [a.identity, b.identity])
        #expect(remote.state == .reserved && remote.chunk_bytes == AttachmentTransport.chunkBytes)
        _ = try await sender.create(info, recipients: [b.identity, a.identity, b.identity])
        let pending = try await receiver.status(info)
        #expect(pending.uploaded_chunks == 0 && pending.chunk_sha256 == nil)
        #expect(pending.delivery == nil && pending.server_copy == nil)
        #expect(try await senderAPI.diagnostics().diagnostics.admission?.uploads == 1)
        #expect(try await sender.status(info).delivery == AttachmentDelivery(pending: 1, received: 0, skipped: 0))
        let base = "/v1/rooms/\(a.room_id)/attachments/\(info.id)"
        try await fault(method: "PUT", path: base + "/chunks/0", kind: "lost_ack", remaining: 1)
        try await fault(method: "PUT", path: base + "/chunks/1", kind: "busy", remaining: 1)
        try await fault(method: "PUT", path: base + "/chunks/2", kind: "unavailable", remaining: 4)
        let start = ContinuousClock.now
        do { _ = try await sender.upload(info, lease: alice, authorize: {}, progress: { _ in }); Issue.record("Persistent service failure completed an upload") }
        catch let error as ClientFailure { #expect(error.httpStatus == 503) }
        #expect(start.duration(to: .now) >= .seconds(1))
        let partial = try await receiver.status(info)
        #expect(partial.state == .uploading && partial.uploaded_chunks == 2 && partial.chunk_sha256?.count == 2)
        let before = try await counts()
        // A server progress claim is not trusted without matching local bytes.
        try await fault(method: "GET", path: base, kind: "bad_prefix", remaining: 1)
        do { _ = try await sender.upload(info, lease: alice, authorize: {}, progress: { _ in }); Issue.record("Mismatching committed prefix accepted") }
        catch let error as ClientFailure { #expect(error.code == ClientErrorCode.attachmentIntegrity.rawValue) }
        #expect(try await counts() == before)
        let window = try await setFixtureMaintenance(fixture.url, path: fixture.maintenance_path, revision: 0, minutes: 1)
        _ = try await sender.create(info, recipients: [a.identity, b.identity])
        let cancelInfo = AttachmentInfo(version: 1, id: String(repeating: "f", count: 32), roomID: a.room_id,
            sender: a.identity, name: "cancel.bin", mimeType: "application/octet-stream", size: 32,
            digest: String(repeating: "0", count: 64), hasThumbnail: false)
        do {
            _ = try await sender.create(cancelInfo, recipients: [a.identity, b.identity])
            Issue.record("New reservation accepted during maintenance")
        } catch let failure as ClientFailure {
            #expect(failure.code == ClientErrorCode.maintenanceActive.rawValue && failure.httpStatus == 503)
            #expect(!AttachmentTransport.retryable(failure))
        }
        let completed = try await sender.upload(info, lease: alice, authorize: {}, progress: { _ in })
        #expect(completed.state == .completed && completed.uploaded_chunks == completed.chunkCount)
        #expect(try await receiverAPI.diagnostics().diagnostics.admission?.pendingDownloads == 1)
        let afterUpload = try await counts()
        #expect(afterUpload["PUT " + base + "/chunks/0"] == before["PUT " + base + "/chunks/0"])
        #expect(afterUpload["PUT " + base + "/chunks/1"] == before["PUT " + base + "/chunks/1"])
        #expect(try Data(contentsOf: alice.url(info.id)) == sealed)
        let saved = try bob.partialURL(info.id)
        // Interrupt the second block after its first subrange. Only the verified first block survives.
        do {
            try await receiver.download(info, lease: bob, authorize: {
                if try await counts()["GET " + base + "/chunks/1"] != nil { throw CancellationError() }
            }, progress: { _ in })
            Issue.record("Paused transfer completed")
        } catch is CancellationError {}
        #expect(try Data(contentsOf: saved) == sealed.prefix(AttachmentTransport.chunkBytes))
        let afterPause = try await counts()
        // Download a verified prefix, repeatedly tear the next response, then
        // corrupt one local chunk. Resume must retain only the valid prefix.
        try await fault(method: "GET", path: base + "/chunks/2", kind: "torn_download", remaining: 4)
        do { try await receiver.download(info, lease: bob, authorize: {}, progress: { _ in }); Issue.record("Torn response completed a download") }
        catch { #expect(AttachmentTransport.retryable(error)) }
        #expect(try await counts()["GET " + base + "/chunks/0"] == afterPause["GET " + base + "/chunks/0"])
        var bytes = try Data(contentsOf: saved)
        #expect(bytes.count == 2 * AttachmentTransport.chunkBytes)
        #expect(!FileManager.default.fileExists(atPath: try bob.url(info.id).path))
        bytes[AttachmentTransport.chunkBytes] ^= 1; try bytes.write(to: saved)
        let beforeResume = try await counts()
        try await receiver.download(info, lease: bob, authorize: {}, progress: { _ in })
        let afterResume = try await counts()
        #expect(afterResume["GET " + base + "/chunks/0"] == beforeResume["GET " + base + "/chunks/0"])
        let requestsPerFullChunk = AttachmentTransport.chunkBytes / (128 * 1024)
        #expect(afterResume["GET " + base + "/chunks/1"]?.count == (beforeResume["GET " + base + "/chunks/1"]?.count ?? 0) + requestsPerFullChunk)
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        var restored = Data()
        try AttachmentCrypto.decrypt(info: info, lease: bob) { restored.append($0) }
        #expect(restored == original)
        #expect(try await sender.cancel(info).state == .completed)
        do { _ = try await outsider.status(info); Issue.record("Non-recipient obtained metadata") }
        catch let error as ClientFailure { #expect(error.code == ClientErrorCode.attachmentUnavailable.rawValue) }
        do { _ = try await sender.create(info, recipients: [a.identity, b.identity, late.identity]); Issue.record("Retry expanded the original audience") }
        catch let error as ClientFailure { #expect(error.code == ClientErrorCode.attachmentConflict.rawValue) }
        // Completed retries do not upload any chunks or need the source file.
        let beforeNoop = try await counts()
        _ = try await sender.upload(info, lease: alice, authorize: {}, progress: { _ in })
        #expect(try await counts() == beforeNoop)
        _ = try await setFixtureMaintenance(fixture.url, path: fixture.maintenance_path, revision: window.revision, minutes: 0)
        _ = try await sender.create(cancelInfo, recipients: [a.identity,b.identity])
        let cancelled = try await sender.cancel(cancelInfo)
        let receiverCancelled = try await receiver.status(cancelInfo)
        #expect(cancelled.state == .cancelled && receiverCancelled.state == .cancelled)
        do { _ = try await sender.create(cancelInfo, recipients: [a.identity,b.identity]); Issue.record("Cancelled object restarted") }
        catch let error as ClientFailure { #expect(error.code == ClientErrorCode.attachmentCancelled.rawValue) }
        // A receipt response can disappear after the last client triggers deletion.
        try await fault(method: "POST", path: base + "/received", kind: "lost_ack", remaining: 1)
        let delivered = try await receiver.received(info)
        #expect(delivered.state == .delivered)
        #expect(try await receiverAPI.diagnostics().diagnostics.admission?.pendingDownloads == 0)
        #expect(try await receiver.received(info).state == .delivered)
        let detail = try await sender.status(info)
        #expect(detail.delivery == AttachmentDelivery(pending: 0, received: 1, skipped: 0))
        #expect(detail.server_copy == .removed)
        let catalog = try await sender.catalog()
        let row = try #require(catalog.attachments.first { $0.id == info.id })
        #expect(row.delivery == detail.delivery && row.server_copy == nil)
        #expect(try await receiver.status(info).delivery == nil)
        #expect(try await sender.upload(info, lease: alice, authorize: {}, progress: { _ in }).state == .delivered)
        var stillLocal = Data()
        try AttachmentCrypto.decrypt(info: info, lease: bob) { stillLocal.append($0) }
        #expect(stillLocal == original)
        // Exercise enough data to leave startup bursts behind and report actual
        // loopback throughput. This is not a WAN or simultaneous voice benchmark.
        let largeBytes = Data(repeating: 0x71, count: 32 * 1024 * 1024)
        let largeSource = root.appendingPathComponent("large.bin"); try largeBytes.write(to: largeSource)
        let largeMetadata = AttachmentInfo(version: 1, id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            roomID: a.room_id, sender: a.identity, name: "large.bin", mimeType: "application/octet-stream",
            size: Int64(largeBytes.count), digest: String(repeating: "0", count: 64), hasThumbnail: false)
        let largeKey = Data(repeating: 9, count: 32)
        try alice.register(largeMetadata, key: largeKey)
        let large = try AttachmentCrypto.encrypt(source: largeSource, info: largeMetadata, lease: alice)
        try bob.register(large, key: largeKey)
        let lateEvents = outsider.events()
        defer { lateEvents.cancel() }
        var lateIterator = lateEvents.events.makeAsyncIterator()
        _ = try await lateIterator.next()
        _ = try await sender.create(large, recipients: [a.identity, b.identity, late.identity])
        let uploadStart = ContinuousClock.now
        _ = try await sender.upload(large, lease: alice, authorize: {}, progress: { _ in })
        let downloadStart = ContinuousClock.now
        try await receiver.download(large, lease: bob, authorize: {}, progress: { _ in })
        let downloadEnd = ContinuousClock.now
        var decodedHash = SHA256()
        try AttachmentCrypto.decrypt(info: large, lease: bob) { decodedHash.update(data: $0) }
        #expect(decodedHash.finalize() == SHA256.hash(data: largeBytes))
        #expect(try await receiver.received(large).state == .completed)
        // The third recipient leaves after one subrange. The server must deny the next GET.
        let third = try cache.begin(), left = Mutex(false)
        try third.register(large, key: largeKey)
        let thirdAPI = APIClient(baseURL: fixture.url, credential: late.credential)
        defer { thirdAPI.close() }
        let chunkGET = "GET /v1/rooms/\(a.room_id)/attachments/\(large.id)/chunks/0"
        let beforeThird = try await counts()[chunkGET]?.count ?? 0
        do {
            try await outsider.download(large, lease: third, authorize: {
                if !left.withLock({ $0 }), (try await counts()[chunkGET]?.count ?? 0) > beforeThird {
                    try await thirdAPI.leave(late.admission)
                    left.withLock { $0 = true }
                }
            }, progress: { _ in })
            Issue.record("Departed recipient completed a partial block")
        } catch let error as ClientFailure { #expect(error.code == ClientErrorCode.attachmentUnavailable.rawValue) }
        #expect(left.withLock { $0 })
        #expect(try Data(contentsOf: third.partialURL(large.id)).isEmpty)
        #expect(try !FileManager.default.fileExists(atPath: third.url(large.id).path))
        // The storage monitor reconciles departures once per second.
        var finalState = try await sender.status(large).state
        let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while finalState == .completed, ContinuousClock.now < cleanupDeadline {
            try await Task.sleep(for: .milliseconds(100))
            finalState = try await sender.status(large).state
        }
        #expect(finalState == .delivered)
        #expect(try await sender.status(large).delivery == AttachmentDelivery(pending: 0, received: 1, skipped: 1))
        func seconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
        let uploadSeconds = seconds(uploadStart.duration(to: downloadStart))
        let downloadSeconds = seconds(downloadStart.duration(to: downloadEnd))
        print(String(format: "Attachment loopback benchmark: 32 MiB, upload %.2f MiB/s, download %.2f MiB/s, total %.2f s (8 MiB/s policy; no voice or WAN).",
            32 / uploadSeconds, 32 / downloadSeconds, uploadSeconds + downloadSeconds))
        try await receiverAPI.leave(b.admission)
        do { _ = try await receiver.status(info); Issue.record("Departed entry retained permission") }
        catch let error as ClientFailure { #expect(error.code == ClientErrorCode.attachmentUnavailable.rawValue) }
        try cache.clearAll()
        #expect(!alice.contains(info.id) && !bob.contains(info.id))
        print("Attachment fault checks: uploaded prefix resumed at chunk 2; download retained chunk 0 and replaced corrupt chunk 1; 429 Retry-After and lost ACK recovered; ciphertext unchanged.")
    }
}
