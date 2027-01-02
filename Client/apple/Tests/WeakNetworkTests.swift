import ChirpMLS
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
import LiveKit
#endif

@MainActor @Suite struct WeakNetworkTests {
    private typealias Instant = ContinuousClock.Instant

    private func eventually(_ condition: () -> Bool) async throws {
        let end = Instant.now + .seconds(2)
        while !condition() {
            try #require(Instant.now < end)
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @Test func streamsReserveShortControlsAndDoNotEvictOnShrink() async throws {
        let queue = TunnelAdmission()
        let end = Instant.now + .seconds(3)
        var held = [TunnelAdmission.Slot]()
        for path in ["/events", "/room/events", "/room/signal", "/room/signal"] {
            held.append(try await queue.acquire(path, long: true, until: end))
        }
        for _ in 0..<24 { held.append(try await queue.acquire("/profiles", until: end)) }
        let background = Task { try await queue.acquire("/profiles", until: end) }
        try await eventually { queue.queued == 1 }
        for path in ["/room/group/permit", "/room/heartbeat", "/room/leave", "/room/group/accept"] {
            held.append(try await queue.acquire(path, until: end))
        }
        #expect(queue.used == 32 && queue.queued == 1)
        queue.negotiate(0)
        held.forEach(queue.release)
        #expect(queue.used == 0 && queue.queued == 1)
        let control = Task { try await queue.acquire("/room/group/permit", until: end) }
        try await eventually { queue.queued == 2 }
        queue.negotiate(1)
        let slot = try await control.value
        #expect(queue.used == 1 && queue.queued == 1)
        queue.release(slot)
        queue.release(try await background.value)
        #expect(queue.used == 0 && queue.queued == 0)
        await #expect(throws: URLError(.timedOut)) {
            _ = try await queue.acquire("/events", long: true, until: .now + .milliseconds(30))
        }
        #expect(queue.used == 0 && queue.queued == 0)
    }

    @Test func boundedQueueKeepsRoomForUrgentControl() async throws {
        let queue = TunnelAdmission()
        let end = Instant.now + .seconds(3)
        queue.negotiate(0)
        defer { queue.close() }
        let readers = (0..<64).map { _ in Task { try await queue.acquire("/profiles", until: end) } }
        try await eventually { queue.queued == readers.count }
        await #expect(throws: ClientFailure(.tunnelBusy)) { try await queue.acquire("/status", until: end) }
        let control = Task { try await queue.acquire("/room/heartbeat", until: end) }
        try await eventually { queue.queued == readers.count + 1 }
        queue.negotiate(1)
        let slot = try await control.value
        #expect(queue.queued == readers.count && queue.used == 1)
        queue.close()
        queue.release(slot)
        for reader in readers {
            await #expect(throws: ClientFailure(.networkFailure)) { try await reader.value }
        }
        #expect(queue.used == 0 && queue.queued == 0)
    }

    @Test func grantCancellationAndCloseCannotLeakOrEncode() async throws {
        let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { _, _, _ in
            Issue.record("A cancelled or superseded request reached the transport")
            return (200, .map([:]))
        }
        defer { api.close() }
        let queue = api.admission
        queue.negotiate(0)
        for before in [true, false] {
            let pending = Task { try await api.post("/profiles") }
            try await eventually { queue.queued == 1 }
            if !before { queue.negotiate(1) }
            pending.cancel()
            await #expect(throws: CancellationError.self) { try await pending.value }
            #expect(queue.queued == 0 && queue.used == 0)
        }
        queue.negotiate(0)
        let rejected = Task {
            try await api.post("/room/group/offer", recheck: { throw ClientFailure(.groupStateChanged) })
        }
        try await eventually { queue.queued == 1 }
        queue.negotiate(1)
        await #expect(throws: ClientFailure(.groupStateChanged)) { try await rejected.value }
        #expect(queue.used == 0)
        queue.negotiate(0)
        let waiting = Task { try await api.post("/room/heartbeat") }
        try await eventually { queue.queued == 1 }
        api.close()
        await #expect(throws: ClientFailure(.networkFailure)) { try await waiting.value }
        #expect(queue.queued == 0 && queue.used == 0)
    }

    @Test func settingsMayOvertakeAGrantButNeverRevokeAnEncodedStream() async throws {
        let queue = TunnelAdmission()
        queue.negotiate(0)
        let wait = Task { try await queue.acquire("/room/events", long: true, until: .now + .seconds(2)) }
        try await eventually { queue.queued == 1 }
        queue.negotiate(2)
        #expect(queue.used == 1)
        queue.negotiate(1)
        try await eventually { queue.queued == 1 && queue.used == 0 }
        queue.negotiate(2)
        queue.negotiate(0)
        try await eventually { queue.queued == 1 && queue.used == 0 }
        queue.negotiate(2)
        let open = try await wait.value
        queue.negotiate(0)
        #expect(queue.used == 1 && queue.queued == 0)
        queue.release(open)
        #expect(queue.used == 0)
    }

    @Test func exactReleaseRequiresNewClickAfterLostOrMismatchedReceipt() async throws {
        let place = RoomAdmission(roomID: "a", entry: Data(repeating: 7, count: 32))
        var attempts = 0
        let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { path, body, _ in
            #expect(path == "/room/leave" && body == .map(place.fields))
            attempts += 1
            if attempts <= 2 { throw URLError(.networkConnectionLost) }
            let id = attempts == 3 ? String(repeating: "0", count: 64) : place.entryID
            return (200, .map(["released": .text("absent"), "entry_id": .text(id)]))
        }
        defer { api.close() }
        let task = api.withdraw(place)
        let release = try #require(api.withdrawal)
        await #expect(throws: URLError.self) { try await task.value }
        await #expect(throws: ClientFailure.self) { try await release.confirm(on: api, retry: false) }
        #expect(attempts == 2)
        await #expect(throws: ClientFailure(.invalidResponse)) { try await release.confirm(on: api) }
        #expect(attempts == 3)
        try await release.confirm(on: api)
        try await release.confirm(on: api)
        #expect(attempts == 4)
        let another = try APIClient(testSite: api.site) { _, _, _ in throw CancellationError() }
        defer { another.close() }
        await #expect(throws: ClientFailure(.groupStateChanged)) { try await release.confirm(on: another) }
    }

    @Test func abandoningJoinDoesNotCancelReceiptOrAudioDrain() async throws {
        let place = RoomAdmission(roomID: "a", entry: Data(count: 32))
        let (stream, ready) = AsyncStream<Void>.makeStream()
        let (media, drained) = AsyncStream<Void>.makeStream()
        defer { ready.finish(); drained.finish() }
        let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { _, _, _ in
            for await _ in stream {}
            try Task.checkCancellation()
            return (200, .map(["released": .text("admission"), "entry_id": .text(place.entryID)]))
        }
        defer { api.close() }
        let task = api.withdraw(place)
        let release = try #require(api.withdrawal)
        release.draining(Task { for await _ in media {} })
        let joining = Task { try await release.confirm(on: api) }
        try await Task.sleep(for: .milliseconds(10))
        joining.cancel()
        await #expect(throws: CancellationError.self) { try await joining.value }
        ready.finish()
        #expect(try await task.value == .admission)
        await #expect(throws: URLError(.timedOut)) {
            try await release.confirm(on: api, until: .now + .milliseconds(25))
        }
        drained.finish()
        try await release.confirm(on: api)
        #expect(release.drained)
    }

