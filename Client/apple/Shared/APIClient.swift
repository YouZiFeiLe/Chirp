import ChirpMLS
import Foundation

final class TunnelURLDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// One WebSocket, one rustls context and one multiplexed HTTP/2 connection.
/// No credentials, room IDs or application requests are sent to the outer HTTP server.
@MainActor final class APIClient {
    let loginID = UUID()
    let site: ServerConnection
    let native: MLSClient
    let generation: UInt64
    let networkClock: NetworkClock
    // Only a guard against replacing a newer login. Never saved or used
    // instead of a fresh, tunnel-bound challenge.
    var loginContinuity: Data? {
        didSet { latestAdminReview = nil }
    }
    var latestAdminReview: UUID?
    var withdrawal: RoomWithdrawal?
    var joinedEntries = Set<Data>()
    var onRoomRemoval: ((String, Data?) -> Void)?
    var onAuthorizationChange: ((Result<Void, Error>) -> Void)?
    var onProfileChange: ((MemberChoice) -> Void)?
    var onMemberRemoval: ((_ matches: (RoomMember) -> Bool) -> Void)?
    private let session: URLSession
    var outerDelegate: (any URLSessionDelegate)? { session.delegate }
    private let socket: URLSessionWebSocketTask
    private let h2: TunnelHTTP2
    let admission = TunnelAdmission()
    let diagnostics = NetworkDiagnostics()
    private(set) var receivedResponses: UInt64 = 0
    private(set) var eventReceivedAt: ContinuousClock.Instant?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private struct Outgoing {
        let bytes: Data
        var written = [() -> Void]()
    }
    private var outgoing = [Outgoing]()
    private enum State { case open, interrupted, closed }
    private var state = State.open
    var isOpen: Bool { state == .open }
    private var closed: Bool { !isOpen }
    var interrupted: Bool { state == .interrupted }
    private final class Response {
        let path: String
        var expected: Int?
        var received = 0
        var status: Int?
        var body = Data()
        var events = HTTPEventStream()
        let onEvent: ((CBOR) throws -> Void)?
        let onStreamEnd: ((Error?) -> Void)?
        let done: CheckedContinuation<(Int, CBOR), any Error>
        var timeout: Task<Void, Never>?
        var timing: ControlRequest?
        var pendingWrite: (TunnelHTTP2.BodyWrite, () -> Void)?
        init(_ path: String, _ onEvent: ((CBOR) throws -> Void)?, _ onStreamEnd: ((Error?) -> Void)?,
             _ done: CheckedContinuation<(Int, CBOR), any Error>) {
            self.path = path
            if path == ChirpProtocol.directoryPath { events.itemLimit = 4096 }
            self.onEvent = onEvent
            self.onStreamEnd = onStreamEnd
            self.done = done
        }
        func finish(_ result: Result<(Int, CBOR), Error>) {
            timeout?.cancel()
            // Withdraw media before another queued response can run.
            switch result {
            case .success: onStreamEnd?(nil)
            case .failure(let error): onStreamEnd?(error)
            }
            done.resume(with: result)
        }
    }
    private var streams = [Int: Response]()
    private var signals = [Int: RoomSignal]()

    #if DEBUG
    // Isolated room tests drive the ordered stream and individual HTTP
    // responses independently. This socket is never connected. A live
    // client's request path cannot be replaced.
    typealias TestRequest = @MainActor (String, CBOR, ((CBOR) throws -> Void)?) async throws -> (Int, CBOR)
    private var testRequest: TestRequest?
    convenience init(testSite site: ServerConnection, clock: NetworkClock = NetworkClock(), request: @escaping TestRequest) throws {
        let session = Self.outerSession()
        let socket = session.webSocketTask(with: URL(string: "wss://fixture.invalid/")!)
        try self.init(site, MLSClient(sid: site.sid, origin: site.origin), 0, clock, session, socket)
        testRequest = request
    }
    #endif

