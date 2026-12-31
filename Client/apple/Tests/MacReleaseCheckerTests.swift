#if os(macOS) && (CHIRP_DIRECT_UPDATES || SWIFT_PACKAGE)
import Foundation
import Synchronization
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
#endif

private final class ReleaseURLProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        let body: String
        var status = 200
        var requests: [URLRequest] = []
    }
    static let reply = Mutex(Reply(body: ""))

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = Self.reply.withLock { value in
            value.requests.append(request)
            return value
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Suite struct MacReleaseCheckerTests {
    private let installed = ClientVersion(release: "2026.10.12.9")!

    @Test func comparesAllFourNumbersAndValidatesLikeTheBundle() {
        for newer in ["2027.1.1.1", "2026.11.1.1", "2026.10.13.1", "2026.10.12.10"] {
            #expect(ClientVersion(release: newer)?.isNewer(than: installed) == true)
        }
        for older in ["2026.9.30.100", "2026.10.9.40", "2026.10.12.8", "2026.10.12.9"] {
            #expect(ClientVersion(release: older)?.isNewer(than: installed) == false)
        }
        for invalid in ["", "1.2.3", "1.2.3.4.5", "1..3.4", "1.2.3.-1", "1.2.3.4-beta",
                        "1.2.3.4\n", "1.2.3.４", "1.2.3.0", "1.2.3.2147483648"] {
            #expect(ClientVersion(release: invalid) == nil)
        }
    }

    @Test func onlyAcceptsBoundedMacMetadataFromAnAnonymousGet() async throws {
        func read(_ body: String, status: Int = 200) async -> ClientVersion? {
            ReleaseURLProtocol.reply.withLock { $0 = .init(body: body, status: status) }
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [ReleaseURLProtocol.self]
            return try? await MacReleaseFeed.latest(configuration: config)
        }
        let valid = #"{"ios":{"version":"2099.1.1.1"},"macos":{"version":"2026.10.12.9","downloadUrl":"https://example.invalid"}} "#
        let version = try #require(await read(valid))
        #expect(version.version == installed.version && version.build == installed.build)
        let requests = ReleaseURLProtocol.reply.withLock { $0.requests }
        try #require(requests.count == 1)
        let request = requests[0]
        #expect(request.url?.absoluteString == "https://getchirp.youzifeile.com/api/releases")
        #expect(request.httpMethod == "GET" && request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Chirp")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(MacReleaseFeed.downloadPage.absoluteString == "https://getchirp.youzifeile.com/")
        #expect(await read(valid, status: 302) == nil)
        #expect(await read(valid, status: 503) == nil)
        #expect(await read(valid + String(repeating: " ", count: 65536)) == nil)
        for bad in ["[]", "<html>", #"{"windows":{"version":"2099.1.1.1"}}"#,
                    #"{"macos":{"version":123}}"#, #"{"macos":{"version":"1.2.3"}}"#] {
            #expect(await read(bad) == nil)
        }
    }

    @Test func startupIsSilentUnlessNewerAndOnlyRunsOnce() async {
        for release in ["2026.9.1.1", "2026.10.12.9", "2026.10.12.10"] {
            var requests = 0
            let updates = MacReleaseChecker(installed: installed, retryDelay: .zero) {
                requests += 1
                return ClientVersion(release: release)
            }
            updates.check(automatic: true)
            #expect(!updates.checkingManually)
            await updates.pending?.value
            let newer = release == "2026.10.12.10"
            #expect(updates.notice == (newer ? .available("2026.10.12 (10)") : nil))
            updates.dismiss()
            updates.check(automatic: true)
            #expect(updates.pending == nil && requests == 1)
            updates.check()
            await updates.pending?.value
            #expect(updates.notice == (newer ? .available("2026.10.12 (10)") : .current))
            #expect(requests == 2 && !updates.checkingManually)
        }
    }

    @Test func repeatedTapsShareStartupRetriesAndStopAfterSuccess() async {
        var requests = 0
        let updates = MacReleaseChecker(installed: installed, retryDelay: .zero) {
            requests += 1
            if requests == 1 { throw URLError(.timedOut) }
            if requests == 2 { return nil }
            return installed
        }
        updates.check(automatic: true)
        updates.check()
        updates.check()
        #expect(updates.checkingManually)
        await updates.pending?.value
        #expect(requests == 3 && updates.notice == .current)
    }

    @Test(arguments: [true, false])
    func onlyExhaustedLaunchChecksRecordOneFailureWhenEnabled(enabled: Bool) async throws {
        let fixture = try ClientLogFixture(enabled: enabled)
        var requests = 0
        let updates = MacReleaseChecker(installed: installed, log: fixture.log, retryDelay: .zero) {
            requests += 1
            throw URLError(.notConnectedToInternet)
        }
        updates.check(automatic: true)
        await updates.pending?.value
        #expect(requests == 4 && updates.notice == nil)
        updates.check()
        await updates.pending?.value
        #expect(requests == 5 && updates.notice == .failed)
        if enabled {
            let data = try await fixture.log.export()
            let rows = try fixture.rows(data, "SELECT event, outcome, error_code, duration_us, http_status, details FROM network")
            #expect(rows == [["automaticUpdateCheck", "failed", "", "", "", ""]])
        } else {
            await #expect(throws: ChirpLogError.empty) { try await fixture.log.export() }
        }
    }

    @Test func cancellationStopsRetriesAndFeedback() async throws {
        let fixture = try ClientLogFixture(enabled: true)
        var requests = 0
        let updates = MacReleaseChecker(installed: installed, log: fixture.log, retryDelay: .zero) {
            requests += 1
            try await Task.sleep(for: .seconds(30))
            return nil
        }
        updates.check(automatic: true)
        try await wait { requests == 1 }
        updates.pending?.cancel()
        await updates.pending?.value
        #expect(requests == 1 && updates.notice == nil)
        let data = try await fixture.log.export()
        #expect(try fixture.rows(data, "SELECT event FROM network").isEmpty)
    }
}
#endif