    @Test func cancellingAQueuedReservationNeverTakesAPlace() async throws {
        let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { path, _, _ in
            #expect(path == "/room/preflight")
            return (200, .map([:]))
        }
        defer { api.close() }
        let check = try await api.preflight(room: "a", password: "")
        api.admission.negotiate(0)
        let join = Task { try await api.reserve(check, fresh: true) }
        try await eventually { api.admission.queued == 1 }
        join.cancel()
        try await eventually { api.admission.queued == 0 }
        api.admission.negotiate(1)
        await #expect(throws: CancellationError.self) { _ = try await join.value }
        #expect(api.admission.used == 0 && api.withdrawal == nil && api.joinedEntries.isEmpty)
    }

    @Test func explicitReentryRejectsReusedPlaceEvenAfterSuccess() async throws {
        let id = String(repeating: "34", count: 32)
        var leaves = 0
        let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { path, _, _ in
            switch path {
            case "/room/preflight": return (200, .map([:]))
            case "/room/reserve": return (200, .text(id))
            case "/room/leave":
                leaves += 1
                return (200, .map(["entry_id": .text(id), "released": .text("absent")]))
            default: throw CancellationError()
            }
        }
        defer { api.close() }
        let check = try await api.preflight(room: "a", password: "")
        let first = try await api.reserve(check, fresh: true)
        _ = try await api.withdraw(first).value
        await #expect(throws: ClientFailure(.groupStateChanged)) { try await api.reserve(check, fresh: true) }
        #expect(leaves == 2)
    }