    static func outerSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false; config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config, delegate: TunnelURLDelegate(), delegateQueue: nil)
    }
    private init(_ site: ServerConnection, _ native: MLSClient, _ generation: UInt64, _ clock: NetworkClock, _ session: URLSession,
                 _ socket: URLSessionWebSocketTask) throws {
        self.site = site; self.native = native; self.generation = generation
        networkClock = clock
        self.session = session; self.socket = socket
        h2 = try TunnelHTTP2()
    }
    static func connect(_ site: ServerConnection, floor: UInt64, clock: NetworkClock, session: URLSession = outerSession()) async throws -> APIClient {
        let native = try MLSClient(sid: site.sid, origin: site.origin)
        var owned = true
        defer { if owned { session.invalidateAndCancel(); native.closeTLS() } }
        let url = URL(string: site.origin + "/.well-known/chirp/v6")!
        let (bytes, response) = try await session.bytes(from: url)
        if let http = response as? HTTPURLResponse, (500...599).contains(http.statusCode) {
            throw ClientFailure(.httpFailure, httpStatus: http.statusCode)
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url, http.mimeType == "application/cbor",
              http.expectedContentLength <= CBOR.limit else { throw ClientFailure(.invalidServerConfiguration) }
        var discovery = Data()
        for try await byte in bytes {
            guard discovery.count < CBOR.limit else { throw MLSError.invalid }
            discovery.append(byte)
        }
        let d = try CBOR.decode(discovery)
        let g = try native.startTLS(pin: site.pin, root: d.field("root").blob, der: d.field("root_der").blob,
                                    delegation: d.field("delegation").blob, manifest: d.field("manifest").blob, minimum: floor)
        let ws = session.webSocketTask(with: URL(string: "wss://" + site.authority + "/v6/tunnel")!)
        ws.maximumMessageSize = 256 * 1024
        ws.resume()
        let deadline = Task { try await Task.sleep(for: .seconds(15)); ws.cancel(with: .goingAway, reason: nil) }
        defer { deadline.cancel() }
        var firstPlain = Data()
        try await withTaskCancellationHandler {
            try await ws.send(.data(native.drainTLS()))
            while (try? native.binding()) == nil {
                guard case .data(let record) = try await ws.receive(), !record.isEmpty else { throw MLSError.invalid }
                // The Go server can send its HTTP/2 preface immediately after TLS Finished.
                let plain = try native.feedTLS(record)
                let reply = try native.drainTLS()
                if !reply.isEmpty { try await ws.send(.data(reply)) }
                firstPlain.append(plain)
            }
            try Task.checkCancellation()
        } onCancel: { ws.cancel(with: .goingAway, reason: nil) }
        deadline.cancel()
        let api = try APIClient(site, native, g, clock, session, ws)
        try api.flush()
        if !firstPlain.isEmpty { try api.accept(firstPlain) }
        api.reader = Task { [weak api, ws] in
            do {
                while !Task.isCancelled {
                    let message: URLSessionWebSocketTask.Message
                    do { message = try await ws.receive() }
                    catch { api?.close(ClientFailure(.networkFailure)); return }
                    guard case .data(let data) = message, !data.isEmpty, let api else { throw MLSError.invalid }
                    try api.receive(data)
                }
            } catch { api?.close(error) }
        }
        // The only reference remains here until the complete, exact echo arrives.
        owned = false
        do {
            try await api.declareProfile()
            try Task.checkCancellation()
            guard api.isOpen else { throw ClientFailure(.networkFailure) }
            return api
        } catch {
            api.close(error)
            if error is MLSError { throw ClientFailure(.profileMismatch) }
            throw error
        }
    }

    func declareProfile() async throws {
        let (status, echo) = try await request(ChirpProtocol.profilePath, ChirpProtocol.declaration,
                                               deadline: .now + .seconds(10))
        guard status == 200, echo.data == ChirpProtocol.declaration.data else {
            throw ClientFailure(.profileMismatch, httpStatus: status)
        }
    }
    func close(_ error: any Error = CancellationError()) {
        guard !closed else { return }
        latestAdminReview = nil
        state = error is CancellationError ? .closed : .interrupted
        admission.close()
        reader?.cancel(); writer?.cancel()
        socket.cancel(with: .goingAway, reason: nil); session.invalidateAndCancel()
        native.cancelSAS(); native.closeTLS(); h2.close(); outgoing.removeAll()
        let pending = streams.values
        streams.removeAll()
        for s in pending { s.finish(.failure(error)) }
        for stream in signals.values { stream.finish(error) }
        signals.removeAll()
        diagnostics.flushAll()
    }
    private func flush() throws {
        let plain = try h2.drain()
        if !plain.isEmpty {
            // Keep every TLS write within both the C ABI and WebSocket frame limits.
            var rest = plain
            while !rest.isEmpty {
                let n = min(rest.count, 48 * 1024)
                outgoing.append(Outgoing(bytes: try native.sendTLS(rest.prefix(n))))
                rest = rest.dropFirst(n)
            }
            // Acknowledge at the end of this flush, after every TLS fragment
            // covering the request body has actually left the socket queue.
            for response in streams.values {
                if let (marker, acknowledge) = response.pendingWrite, marker.drained {
                    response.pendingWrite = nil
                    if let timing = response.timing { timing.timing.writerMS = timing.elapsed() }
                    outgoing[outgoing.count - 1].written.append(acknowledge)
                }
            }
        }
        guard outgoing.count <= 256 else { throw MLSError.invalid }
        if writer == nil && !outgoing.isEmpty {
            writer = Task { [weak self] in
                guard let self else { return }
                do {
                    while !outgoing.isEmpty {
                        let item = outgoing.removeFirst()
                        try await socket.send(.data(item.bytes))
                        guard isOpen else { return }
                        for written in item.written { written() }
                    }
                    writer = nil
                } catch { close(ClientFailure(.networkFailure)) }
            }
        }
    }
    private func receive(_ data: Data) throws {
        let receivedAt = ContinuousClock.now
        let plain = try native.feedTLS(data)
        let tls = try native.drainTLS()
        if !tls.isEmpty { outgoing.append(Outgoing(bytes: tls)) }
        try accept(plain, receivedAt: receivedAt)
    }
    private func accept(_ plain: Data, receivedAt: ContinuousClock.Instant = .now) throws {
        let events = try h2.receive(plain)
        admission.negotiate(h2.maxConcurrentStreams)
        for event in events {
            switch event {
            case let .headers(id, status, type, length, end):
                if let signal = signals[id] {
                    guard status == 200, type == TunnelHTTP2.signalType, !end, !signal.ready else {
                        closeSignal(id, ClientFailure(.voiceConnectionFailed), reset: !end)
                        continue
                    }
                    signal.ready = true
                    continue
                }
                guard let s = streams[id] else { continue }
                if let timing = s.timing { timing.timing.headersMS = timing.elapsed() }
                let directory = s.path == ChirpProtocol.directoryPath
                if s.path == ChirpProtocol.profilePath {
                    switch status {
                    case 408: throw URLError(.timedOut)
                    case 429: throw ClientFailure(.tunnelBusy, httpStatus: status)
                    case 500...599 where status != 501: throw ClientFailure(.httpFailure, httpStatus: status)
                    case 200 where length == nil || length == 32: break
                    default: throw ClientFailure(.profileMismatch, httpStatus: status)
                    }
                }
                if directory, let length, length > 8 * 1024 * 1024 { throw ClientFailure(.directoryLimit) }
                s.expected = length
                if s.onEvent != nil && status != 200 && !directory {
                    abort(id, ClientFailure(.httpFailure, httpStatus: status), reset: !end)
                    continue
                }
                guard s.status == nil, type == (s.onEvent != nil && status == 200 ? "application/cbor-seq" : "application/cbor")
                    else { throw MLSError.invalid }
                s.status = status
                if end { try finish(id, s) }
            case let .data(id, body, end):
                if let signal = signals[id] {
                    do {
                        try signal.receive(body)
                        if end { closeSignal(id, URLError(.networkConnectionLost), reset: false) }
                    } catch { closeSignal(id, error, reset: !end) }
                    continue
                }
                guard let s = streams[id] else { continue }
                guard let status = s.status else { throw MLSError.invalid }
                s.received += body.count
                if s.path == ChirpProtocol.profilePath, s.received > 32 { throw ClientFailure(.profileMismatch) }
                if s.path == ChirpProtocol.directoryPath, s.received > 8 * 1024 * 1024 { throw ClientFailure(.directoryLimit) }
                if let deliver = s.onEvent, status == 200 {
                    eventReceivedAt = receivedAt
                    defer { eventReceivedAt = nil }
                    do { try s.events.receive(body, ended: end, deliver: deliver) }
                    catch { abort(id, error, reset: !end); continue }
                } else {
                    guard s.body.count + body.count <= CBOR.limit else { throw MLSError.invalid }
                    s.body.append(body)
                }
                if end { try finish(id, s) }
            case .reset(let id):
                closeSignal(id, URLError(.networkConnectionLost), reset: false)
                abort(id, URLError(.networkConnectionLost), reset: false)
            }
        }
        try flush()
    }
    private func finish(_ id: Int, _ s: Response) throws {
        if let timing = s.timing { timing.timing.responseMS = timing.elapsed() }
        guard let status = s.status else { throw MLSError.invalid }
        guard s.expected == nil || s.received == s.expected else { throw MLSError.invalid }
        if s.path == ChirpProtocol.profilePath, s.body != ChirpProtocol.declaration.data {
            throw ClientFailure(.profileMismatch)
        }
        let v: CBOR = s.onEvent != nil && status == 200 ? .null : try CBOR.decode(s.body)
        guard streams.removeValue(forKey: id) != nil else { return }
        if status == 200 { receivedResponses &+= 1 }
        s.finish(.success((status, v)))
    }
    private func abort(_ id: Int, _ error: any Error, reset: Bool) {
        guard let s = streams.removeValue(forKey: id) else { return }
        s.finish(.failure(error))
        if reset { h2.cancel(id); do { try flush() } catch { close(error) } }
    }
    func request(_ path: String, _ body: CBOR = .map([:]), intent: String? = nil,
                 deadline: ContinuousClock.Instant? = nil,
                 recheck: (() throws -> Void)? = nil,
                 timing: ControlRequest? = nil,
                 written: (() -> Void)? = nil,
                 onStreamEnd: ((Error?) -> Void)? = nil,
                 onEvent: ((CBOR) throws -> Void)? = nil) async throws -> (Int, CBOR) {
        let read = ControlKind.directoryRead(path).flatMap {
            diagnostics.log.recordingGeneration == 0 ? nil : ControlRequest($0, log: diagnostics.log)
        }
        let sample = timing ?? read
        do {
            let response = try await perform(path, body, intent: intent, deadline: deadline, recheck: recheck,
                                             timing: sample, written: written, onStreamEnd: onStreamEnd, onEvent: onEvent)
            if let sample { sample.timing.resumedMS = sample.elapsed() }
            if let read { diagnostics.finish(read, error: response.0 == 200 ? nil : failure(response.0, response.1)) }
            return response
        } catch {
            if let read { diagnostics.finish(read, error: error) }
            throw error
        }
    }

    private func perform(_ path: String, _ body: CBOR, intent: String?, deadline: ContinuousClock.Instant?,
                         recheck: (() throws -> Void)?, timing: ControlRequest?, written: (() -> Void)?,
                         onStreamEnd: ((Error?) -> Void)?, onEvent: ((CBOR) throws -> Void)?) async throws -> (Int, CBOR) {
        let end = deadline ?? .now + .seconds(30)
        let long = onEvent != nil && path != ChirpProtocol.directoryPath
        timing?.waitingSince = .now
        timing?.timing.streams = admission.used
        timing?.timing.queued = admission.queued
        let slot = try await admission.acquire(path, long: long, until: end)
        defer { admission.release(slot) }
        timing?.admitted(used: admission.used, queued: admission.queued)
        try Task.checkCancellation()
        guard !closed else { throw ClientFailure(.networkFailure) }
        try recheck?()
        guard end > .now else { throw URLError(.timedOut) }
        #if DEBUG
        if let testRequest {
            written?()
            return try await testRequest(path, body, onEvent)
        }
        #endif
        let marker = written != nil || (timing?.generation ?? 0) != 0 ? TunnelHTTP2.BodyWrite() : nil
        let encoded = body.data
        guard end > .now else { throw URLError(.timedOut) }
        let id = try h2.request(authority: site.authority, path: path, body: encoded, intent: intent, marker: marker)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let s = Response(path, onEvent, onStreamEnd, continuation); streams[id] = s
                s.timing = timing
                if let marker {
                    s.pendingWrite = (marker, {
                        if let timing { timing.timing.writtenMS = timing.elapsed() }
                        written?()
                    })
                }
                if !long || deadline != nil {
                    s.timeout = Task { [weak self] in
                        do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
                        self?.abort(id, URLError(.timedOut), reset: true)
                    }
                }
                do { try flush() } catch { close(error) }
            }
        } onCancel: { Task { @MainActor in self.abort(id, CancellationError(), reset: true) } }
    }
    @discardableResult func post(_ path: String, _ body: [String: CBOR] = [:],
                                 deadline: ContinuousClock.Instant? = nil,
                                 recheck: (() throws -> Void)? = nil) async throws -> CBOR {
        let (status, value) = try await request(path, .map(body), deadline: deadline, recheck: recheck)
        guard status == 200 else { throw failure(status, value) }
        return value
    }
    func failure(_ status: Int, _ value: CBOR) -> ClientFailure {
        return ClientFailure(serverCode: (try? value.string) ?? "CLIENT_HTTP_FAILURE", httpStatus: status)
    }

    func acceptProfile(_ response: CBOR, account: Data) throws {
        let profile = try MemberChoice(response)
        guard profile.id == account else { throw ClientFailure(.invalidResponse) }
        onProfileChange?(profile)
    }
}

