#if os(macOS) && (CHIRP_DIRECT_UPDATES || SWIFT_PACKAGE)
import Foundation
import Observation

extension ClientVersion {
    init?(release: String) {
        guard let dot = release.lastIndex(of: ".") else { return nil }
        self.init(version: String(release[..<dot]), build: String(release[release.index(after: dot)...]))
    }

    func isNewer(than installed: ClientVersion) -> Bool {
        if version == installed.version { return build > installed.build }
        return version.compare(installed.version, options: .numeric) == .orderedDescending
    }
}

enum MacReleaseFeed {
    static let downloadPage = URL(string: "https://getchirp.youzifeile.com/")!
    private static let endpoint = downloadPage.appending(path: "api/releases")
    private static let limit = 64 * 1024

    private struct Feed: Decodable {
        struct Release: Decodable { let version: String }
        let macos: Release
    }

    // No site session, cookies, credentials or version-bearing default User-Agent.
    @concurrent static func latest(configuration: URLSessionConfiguration = .ephemeral) async throws -> ClientVersion? {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 6
        let session = URLSession(configuration: configuration, delegate: TunnelURLDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Chirp", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == endpoint, http.expectedContentLength <= limit else { return nil }
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else { return nil }
            body.append(byte)
        }
        let feed = try JSONDecoder().decode(Feed.self, from: body)
        return ClientVersion(release: feed.macos.version)
    }
}

/// One launch check per process. All manual entry points join the same in-flight request.
@MainActor @Observable final class MacReleaseChecker {
    enum Notice: Equatable {
        case available(String), current, failed
    }

    private let installed: ClientVersion?
    private let log: ClientLog
    private let retryDelay: Duration
    private let fetch: @MainActor () async throws -> ClientVersion?
    @ObservationIgnored private var started = false
    @ObservationIgnored private(set) var pending: Task<Void, Never>?
    private(set) var requestedManually = false
    var checkingManually: Bool { requestedManually && notice == nil }
    private(set) var notice: Notice?

    init(installed: ClientVersion? = ClientVersion(), log: ClientLog = .shared,
         retryDelay: Duration = .seconds(2),
         fetch: @escaping @MainActor () async throws -> ClientVersion? = { try await MacReleaseFeed.latest() }) {
        self.installed = installed
        self.log = log
        self.retryDelay = retryDelay
        self.fetch = fetch
    }

    func dismiss() {
        requestedManually = false
        notice = nil
    }

    func check(automatic: Bool = false) {
        if automatic {
            guard !started else { return }
            started = true
        } else {
            requestedManually = true
        }
        guard pending == nil, notice == nil else { return }
        let generation = log.recordingGeneration
        pending = Task {
            defer {
                pending = nil
                if notice == nil { requestedManually = false }
            }
            let retries = automatic ? 3 : 0
            for attempt in 0...retries {
                if attempt > 0 {
                    do { try await Task.sleep(for: retryDelay * attempt) } catch { return }
                }
                guard !Task.isCancelled else { return }
                guard let installed else { break }
                guard let latest = try? await fetch() else { continue }
                guard !Task.isCancelled else { return }
                if latest.isNewer(than: installed) {
                    notice = .available("\(latest.version) (\(latest.build))")
                } else if checkingManually {
                    notice = .current
                }
                return
            }
            guard !Task.isCancelled else { return }
            if automatic {
                log.record(.network, "automaticUpdateCheck", outcome: .failed, generation: generation)
            }
            if checkingManually { notice = .failed }
        }
    }
}
#endif