    @Test func routeMigrationAndPausedRecoveryKeepTheSameWindow() async throws {
        let paths = ConnectionPaths()
        #expect(!paths.update(.wifi))
        #expect(!paths.update(.wifi))
        #expect(paths.update(.cellular))
        #expect(paths.update(.unavailable))
        let waiting = Task { try await paths.waitForRoute() }
        try await Task.sleep(for: .milliseconds(10))
        #expect(paths.update(.wifi))
        try await waiting.value
        paths.stop()
        #expect(!paths.update(.wired))
        #expect(paths.update(.wifi))
        let w = RecoveryWindow(), now = Instant.now
        #expect(try w.remaining(at: now) == .seconds(8))
        try w.begin(at: now)
        #expect(!w.retry(ClientFailure(.denied, httpStatus: 403), at: now))
        #expect(!w.retry(ClientFailure(.conflict, httpStatus: 409), at: now))
        #expect(!w.retry(URLError(.serverCertificateUntrusted), at: now))
        #expect(!w.retry(POSIXError(.EACCES), at: now))
        #expect(!w.retry(POSIXError(.ENOENT), at: now))
        #expect(w.retry(POSIXError(.ENOTCONN), at: now))
        #expect(w.retry(URLError(.networkConnectionLost), at: now + .milliseconds(20)))
        #expect(throws: URLError.self) { try w.begin(at: now + .milliseconds(419)) }
        try w.begin(at: now + .milliseconds(420))
        #expect(!w.retry(URLError(.timedOut), at: now + .seconds(1)))
        #expect(throws: URLError.self) { try w.begin(at: now + .seconds(2)) }
        #expect(throws: URLError.self) { try w.remaining(at: now + .seconds(8)) }
    }

    @Test func localBacklogAndAuthorizationHaveDistinctCauses() {
        #expect(RoomEndSource.specific(.init(.tunnelBusy)) == .backlog)
        #expect(RoomEndSource.specific(.init(.tunnelBusy, httpStatus: 429)) == nil)
        #expect(RoomEndSource.specific(.init(.denied, httpStatus: 403)) == .denied)
        #expect(RoomEndSource.specific(.init(.identityBlacklisted)) == .authorization)
        #expect(RoomEndSource.specific(.init(.authorizationStale)) == .authorization)
    }

    #if os(macOS)
    @Test func defaultMicLossRequiresConfirmedRemovalNotDiscoveryOrRenaming() {
        var route = DefaultAudioInput()
        let builtIn = CallAudioDevice(id: "a", name: "Microphone")
        let headset = CallAudioDevice(id: "b", name: "Microphone")
        func lost(_ system: String?, _ available: [CallAudioDevice], selected: String = "system") -> Bool {
            route.refresh(selected: selected, system: system, available: available)
        }
        #expect(!lost("a", [builtIn]))
        #expect(!lost("b", [builtIn, headset]))
        #expect(!lost(nil, []))
        #expect(lost("a", [builtIn]))
        #expect(!lost("a", [builtIn]))
        #expect(!lost("b", [headset], selected: "b"))
        #expect(!lost("a", [builtIn]))
    }
    #endif

    @Test func reentryNeverRestoresAnUnconfirmedMicrophone() {
        var choice = RoomMicrophoneChoice()
        choice.left("one", admitted: true, failure: .init(.networkTimeout), confirmedOpen: false)
        #expect(!choice.allowsEntry(in: "one"))
        #expect(choice.allowsEntry(in: "two"))
        choice.left("one", admitted: false, failure: nil, confirmedOpen: false)
        #expect(!choice.allowsEntry(in: "one"))
        choice.left("one", admitted: true, failure: .init(.authorizationStale), confirmedOpen: true)
        #expect(!choice.allowsEntry(in: "one"))
        choice.left("one", admitted: true, failure: .init(.networkFailure), confirmedOpen: true)
        #expect(choice.allowsEntry(in: "one"))
    }

    @Test func pauseDefersUploadAndFourDownloadsShareTheResumedLimit() async throws {
        let control = RoomNetwork(NetworkDiagnostics())
        let now = Instant.now, lease = now + .seconds(30)
        let slow = ControlRequest(.permit, start: now)
        control.begin(slow)
        control.finish(slow, error: URLError(.timedOut), at: now)
        let budget = AttachmentBandwidth(control: { control.policy(lease: lease) })
        await #expect(throws: URLError(.timedOut)) {
            try await budget.waitUntilActive(deadline: .now + .milliseconds(40)) {}
        }
        let permit = Task { try await budget.waitUntilActive(deadline: .now + .seconds(2)) {} }
        let downloads = (0..<4).map { _ in
            Task { try await budget.acquire(upTo: 128 * 1024, direction: .download, deadline: .now + .seconds(3)) }
        }
        for i in 1...3 {
            let step = now + .seconds(i)
            let ok = ControlRequest(.permit, start: step)
            ok.ordinary = true
            ok.timing.queueMS = 0
            control.begin(ok)
            control.finish(ok, at: step + .milliseconds(10))
        }
        let started = Instant.now
        try await permit.value
        for download in downloads { #expect(try await download.value == 32 * 1024) }
        #expect(started.duration(to: .now) >= .milliseconds(375))
    }