@MainActor final class RoomSignal {
    let id: Int
    var ready = false
    private var onEnd: ((Error) -> Void)?
    private var pending = Data()
    private let pipe = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingOldest(32))
    var messages: AsyncThrowingStream<Data, Error> { pipe.stream }
    init(id: Int, onEnd: @escaping (Error) -> Void) {
        self.id = id
        self.onEnd = onEnd
    }

    func finish(_ error: Error) {
        guard let onEnd else { return }
        self.onEnd = nil
        ready = false
        // Stop media before buffered signals and asynchronous room delegates drain.
        onEnd(error)
        pipe.continuation.finish(throwing: error)
    }

    func receive(_ bytes: Data) throws {
        guard ready else { throw MLSError.invalid }
        pending.append(bytes)
        while pending.count >= 4 {
            let n = pending.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard (1...256 * 1024).contains(n) else { throw MLSError.invalid }
            guard pending.count >= 4 + n else { return }
            let packet = Data(pending.dropFirst(4).prefix(n))
            pending.removeFirst(4 + n)
            guard case .enqueued = pipe.continuation.yield(packet) else { throw MLSError.unavailable }
        }
    }
}

extension APIClient {
    func openSignal(room: String, entry: String, offer: Data?, recheck: () throws -> Void,
                    onEnd: @escaping (Error) -> Void) async throws -> RoomSignal {
        let slot = try await admission.acquire("/room/signal", long: true, until: .now + .seconds(30))
        var handedOff = false
        defer { if !handedOff { admission.release(slot) } }
        try Task.checkCancellation()
        try recheck()
        guard !closed, signals.isEmpty else { throw ClientFailure(.voiceConnectionFailed) }
        let id = try h2.openSignal(authority: site.authority, room: room, entry: entry, offer: offer)
        let signal = RoomSignal(id: id) { [admission] error in
            onEnd(error)
            admission.release(slot)
        }
        signals[id] = signal
        handedOff = true
        do { try flush() } catch { close(error); throw error }
        return signal
    }

    func sendSignal(_ id: Int, data: Data) throws {
        guard signals[id]?.ready == true else { throw ClientFailure(.voiceDisconnected) }
        do { try h2.signal(id, bytes: data); try flush() }
        catch { closeSignal(id, error); throw error }
    }

    func closeSignal(_ id: Int, _ error: Error = CancellationError(), reset: Bool = true) {
        guard let signal = signals.removeValue(forKey: id) else { return }
        signal.finish(error)
        if reset { h2.cancel(id); do { try flush() } catch { close(error) } }
    }
}