    @Test func pressureLimitsInflightWorkAndRecoversInSteps() async throws {
        let now = Instant.now, network = RoomNetwork(NetworkDiagnostics())
        let lease = now + .seconds(60)
        let first = ControlRequest(.permit, start: now)
        network.begin(first)
        #expect(network.policy(lease: lease, at: now + .milliseconds(50)) == .normal)
        #expect(network.policy(lease: lease, at: now + .milliseconds(51)) == .constrained)
        #expect(network.policy(lease: lease, at: now + .milliseconds(250)) == .limited)
        let bandwidth = AttachmentBandwidth(control: { network.policy(lease: lease, at: now + .milliseconds(500)) })
        #expect(try await bandwidth.acquire(upTo: 128 * 1024, direction: .download,
                                             deadline: .now + .seconds(1)) == 32 * 1024)
        #expect(network.policy(lease: lease, at: now + .seconds(1)) == .paused)
        network.finish(first, at: now + .seconds(1))
        for n in 1...9 {
            let start = now + .seconds(1 + n)
            let good = ControlRequest(.permit, start: start)
            good.ordinary = true
            good.timing.queueMS = 1
            network.begin(good)
            network.finish(good, at: start + .milliseconds(30))
            let expected: [AttachmentNetworkPolicy] = [.paused, .limited, .constrained, .normal]
            #expect(network.policy(lease: lease, at: start + .milliseconds(40)) == expected[n / 3])
        }
        let beat = ControlRequest(.heartbeat, start: now + .seconds(11))
        network.begin(beat)
        #expect(network.policy(lease: lease, at: now + .milliseconds(11_500)) == .limited)
        network.finish(beat, error: URLError(.timedOut), at: now + .seconds(12))
        #expect(network.policy(lease: lease, at: now + .seconds(12)) == .paused)
    }

    @Test func shadowIgnoresBusyCooldownAndFullWindowsUntilEligible() {
        let shadow = PermitCadence(.shadowA)
        let base = Instant.now
        func compare(_ begin: Int) -> Int {
            let start = base + .milliseconds(begin)
            let plan = shadow.next(start: start, done: start + .milliseconds(500), planned: start + .seconds(1))
            return milliseconds(start.duration(to: plan))
        }
        shadow.failed(busy: true, at: base)
        shadow.resetRound()
        #expect(compare(1_000) == 1_000)
        #expect(compare(2_000) == 1_000)
        #expect(compare(9_499) == 1_000)
        #expect(compare(10_500) == 800)
        shadow.failed(busy: true, at: base + .seconds(12))
        #expect(compare(22_000) == 1_000)
        #expect(compare(23_000) == 1_000)
        #expect(compare(24_000) == 800)
        for index in 0..<7 { shadow.start(base + .milliseconds(25_800 + index * 600)) }
        #expect(compare(29_999) == 1_000)
        #expect(compare(30_000) == 800)
    }

    @Test func productionTimersAdvanceBeforeSpikesWithoutMovingOtherDeadlines() {
        for platform in [PermitCadence.Target.iOS, .macOS] {
            let target = platform == .iOS ? 850 : 800
            let cadence = PermitCadence(platform)
            let loop = PermitLoop(continuous: false, peers: 1, cadence: cadence)
            let base = Instant.now
            func next(_ offset: Int, _ cost: Int, busy: Bool = false) -> Int {
                let start = base + .milliseconds(offset)
                loop.begin(at: start)
                loop.complete(start: start, done: start + .milliseconds(cost), success: !busy, evidence: nil, busy: busy)
                return milliseconds(start.duration(to: loop.next))
            }
            #expect(next(0, 35) == target)
            // The 2.1 s reply is now installable before the old 3 s deadline.
            #expect(loop.next + .milliseconds(2_100) < base + .seconds(3))
            #expect(next(1_000, 250) == target)
            #expect(next(2_000, 250) == 800)
            for index in 3...4 { #expect(next(index * 1_000, 30) == 800) }
            // Only one of the last four samples is still at least 250 ms.
            #expect(next(5_000, 30) == target)
            #expect(next(6_000, 30) == target)
            #expect(next(7_000, 500) == 800)
            #expect(next(8_000, 812) == 962)
            #expect(next(9_000, 1_100) == 1_250)
            #expect(next(11_000, 20, busy: true) == 1_000)
            cadence.resetRound()
            #expect(next(20_000, 30) == 1_000)
            #expect(next(21_000, 30) == 1_000)
            #expect(next(22_000, 30) == target)
            loop.notifyChange()
            #expect(next(23_000, 40) == 1_000)
        }
    }

    @Test func turningOffDiagnosticsDoesNotResetTheLiveSchedule() throws {
        let fixture = try ClientLogFixture(enabled: true)
        let network = RoomNetwork(NetworkDiagnostics(fixture.log))
        let t = Instant.now
        let loop = PermitLoop(continuous: false, peers: 1, cadence: network.cadence)
        for i in 0..<7 {
            if i == 5 { fixture.log.setEnabled(false) }
            network.preparation(wait: .milliseconds(1))
            loop.begin(at: t + .milliseconds(i * 500))
            loop.complete(start: t + .milliseconds(i * 500), done: t + .milliseconds(i * 500 + 30),
                          success: true, evidence: nil)
        }
        #expect(loop.next == t + .seconds(4))
        network.retirePermit()
        let renewal = PermitLoop(continuous: false, peers: 1, cadence: network.cadence)
        renewal.begin(at: t + .seconds(4))
        renewal.complete(start: t + .seconds(4), done: t + .milliseconds(4_090), success: true,
                         evidence: t + .milliseconds(4_700))
        #expect(renewal.next == t + .milliseconds(4_400))
    }

    #if !SWIFT_PACKAGE
    @Test func voiceDisconnectsNeedPositiveNetworkEvidence() {
        for type: LiveKitErrorType in [.network, .serverPingTimedOut, .timedOut] {
            #expect(LiveKitCallMedia.isNetworkDisconnect(LiveKitError(type)))
        }
        #expect(LiveKitCallMedia.isNetworkDisconnect(LiveKitError(.network, internalError: URLError(.networkConnectionLost))))
        #expect(!LiveKitCallMedia.isNetworkDisconnect(nil))
        for type: LiveKitErrorType in [.cancelled, .duplicateIdentity, .participantRemoved, .roomDeleted,
                                       .insufficientPermissions, .validation, .unknown, .stateMismatch, .joinFailure] {
            #expect(!LiveKitCallMedia.isNetworkDisconnect(LiveKitError(type)))
        }
        for cause: any Error in [URLError(.serverCertificateUntrusted), URLError(.cancelled), ClientFailure(.denied)] {
            #expect(!LiveKitCallMedia.isNetworkDisconnect(LiveKitError(.network, internalError: cause)))
        }
    }
    #endif

    @Test func automaticReturnIsAnAllowlistOfRoomFailures() {
        typealias Loss = RecoverableRoomLoss
        #expect(Loss.isNetworkError(POSIXError(.ENOTCONN)))
        #expect(Loss.isNetworkError(URLError(.networkConnectionLost)))
        #expect(!Loss.isNetworkError(CancellationError()))
        #expect(!Loss.isNetworkError(URLError(.cancelled)))
        #expect(!Loss.isNetworkError(URLError(.serverCertificateUntrusted)))
        #expect(!Loss.isNetworkError(ClientFailure(.httpFailure, httpStatus: 503)))
        #expect(Loss.classify(.leaseExpired, .init(.groupLeaseExpired)) == .lease)
        #expect(Loss.classify(.tunnel, .init(.networkUnavailable)) == .tunnel)
        #expect(Loss.classify(.signal, .init(.voiceDisconnected), signalLost: true) == .signal)
        #expect(Loss.classify(.heartbeat, .init(.networkTimeout)) == .transport)
        #expect(Loss.classify(.roomStream, .init(.networkFailure)) == .transport)
        #expect(Loss.classify(.signal, .init(.voiceDisconnected)) == nil)
        #expect(Loss.classify(.roomStream, .init(.groupUnavailable)) == nil)
        #expect(Loss.classify(.roundExpired, .init(.groupLeaseExpired)) == nil)
        #expect(Loss.classify(.user, nil) == nil)
        let denied: [ClientErrorCode] = [.denied, .loginExpired, .authorizationStale, .invalidMediaLease,
            .identityChanged, .identityBlacklisted, .identityExpired, .invalidResponse, .groupStateChanged,
            .maintenance, .roomFull, .tunnelBusy, .v6Verification, .audioTakenOver, .joinEnded]
        for source: RoomEndSource in [.signal, .tunnel, .heartbeat, .permit, .roomStream, .leaseExpired] {
            for code in denied { #expect(Loss.classify(source, .init(code), signalLost: true) == nil) }
            for status in [400, 403, 409, 429, 500, 503] {
                #expect(Loss.classify(source, .init(.networkFailure, httpStatus: status)) == nil)
            }
        }
        for source: RoomEndSource in [.user, .system, .authorization, .denied, .roundExpired,
                                      .removal, .protocolFailure, .backlog, .unknown] {
            #expect(Loss.classify(source, .init(.networkFailure)) == nil)
        }
    }

    @Test func rejoinBudgetSurvivesNewReservationsAndAnAbsentReceiptIsInsufficient() async throws {
        let site = try ServerConnection(invite: v6Invite())
        let core = try v6Core(), local = try v6Device(core)
        let owner = try TrustedDevice(local.bundle, core.verify(local.bundle))
        let room = try LobbyRoom(.map(lobbyRoomFields(admitted: 1, waiting: 0, mine: true)))
        let hardware = TestAudioHardware()
        let audio = CallAudioController(hardware: hardware)
        let visit = RoomVisit(site: site, owner: owner, room: room, password: "One visit", audio: audio) {
            preconditionFailure("A reservation must not construct media before preflight succeeds")
        }
        let api = try APIClient(testSite: site) { path, body, _ in
            #expect(path == "/room/leave")
            let entry = try body.field("entry_id")
            return (200, .map(["released": .text(entry == .text(String(repeating: "01", count: 32)) ? "absent" : "admission"),
                               "entry_id": entry]))
        }
        defer { api.close() }
        func release(_ id: UInt8) async throws -> RoomWithdrawal {
            _ = try await api.withdraw(.init(roomID: room.id, entry: Data(repeating: id, count: 32))).value
            return try #require(api.withdrawal)
        }
        let start = Instant.now
        let plan = try await RoomRejoin(visit: visit, cause: .signal, prior: release(1), open: true, now: start)
        #expect(throws: ClientFailure(.groupStateChanged)) { try plan.checkRelease(on: api) }
        #expect(plan.openMicrophone && visit.password == "One visit" && visit.matches(room))
        var changed = lobbyRoomFields(admitted: 1, waiting: 0, mine: true)
        changed["password_required"] = .bool(false)
        #expect(try !visit.matches(LobbyRoom(.map(changed))))
        for i in 1...3 {
            plan.lost(try await release(UInt8(i + 1)), admitted: true)
            try plan.checkRelease(on: api)
            try plan.begin(at: start + .seconds(i))
            #expect(plan.attempts == i && plan.entries.count == i + 1)
        }
        #expect(throws: ClientFailure(.networkTimeout)) { try plan.begin(at: start + .seconds(6)) }
        #expect(throws: ClientFailure(.networkTimeout)) { try plan.delay(at: start + .seconds(6)) }
        hardware.onEvent?(.system(.routeChanged))
        #expect(plan.openMicrophone && !plan.interrupted)
        hardware.onEvent?(.system(.inputLost))
        #expect(!plan.openMicrophone && !plan.interrupted)
        hardware.onEvent?(.system(.takenOverByAnotherApp))
        #expect(plan.interrupted)
        plan.mute()
        #expect(!plan.openMicrophone)
        let fresh = RoomRejoin(visit: visit, cause: .lease, prior: plan.prior, open: false, now: start)
        #expect(fresh.attempts == 0 && !fresh.openMicrophone)
        #expect(throws: ClientFailure(.networkTimeout)) { try fresh.begin(at: fresh.deadline) }
    }

    @Test func rejoinLogIncludesOnlyTheReasonAttemptAndLoginChange() async throws {
        let fixture = try ClientLogFixture(enabled: true)
        let details = RoomRejoinDetails(cause: .lease, attempt: 2, loginRestored: false)
        let span = fixture.log.begin(.room, "rejoin", details: .rejoin(details))
        fixture.log.finish(span, .room, "rejoin")
        let rows = try fixture.rows(await fixture.log.export(), "SELECT outcome,details FROM room WHERE event='rejoin' ORDER BY seq")
        try #require(rows.map { $0[0] } == ["started", "succeeded"])
        let json = try #require(JSONSerialization.jsonObject(with: Data(rows[0][1].utf8)) as? [String: Any])
        #expect(Set(json.keys) == ["cause", "attempt", "loginRestored"])
        #expect(json["cause"] as? String == "lease")
        #expect(json["attempt"] as? Int == 2)
        #expect(json["loginRestored"] as? Bool == false)
    }

    @Test func diagnosticsRetainFirstCauseAndRespectRecordingGenerations() async throws {
        let fixture = try ClientLogFixture(enabled: true)
        let log = fixture.log, diagnostics = NetworkDiagnostics(fixture.log), now = Instant.now
        let old = ControlRequest(.permit, start: now, log: log)
        diagnostics.finish(old, now: now + .milliseconds(40))
        log.setEnabled(false)
        log.setEnabled(true)
        diagnostics.finish(old, error: CancellationError(), now: now + .seconds(8))
        let network = RoomNetwork(diagnostics)
        let sample = ControlRequest(.permit, start: now, previous: now + .seconds(1), log: log)
        sample.timing.shadowAdvanceMS = 200
        sample.timing.scheduledAdvanceMS = 150
        network.begin(sample)
        network.finish(sample, at: now + .milliseconds(40))
        let slow = ControlRequest(.permit, start: now, previous: now + .seconds(1), log: log)
        slow.waitingSince = now + .milliseconds(2)
        slow.timing.writerMS = 5
        slow.admitted(used: 30, queued: 0, at: now + .milliseconds(4))
        network.begin(slow)
        network.end(.leaseExpired, failure: .init(.groupLeaseExpired), lease: now + .seconds(1),
                    hard: now + .seconds(10), at: now + .seconds(1))
        network.end(.signal, failure: .init(.voiceDisconnected), lease: nil, hard: nil)
        #expect(network.firstEnd == .leaseExpired)
        let rows = try fixture.rows(await log.export(), "SELECT event, details FROM room ORDER BY seq")
        #expect(rows.map { $0[0] } == ["ended", "control", "controlSummary"])
        let details = try rows.map { try #require(JSONSerialization.jsonObject(with: Data($0[1].utf8)) as? [String: Any]) }
        try #require(details.count == 3)
        #expect(details[0]["source"] as? String == "leaseExpired")
        #expect(details[0]["permitAgeMS"] as? Int == 1000)
        #expect(details[1]["writtenMS"] == nil)
        #expect(details[1]["writerMS"] as? Int == 5)
        #expect(details[1]["queueMS"] as? Int == 2)
        #expect(details[2]["count"] as? Int == 1)
        #expect(details[2]["shadowEarlier"] as? Int == 1)
        #expect(details[2]["maxShadowAdvanceMS"] as? Int == 200)
        #expect(details[2]["scheduledEarlier"] as? Int == 1)
        #expect(details[2]["maxScheduledAdvanceMS"] as? Int == 150)
    }

    @Test func expiryWhileQueuedDoesNotInventAnAdmissionOrAWrite() async throws {
        let fixture = try ClientLogFixture(enabled: true)
        let diagnostics = NetworkDiagnostics(fixture.log), now = Instant.now
        let sample = ControlRequest(.heartbeat, start: now, log: fixture.log)
        sample.waitingSince = now + .milliseconds(1)
        diagnostics.finish(sample, error: URLError(.timedOut), now: now + .milliseconds(125))
        let rows = try fixture.rows(await fixture.log.export(), "SELECT details FROM room WHERE event='control'")
        let raw = try #require(rows.first?.first)
        let row = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        #expect(row["queueMS"] as? Int == 124 && row["totalMS"] as? Int == 125)
        #expect(row["admittedMS"] == nil && row["writerMS"] == nil && row["writtenMS"] == nil)
    }

    @Test func mediaPressureUsesRecentDeltasOnlyOnTheSameLiveTrack() {
        let now = Instant.now
        let first = CallTrackDiagnostic(id: "a", entryID: "b", muted: false, subscribed: true, playable: true,
                                        quality: .good, packetsReceived: 300, packetsLost: 100)
        var next = first
        next.packetsReceived = 338
        next.packetsLost = 102
        let initial = CallReceptionSample(round: "a", tracks: [first], sampledAt: now)
        let sample = CallReceptionSample(round: "a", tracks: [next], sampledAt: now + .seconds(1))
        let reception = CallReception()
        reception.record(initial)
        #expect(reception.attachmentPolicy(phase: .active, at: now) == .normal)
        reception.record(sample)
        #expect(reception.attachmentPolicy(phase: .active, at: sample.sampledAt) == .limited)
        #expect(reception.attachmentPolicy(phase: .active, at: sample.expiresAt) == .normal)
        #expect(!sample.hasRecentLoss(since: .init(round: "b", tracks: [first], sampledAt: now)))
        #expect(!sample.hasRecentLoss(since: .init(round: "a", tracks: [first], sampledAt: now - .seconds(2))))
        next.muted = true
        #expect(!CallReceptionSample(round: "a", tracks: [next], sampledAt: now + .seconds(1)).hasRecentLoss(since: initial))
        next.muted = false
        next.packetsLost = 0
        #expect(!CallReceptionSample(round: "a", tracks: [next], sampledAt: now + .seconds(1)).hasRecentLoss(since: initial))
    }

    #if SWIFT_PACKAGE
    @Test func sharedTimingCasesMatchBaselineAndBothAppleSchedules() throws {
        struct SuiteData: Decodable {
            struct Row: Decodable {
                struct Result: Decodable {
                    var planMs: Int, marginMs: Int
                    var outcome: String
                }
                var id: String, historyMs: [Int], existingDueMs: Int?, nextCostMs: Int, oldDeadlineMs: Int
                var beginsInWindow: Int, cooldown: Bool, expected: [String: Result]
                var heartbeatPending: Bool?
            }
            var timingCases: [Row]
        }
        let root = (0..<4).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let file = root.appending(path: "docs/weak-network/Chirp-V6-Network-Cases.json")
        let rows = try JSONDecoder().decode(SuiteData.self, from: Data(contentsOf: file)).timingCases
        try #require(rows.count >= 27)
        for row in rows {
            let loop = PermitLoop(continuous: false, peers: 2)
            let comparison = PermitCadence(.shadowA)
            let start = Instant.now
            let last = try #require(row.historyMs.last)
            let done = start + .milliseconds(last)
            if row.cooldown { comparison.failed(busy: true, at: start - .seconds(6)) }
            for ms in row.historyMs.dropLast() {
                _ = comparison.next(start: start - .seconds(2), done: start - .seconds(2) + .milliseconds(ms), planned: start)
            }
            for _ in 0..<row.beginsInWindow { comparison.start(start) }
            loop.begin(at: start)
            let evidence = row.existingDueMs.map { start + .milliseconds($0 + 300) }
            let original = loop.complete(start: start, done: done, success: true, evidence: evidence)
            let shadow = comparison.next(start: start, done: done, planned: original)
            // B, C and W stay entirely in the test target. Cross-check their
            // budgets against the same actual Apple plan used by A.
            let baseline = milliseconds(start.duration(to: original))
            let recent = row.historyMs.suffix(4)
            let slow = recent.contains { $0 >= 500 } || recent.filter { $0 >= 250 }.count >= 2
            let remaining = row.oldDeadlineMs - last
            let soloGap = row.heartbeatPending == true && last >= 750 && remaining > 1250 ? 50 : 0
            let multiGap = remaining <= max(300, last + 50) ? 0 : 50
            func earlier(_ interval: Int, _ gap: Int, solo: Bool = false) -> Int {
                guard !row.cooldown, solo || row.beginsInWindow < 7 else { return baseline }
                return min(baseline, max(interval, last + gap))
            }
            for platform in [PermitCadence.Target.iOS, .macOS] {
                let live = PermitCadence(platform)
                if row.cooldown { live.failed(busy: true, at: start - .seconds(6)) }
                for ms in row.historyMs.dropLast() {
                    _ = live.next(start: start - .seconds(2), done: start - .seconds(2) + .milliseconds(ms), planned: start)
                }
                for _ in 1..<max(1, row.beginsInWindow) { live.start(start) }
                let production = PermitLoop(continuous: false, peers: 2, cadence: live)
                production.begin(at: start)
                production.complete(start: start, done: done, success: true, evidence: evidence)
                let expected = earlier(platform == .iOS && !slow ? 850 : 800, 150)
                #expect(milliseconds(start.duration(to: production.next)) == expected, "\(row.id) \(platform)")
            }
            let plans = ["baseline": baseline, "A": milliseconds(start.duration(to: shadow)),
                         "B": slow ? earlier(800, last > 650 ? 50 : 150) : baseline,
                         "C": earlier(800, 150), "W_solo": earlier(500, soloGap, solo: true),
                         "W_multi": earlier(750, multiGap)]
            for (name, ms) in plans {
                let expected = try #require(row.expected[name])
                let margin = row.oldDeadlineMs - ms - row.nextCostMs
                let outcome = ms >= row.oldDeadlineMs ? "stop_before_send" : (margin > 0 ? "in_time" : "miss")
                #expect(ms == expected.planMs, "\(row.id) \(name)")
                #expect(margin == expected.marginMs, "\(row.id) \(name)")
                #expect(outcome == expected.outcome, "\(row.id) \(name)")
            }
        }
    }
    #endif
}
