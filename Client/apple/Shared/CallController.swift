import Combine
import Foundation
import ChirpMLS
#if os(iOS)
import UIKit
#endif

@MainActor
private final class ActiveCall {
    let login: ClientSession
    var committedJoin: SmoothJoinRound?
    let response: JoinResponse
    var admission: RoomAdmission { response.admission }
    var media: (any CallMedia)?
    var group: (any CallGroupCoordinating)?
    var connectTask: Task<Void, Never>?
    var microphoneTask: Task<Void, Never>?
    var microphoneRevision: UInt64 = 0
    var recoveryTask: Task<Void, Never>?
    var presetTask: Task<Void, Error>?
    var transportGeneration: UInt64 = 0
    var installedTransport: UInt64?
    var installedGroupID: String?
    var keyRevision: UInt64 = 0
    var keysReady = false
    var reconnecting = false
    var mediaInstanceID = UUID()
    var roster: [MLSPeer] = []
    var presence = RoomPresenceTracker()
    var participants: [CallMediaParticipant] = []
    var audioGeneration: UInt64 = 0
    var audioResumeTask: Task<Void, Never>?
    var decryptionIssues: [String: (since: ContinuousClock.Instant, packets: UInt64)] = [:]
    var decryptionAttempts = 0
    var lastDecryptionRecovery: ContinuousClock.Instant?
    var lastLogSample: ContinuousClock.Instant?
    var lastLogGeneration: UInt64 = 0
    var observedRemoteDecryption = false

    init(login: ClientSession, response: JoinResponse) { self.login = login; self.response = response }
}

struct NormalJoinConfirmation: Identifiable, Equatable {
    let id: UUID
    let roomName: String
}

/// App-owned coordinator. It has no dependency on LiveKit or a SwiftUI view lifetime.
@MainActor
final class CallController: ObservableObject {
    @Published private(set) var phase: CallPhase = .idle
    @Published private(set) var roomDisplayName = "公开大厅"
    @Published private(set) var preparingRoomID: String?
    @Published private(set) var preparationProgress: AdmissionProgress?
    @Published private(set) var maintenanceActive = false
    var preparationStatus: LocalizedMessage {
        switch preparationProgress {
        case let .queued(number, _): "等待加入，当前第 \(number) 位"
        case .full: "队列已满，尚未排入"
        case .preparing, .candidate("trust"), .candidate("finishing_rotation"): "正在核对入房设备"
        case .committing, .candidate("ready"): "正在确认入房"
        case .candidate: "正在协商房间密钥"
        case .fallback: "等待确认"
        case nil: "正在验证入房"
        }
    }
    @Published private var connectionStatus: LocalizedMessage = "尚未加入"
    @Published private(set) var audioInterruption: CallAudioInterruption?
    var status: LocalizedMessage { audioInterruption?.status ?? connectionStatus }
    @Published private(set) var encryptionStatus: LocalizedMessage = "尚未建立安全群组"
    @Published private(set) var members: [CallMember] = []
    @Published private(set) var errorMessage: ClientFailure?
    @Published private(set) var isMuted = true
    @Published private(set) var isChangingMicrophone = false
    @Published private(set) var audioPreset: AudioPreset
    @Published private(set) var audioProcessingStatus: LocalizedMessage = "麦克风开启后确认音频预设"
    @Published private(set) var isChangingAudioPreset = false
    @Published private(set) var isListening = true
    @Published private(set) var memberVolumes: [String: Double] = [:]
    @Published private(set) var trackDiagnostics: [CallTrackDiagnostic] = []
    private var trackSampleAt: ContinuousClock.Instant?
    @Published private(set) var roomPublicInformation: RoomPublicInformation?
    @Published private(set) var chat = RoomChat()
    private let log: ClientLog
    private var diagnostics = CallDiagnostics()
    let attachments = RoomAttachmentController()
    let audio: CallAudioController
    let voiceActivation: VoiceActivationController
    private(set) var clientSession: ClientSession?
    private let dependencies: CallDependencies
    private let directory: RoomDirectory?
    private let defaults: UserDefaults
    private var current: ActiveCall?
    var onAdmissionChange: ((RoomAdmission?) -> Void)?
    var refreshDirectory: (() -> Void)?
    @Published private var fallbackDecision: (request: NormalJoinConfirmation, decision: AsyncStream<Void>.Continuation)?
    var normalJoinConfirmation: NormalJoinConfirmation? { fallbackDecision?.request }
    var roomIdentity: RoomIdentity? {
        didSet {
            roomIdentity?.onStop = { [weak self] failure in self?.leave(); self?.errorMessage = failure }
            roomIdentity?.onSuspendSending = { [weak self] in self?.suspendForIdentityTransition(clearMicrophoneIntent: $0) }
            roomIdentity?.onChange = { [weak self] in self?.updateIdentityStatus() }
        }
    }
    private var leaving: Task<Void, Never>?
    private var cleanupID: UUID?
    private var preparation: Task<Void, Error>?
    private var preparationID: UUID?
    private var lastJoinSequence: Int64 = 0
    private var profileNames: [String: String] = [:]
    private var presetChangeID: UUID?
    private var audioPresetTask: Task<Void, Error>?
    private var chatSendTask: Task<Void, Never>?
    private var chatSendID: UUID?

    var currentRoomID: String? { current?.admission.roomID }
    var hasPendingWork: Bool { current != nil || preparationID != nil || cleanupID != nil || presetChangeID != nil || audio.hasPendingWork }
    var hasSession: Bool { current != nil }
    var isBusy: Bool { [.authorizing, .connecting, .securing, .leaving].contains(phase) }
    var isConnected: Bool { phase == .active && current.map { maySend($0) } == true }
    var canToggleMicrophone: Bool {
        guard hasSession else { return false }
        if !isMuted { return true }
        return isConnected && !isChangingMicrophone && !isChangingAudioPreset
    }
    private var canTransferAttachment: Bool { identityAllowsSending && isConnected && chat.isReady }
    var canSendAttachment: Bool { !maintenanceActive && canTransferAttachment }
    var verifiedGroupID: String? { isConnected ? current?.installedGroupID : nil }
    func diagnosticTracks(at now: ContinuousClock.Instant) -> [CallTrackDiagnostic] {
        guard verifiedGroupID != nil, let current, let trackSampleAt, now >= trackSampleAt,
              trackSampleAt.duration(to: now) < .seconds(5) else { return [] }
        return trackDiagnostics.filter { track in current.roster.contains { $0.identity == track.identity } }
    }
    var canSendChat: Bool { identityAllowsSending && isConnected && chat.canSend }
    var canChangeAudioPreset: Bool {
        !isBusy && preparingRoomID == nil && !isChangingMicrophone && !isChangingAudioPreset && !audio.hasPendingWork && (current == nil || isConnected)
    }

    init(dependencies: CallDependencies, directory: RoomDirectory? = nil, defaults: UserDefaults = .standard, log: ClientLog = .shared) {
        self.log = log
        self.dependencies = dependencies
        self.directory = directory
        self.defaults = defaults
        audioPreset = AudioPreset.load(from: defaults)
        let voiceActivation = VoiceActivationController(defaults: defaults)
        self.voiceActivation = voiceActivation
        let hardware = dependencies.makeAudio()
        hardware?.setVoiceActivation(voiceActivation.control)
        audio = CallAudioController(hardware: hardware)
        audioProcessingStatus = "已选：\(audioPreset.title)；麦克风开启后确认"
        audio.onSystemEvent = { [weak self] in self?.handleAudioEvent($0) }
        audio.onDiagnostic = { [weak self] in self?.record($0) }
        attachments.onServiceFailure = { [weak self] failure in self?.handleServiceFailure(failure) }
    }

    func resetLocalSettings() async {
        guard current == nil else { return }
        audioPreset = .defaultPreset; voiceActivation.resetLocalSettings(); await audio.resetLocalSettings()
        isMuted = true; isListening = true; memberVolumes = [:]; profileNames = [:]; errorMessage = nil; diagnostics = CallDiagnostics()
    }
    func setClientSession(_ login: ClientSession?) {
        guard clientSession?.credential != login?.credential else { return }
        // Cleanup captures the OLD server and credential before replacing the login.
        leave()
        setMaintenance(false)
        clientSession = login
        lastJoinSequence = 0
        roomDisplayName = "公开大厅"
    }

    func setMaintenance(_ active: Bool) {
        guard active != maintenanceActive else { return }
        maintenanceActive = active
        attachments.setMaintenance(active)
        // An in-flight commit may already have replaced the old entry. Resolve
        // the signed result before deciding whether to install or release it.
        if active, preparationProgress != .committing { cancelPreparation() }
    }

    private func handleServiceFailure(_ failure: ClientFailure) {
        switch ClientErrorCode(rawValue: failure.code) {
        case .maintenanceActive:
            setMaintenance(true)
            refreshDirectory?()
        case .admissionExpired:
            refreshDirectory?()
        default: break
        }
    }

    private func owns(_ call: ActiveCall) -> Bool { current === call }
    private func maySend(_ call: ActiveCall) -> Bool {
        owns(call) && identityAllowsSending && !call.reconnecting && audioInterruption == nil && call.keysReady && call.media?.isConnected == true
            && call.group?.maySend == true && call.login.expiresAt > Date()
            && call.installedTransport == call.transportGeneration && call.installedGroupID == call.group?.groupID
    }
    private func require(_ call: ActiveCall) throws {
        try Task.checkCancellation()
        guard owns(call) else { throw CancellationError() }
    }
    private func record(_ event: CallDiagnostic.Event, call: ActiveCall? = nil, failure: ClientFailure? = nil) {
        let call = call ?? current
        diagnostics.record(event, phase: phase, transport: call?.transportGeneration ?? 0, keys: call?.keyRevision ?? 0,
            failure: failure.map { ClientErrorCode(rawValue: $0.code) ?? .unknownServerError },
            audio: .init(microphoneMuted: isMuted, listening: isListening, preset: audioPreset, route: audio.devices.route), into: log)
    }
    private func transition(_ next: CallPhase, message: LocalizedMessage) {
        phase = next; connectionStatus = message
        updateAttachmentPolicy()
    }

    // Preflight rejection leaves the old call intact. The owned task also cleans
    // a committed admission if its caller disappears or cancellation arrives late.
    func startJoin(room target: RoomOverview, password: String? = nil) async throws {
        try Task.checkCancellation()
        guard !maintenanceActive else { throw ClientFailure(.maintenanceActive) }
        log.record(.room, "join", outcome: .started)
        guard roomIdentity.map({ $0.social.voiceAllowed }) ?? dependencies.authorizeIdentity() else { throw ClientFailure(.authorizationStale) }
        guard !isBusy, preparationID == nil, !isChangingAudioPreset, !isChangingMicrophone else { throw ClientFailure(.callBusy) }
        if currentRoomID == target.roomID { return }
        guard let login = clientSession, login.expiresAt > Date() else { throw APIError.unauthorized }
        let id = UUID()
        preparationID = id; preparingRoomID = target.roomID; preparationProgress = nil; errorMessage = nil
        if current == nil { transition(.authorizing, message: "正在加入房间") }
        record(.authorizationStarted)
        let task = Task { @MainActor [self] in
            try await audio.prepareForCall()
            try Task.checkCancellation()
            try await dependencies.prepare()
            try Task.checkCancellation()
            let api = dependencies.makeAPI(login)
            defer { api.close() }
            try await dependencies.validateRoomIdentity(login, target.roomID)
            let serverSequence = try await api.joinSequence(for: login)
            try Task.checkCancellation()
            guard preparationID == id, clientSession?.credential == login.credential else { throw CancellationError() }
            record(.sessionValidated)
            guard serverSequence < Int64.max, lastJoinSequence < Int64.max else { throw ClientFailure(.joinSequenceExhausted) }
            lastJoinSequence = max(serverSequence, lastJoinSequence) + 1
            let sequence = lastJoinSequence
            let (response, committed) = try await api.admit(roomID: target.roomID, sequence: sequence, login: login,
                                                            password: password, identity: roomIdentity) { progress in
                try Task.checkCancellation()
                guard preparationID == id else { throw CancellationError() }
                guard !maintenanceActive else { throw ClientFailure(.maintenanceActive) }
                guard case let .fallback(deadline, rejected) = progress else {
                    preparationProgress = progress
                    return
                }
                // The room may have changed while this request was queued.
                let latest = directory?.rooms.first { $0.roomID == target.roomID }
                let knownEmpty = directory?.isFresh == true && latest?.participants?.isEmpty == true
                guard rejected || current != nil || !knownEmpty else { return }
                let name = latest?.displayName ?? target.displayName
                let request = NormalJoinConfirmation(id: id, roomName: name.isEmpty ? target.roomID : name)
                preparationProgress = progress
                try await waitForFallbackDecision(request, until: deadline)
            }
            do {
                try response.validate(roomID: target.roomID, sequence: sequence, login: login)
                _ = try ServerAddress.validate(response.livekitURL, websocket: true)
                try Task.checkCancellation()
                guard preparationID == id, clientSession?.credential == login.credential else { throw CancellationError() }
            } catch {
                committed?.release()
                if response.matchesAdmission(roomID: target.roomID, sequence: sequence, login: login) {
                    await release(response.admission, login: login)
                }
                throw error
            }
            if current != nil { detachCurrentCall() }
            let cleanup = leaving
            let call = ActiveCall(login: login, response: response)
            call.committedJoin = committed
            current = call; isMuted = true; errorMessage = nil
            onAdmissionChange?(call.admission)
            roomIdentity?.begin(login: login, admission: response.admission)
            memberVolumes = [:]; trackDiagnostics = []
            roomDisplayName = response.displayName
            transition(.connecting, message: cleanup == nil ? "正在加入房间" : "正在离开旧房间")
            record(.admissionAccepted)
            call.connectTask = Task { @MainActor [self] in
                await cleanup?.value
                guard !Task.isCancelled, owns(call) else { return }
                await connect(call)
            }
        }
        preparation = task
        defer {
            if preparationID == id {
                preparationID = nil; preparingRoomID = nil; preparation = nil; preparationProgress = nil
                if current == nil && cleanupID == nil { transition(.idle, message: "尚未加入") }
            }
        }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            guard !Task.isCancelled, preparationID == id, clientSession?.credential == login.credential else { throw CancellationError() }
            if task.isCancelled || error is CancellationError {
                record(.authorizationCancelled)
                throw CancellationError()
            }
            record(.authorizationRejected)
            handleServiceFailure(ClientFailure.capture(error))
            throw error
        }
    }

    private func waitForFallbackDecision(_ request: NormalJoinConfirmation, until deadline: ContinuousClock.Instant) async throws {
        guard deadline > .now else { throw ClientFailure(.joinWaitExpired) }
        let (decisions, continuation) = AsyncStream<Void>.makeStream()
        fallbackDecision = (request, continuation)
        let timeout = Task {
            try await Task.sleep(until: deadline)
            continuation.finish()
        }
        defer {
            timeout.cancel()
            continuation.finish()
            if fallbackDecision?.request.id == request.id { fallbackDecision = nil }
        }
        for await _ in decisions {
            try Task.checkCancellation()
            guard deadline > .now else { throw ClientFailure(.joinWaitExpired) }
            return
        }
        try Task.checkCancellation()
        throw ClientFailure(.joinWaitExpired)
    }

    func resolveNormalJoin(_ request: NormalJoinConfirmation, join: Bool) {
        guard let pending = fallbackDecision, pending.request.id == request.id else { return }
        fallbackDecision = nil
        if join && !maintenanceActive { pending.decision.yield(()) }
        else { cancelPreparation() }
    }

    private func makeMedia(_ call: ActiveCall) throws -> any CallMedia {
        let mediaID = UUID(); call.mediaInstanceID = mediaID
        let media = try dependencies.makeMedia(audioPreset) { [weak self, weak call] event in
            guard let self, let call, call.mediaInstanceID == mediaID else { return }
            self.receive(event, from: call)
        }
        media.setVoiceActivation(voiceActivation.control)
        try media.setOutputDeviceID(audio.devices.outputID == "system" ? nil : audio.devices.outputID)
        media.setPlayback(listening: isListening, volumes: memberVolumes)
        return media
    }
    private func connect(_ call: ActiveCall) async {
        do {
            try require(call)
            try await dependencies.validateAudioPreset(audioPreset)
            try require(call)
            let media = try makeMedia(call)
            call.media = media
            if audioInterruption != nil { media.suspendAudio() }
            chat.begin(call.admission)
            let entryID = call.admission.entryID
            attachments.begin(login: call.login, admission: call.admission, authorize: { [weak self, weak call] in
                guard let self, let call else { throw CancellationError() }
                try await self.waitForAttachmentAuthorization(call)
            }, audience: { [weak self, weak call] in
                guard let self, let call, self.maySend(call), let groupID = self.chat.groupID else { throw ClientFailure(.chatNotReady) }
                return AttachmentAudience(groupID: groupID, identities: call.roster.map(\.identity))
            }, announce: { [weak self, weak call] descriptor, groupID in
                guard let self, let call, self.owns(call), self.chat.admission?.entryID == entryID else { throw CancellationError() }
                try await self.sendAttachmentDescriptor(descriptor, expectedGroupID: groupID, call: call)
            })
            var callbacks = CallGroupCallbacks(pause: { [weak self, weak call] in
                guard let self, let call else { throw CancellationError() }
                try await self.pause(call)
            }, install: { [weak self, weak call] native, members in
                guard let self, let call else { throw CancellationError() }
                try await self.install(native, members: members, call: call)
            }, ready: { [weak self, weak call] _ in
                guard let self, let call else { throw CancellationError() }
                try await self.activate(call)
            }, failed: { [weak self, weak call] failure in
                guard let self, let call else { return }
                self.fail(failure, call: call)
            })
            callbacks.authorizeMedia = { [weak self, weak call] deadline, voiceKeyIndex in
                guard let self, let call, self.owns(call) else { return false }
                guard deadline == nil || (self.audioInterruption == nil && !call.reconnecting) else { return false }
                if deadline == nil {
                    call.keysReady = false
                    call.microphoneTask?.cancel()
                }
                return call.media?.authorizeMedia(until: deadline, voiceKeyIndex: voiceKeyIndex) == true
            }
            callbacks.roomInformation = { [weak self, weak call] information in
                guard let self, let call, self.owns(call) else { return }
                if let information {
                    if let previous = self.roomPublicInformation, previous.groupID == information.groupID,
                       previous.requestStartedAt > information.requestStartedAt { return }
                    self.roomPublicInformation = information
                } else {
                    self.roomPublicInformation?.unavailable = true
                }
            }
            callbacks.approveRoster = { [weak self, weak call] peers in
                guard let self, let call, self.owns(call), let identity = self.roomIdentity else { return nil }
                call.roster = peers
                let approval = try identity.approveRoster(peers)
                self.updateMembers(call)
                return approval
            }
            callbacks.authorizationDeadline = { [weak self] in self?.roomIdentity?.sendingDeadline }
            callbacks.reconnected = { [weak self, weak call] in
                guard let self, let call, self.owns(call), let roomIdentity = self.roomIdentity else { return }
                try? roomIdentity.updateRoster(call.roster, reconnected: true)
                Task { await roomIdentity.social.refresh() }
            }
            callbacks.prepare = { [weak self, weak call] native, members, index in
                guard let self, let call else { throw CancellationError() }
                try self.require(call)
                try await call.media?.prepareKeys(native, members: members, index: index)
            }
            callbacks.switchKeys = { [weak self, weak call] index in
                guard let self, let call else { throw CancellationError() }
                try self.require(call)
                self.pauseChat()
                try await call.media?.switchKeys(index: index)
                try self.require(call)
                guard self.maySend(call) else { throw CancellationError() }
                self.chat.activate()
                call.keyRevision &+= 1; self.record(.keysInstalled)
            }
            callbacks.retireKeys = { [weak self, weak call] index in
                guard let self, let call else { throw CancellationError() }
                try self.require(call)
                try call.media?.retireKeys(index: index)
            }
            if let identity = roomIdentity {
                callbacks.smoothJoin = SmoothJoinCallbacks(social: identity.social, committed: call.committedJoin, adopt: { [weak self, weak call] state, round in
                    guard let self, let call else { throw CancellationError() }
                    try self.require(call)
                    try identity.updateRoster(state.members, smoothJoin: round)
                }, handoff: { [weak self, weak call] native, state, deadline, valid in
                    guard let self, let call, let media = call.media else { throw CancellationError() }
                    try self.require(call)
                    self.pauseChat()
                    self.checkRecordingPermission(call)
                    let transport = call.transportGeneration
                    try await media.handoff(native, state: state, deadline: deadline) {
                        self.owns(call) && call.transportGeneration == transport && !call.reconnecting
                            && self.audioInterruption == nil && media.isConnected && valid()
                    }
                }, didHandoff: { [weak self, weak call] state in
                    guard let self, let call, self.owns(call) else { return }
                    self.trackSampleAt = nil
                    call.installedGroupID = state.groupID; call.installedTransport = call.transportGeneration
                    call.keyRevision &+= 1; call.roster = state.members; call.decryptionIssues = [:]
                    self.chat.install(groupID: state.groupID, members: state.members)
                    self.chat.updateDisplayNames(self.profileNames); self.chat.activate(); self.updateMembers(call)
                    let sounds = call.presence.confirm(Set(state.members.map(\.identity)), localIdentity: call.admission.identity)
                    if self.isListening { for sound in sounds { self.audio.playRoomSound(sound) } }
                    self.record(.keysInstalled)
                })
            }
            let group = try dependencies.makeGroup(call.login, call.admission, callbacks)
            async let configuration: Void = group.prepareConfiguration()
            connectionStatus = "正在建立语音连接"; encryptionStatus = "端到端加密已配置，等待音频验证"
            record(.mediaConnectStarted)
            try await media.connect(url: ServerAddress.validate(call.response.livekitURL, websocket: true), token: call.response.token)
            try require(call)
            transition(.securing, message: "正在建立安全群组")
            encryptionStatus = "安全初始化中，麦克风尚未发送"
            await configuration
            try require(call)
            call.group = group
            call.committedJoin = nil
            if call.reconnecting || audioInterruption != nil {
                try await group.suspend()
                try require(call)
            }
            record(.groupStarted)
            group.start()
        } catch {
            if owns(call) { fail(ClientFailure.capture(error, fallback: .voiceConnectionFailed), call: call) }
        }
    }

    func cancelPreparation() { preparation?.cancel() }

    func leave() { leave(releaseAdmissionImmediately: false) }

    private func leave(releaseAdmissionImmediately: Bool) {
        let pending = preparation
        preparationID = nil; preparingRoomID = nil; preparation = nil; preparationProgress = nil
        fallbackDecision?.decision.finish(); fallbackDecision = nil
        pending?.cancel()
        detachCurrentCall(authorization: pending, audioCleanup: audio.cancelTest(), releaseAdmissionImmediately: releaseAdmissionImmediately)
    }

    func shutdown() async {
        leave()
        await leaving?.value
        try? await audio.prepareForCall()
    }

    private func detachCurrentCall(authorization: Task<Void, Error>? = nil, audioCleanup: Task<Void, Never>? = nil,
                                   releaseAdmissionImmediately: Bool = false) {
        let call = current
        guard call != nil || authorization != nil || audioPresetTask != nil || audioCleanup != nil else { return }
        audio.stopRoomSounds()
        call?.committedJoin?.release(); call?.committedJoin = nil
        roomIdentity?.end()
        current = nil
        if call != nil { onAdmissionChange?(nil) }
        isMuted = true
        audioInterruption = nil
        // Revoke data queues and attachment leases before the first await.
        call?.media?.invalidate(); call?.keysReady = false; call?.group?.cancel()
        call?.connectTask?.cancel(); call?.microphoneTask?.cancel(); call?.recoveryTask?.cancel(); call?.presetTask?.cancel()
        call?.audioResumeTask?.cancel()
        let pendingPreset = audioPresetTask
        pendingPreset?.cancel(); audioPresetTask = nil
        let pendingChat = chatSendTask
        presetChangeID = nil; isChangingMicrophone = false; isChangingAudioPreset = false
        attachments.end(); pauseChat(); chat.end(); members = []
        trackDiagnostics = []; memberVolumes = [:]; roomPublicInformation = nil
        encryptionStatus = "未连接"
        audioProcessingStatus = "已选：\(audioPreset.title)；麦克风开启后确认"
        let previous = leaving, id = UUID()
        cleanupID = id
        transition(.leaving, message: "正在离开")
        record(.leaving, call: call)
        // Losing the last background audio can suspend iOS before the SDK finishes disconnecting.
        let earlyRelease: Task<Void, Never>?
        if releaseAdmissionImmediately, let call {
            earlyRelease = Task.immediate { await release(call.admission, login: call.login) }
        } else { earlyRelease = nil }
        leaving = Task { @MainActor [self] in
            await previous?.value
            await audioCleanup?.value
            await call?.media?.stop()
            _ = try? await authorization?.value
            await call?.connectTask?.value
            await call?.microphoneTask?.value
            await call?.recoveryTask?.value
            await call?.audioResumeTask?.value
            _ = try? await call?.presetTask?.value
            _ = try? await pendingPreset?.value
            await pendingChat?.value
            await call?.group?.stop()
            if let earlyRelease { await earlyRelease.value }
            else if let call { await release(call.admission, login: call.login) }
            guard cleanupID == id else { return }
            cleanupID = nil; leaving = nil
            if current == nil {
                transition(preparationID == nil ? .idle : .authorizing, message: preparationID == nil ? "已离开" : "正在加入房间")
                record(.cleanedUp, call: call)
            }
        }
    }

    private func release(_ admission: RoomAdmission, login: ClientSession) async {
        let api = dependencies.makeAPI(login)
        defer { api.close() }
        #if os(iOS)
        var backgroundTask = UIBackgroundTaskIdentifier.invalid
        func finishBackgroundTask() {
            guard backgroundTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Leave Chirp room") {
            api.close()
            finishBackgroundTask()
        }
        defer { finishBackgroundTask() }
        #endif
        // The cleanup task is independent of a cancelled UI or admission task.
        await Task.detached { try? await api.leave(admission) }.value
    }

    private func pause(_ call: ActiveCall) async throws {
        try require(call)
        let pendingMicrophone = call.microphoneTask
        pendingMicrophone?.cancel()
        call.keysReady = false; pauseChat()
        transition(phase == .securing ? .securing : .recovering, message: "正在更新安全连接")
        encryptionStatus = "正在更新群组密钥"
        updateIdentityStatus()
        try await call.media?.pause()
        await pendingMicrophone?.value
        try require(call)
    }

    private func install(_ native: MLSClient, members: [MLSPeer], call: ActiveCall) async throws {
        try require(call)
        guard let groupID = call.group?.groupID else { throw CancellationError() }
        try roomIdentity?.updateRoster(members)
        guard let media = call.media else { throw CancellationError() }
        let transport = call.transportGeneration
        guard let group = call.group else { throw ClientFailure(.secureTransportMissing) }
        try await media.installKeys(native, members: members, firstSlot: group.firstSlot)
        try require(call)
        guard call.group?.groupID == groupID, call.transportGeneration == transport else { throw CancellationError() }
        trackSampleAt = nil
        call.installedGroupID = groupID; call.installedTransport = transport; call.keyRevision &+= 1
        call.roster = members
        call.decryptionIssues = [:]
        let named = members.map { peer in
            MLSPeer(identity: peer.identity, name: displayName(peer), publicKey: peer.publicKey, keyPackage: peer.keyPackage, binding: peer.binding, offer: peer.offer, ready: peer.ready)
        }
        chat.install(groupID: groupID, members: named)
        if members.allSatisfy({ $0.binding == nil }) { chat.updateDisplayNames(profileNames) }
        updateMembers(call); record(.keysInstalled)
    }

    private func activate(_ call: ActiveCall) async throws {
        try require(call)
        guard audioInterruption == nil else { return }
        guard call.group?.maySend == true else { throw CancellationError() }
        guard let media = call.media else { throw CancellationError() }
        call.keysReady = call.installedTransport == call.transportGeneration && call.installedGroupID == call.group?.groupID
        guard call.keysReady, !call.reconnecting, media.isConnected else { return }
        record(.mediaLeaseGranted)
        try roomIdentity?.keysReady()
        let epoch = call.transportGeneration, groupID = call.group?.groupID
        let authorized: @MainActor () -> Bool = { [weak self, weak call] in
            guard let self, let call else { return false }
            return self.maySend(call) && call.transportGeneration == epoch && call.group?.groupID == groupID
        }
        do {
            try await media.activate(authorized: authorized)
            try require(call)
            guard authorized() else { throw CancellationError() }
            checkRecordingPermission(call)
            try await media.setMicrophone(enabled: !isMuted, authorized: { [weak self] in
                guard let self else { return false }
                return authorized() && !self.isMuted && self.dependencies.microphoneAccessGranted()
            })
        } catch is CancellationError {
            try require(call)
            if audioInterruption != nil { return }
            checkRecordingPermission(call)
            // Muting while the device starts is a new user intent, not a failed
            // group. The adapter has already muted the interrupted publication.
            guard authorized(), isMuted else { throw CancellationError() }
            try await media.setMicrophone(enabled: false, authorized: authorized)
        }
        try require(call)
        guard audioInterruption == nil else { return }
        guard authorized() else { throw CancellationError() }
        transition(.active, message: "已加入语音")
        encryptionStatus = "安全群组已就绪，等待音频验证"
        chat.activate(); updateMembers(call); record(.activated)
        let sounds = call.presence.confirm(Set(call.roster.map(\.identity)), localIdentity: call.admission.identity)
        if isListening { for sound in sounds { audio.playRoomSound(sound) } }
    }

    private func receive(_ event: CallMediaEvent, from call: ActiveCall) {
        guard owns(call) else { record(.staleEventIgnored); return }
        switch event {
        case .connected: record(.mediaConnected)
        case .reconnecting:
            guard !call.reconnecting else { return }
            audio.stopRoomSounds(); call.presence.resynchronize()
            call.transportGeneration &+= 1; call.reconnecting = true; call.installedTransport = nil
            call.participants = []
            updateMembers(call)
            recoverTransport(call, finished: false)
        case .reconnected:
            if let roomIdentity { try? roomIdentity.updateRoster(call.roster, reconnected: true); Task { await roomIdentity.social.refresh() } }
            guard call.reconnecting else { return }
            call.reconnecting = false
            recoverTransport(call, finished: true)
        case .disconnected: fail(ClientFailure(.voiceDisconnected), call: call)
        case let .participants(participants):
            guard !call.reconnecting else { return }
            call.participants = participants
            updateMembers(call)
        case let .data(data, sender, encrypted):
            guard isConnected, chat.groupID == call.group?.groupID else { return }
            chat.receive(data, sender: sender, encrypted: encrypted, onAttachment: { [attachments] in attachments.receive($0) })
        case let .audioSystem(event): handleAudioEvent(event)
        case let .audioStatus(message): if audioInterruption == nil && !isChangingAudioPreset && !isChangingMicrophone { audioProcessingStatus = message }
        case let .trackDiagnostics(tracks):
            let previous = trackDiagnostics
            trackDiagnostics = tracks.filter { track in call.roster.contains { $0.identity == track.identity } }
            if !call.observedRemoteDecryption, trackDiagnostics.contains(where: { $0.subscribed && $0.encryption == .verified && $0.lastDecryption != nil }) {
                call.observedRemoteDecryption = true; record(.firstRemoteDecryption)
            }
            updateAttachmentPolicy()
            let now = ContinuousClock.now
            trackSampleAt = now
            let generation = log.recordingGeneration
            if generation != 0 {
                let due = call.lastLogSample.map { $0.duration(to: now) >= .seconds(5) } ?? true
                if due || generation != call.lastLogGeneration || !previous.elementsEqual(trackDiagnostics, by: { $0.sameState(as: $1) }) {
                    call.lastLogGeneration = generation
                    call.lastLogSample = now
                    log.record(.call, "trackSample", details: .sample(diagnosticSample()), generation: generation)
                }
            }
            updateEncryptionSummary(call)
            recoverPersistentDecryptionFailure(call)
        case let .failed(failure): fail(failure, call: call)
        }
    }

    private func recoverTransport(_ call: ActiveCall, finished: Bool) {
        // Resume the group once both the network and local audio are available.
        guard audioInterruption == nil else { return }
        call.media?.suspendSending()
        call.keysReady = false; pauseChat()
        transition(.recovering, message: "正在恢复语音"); record(.recoveryStarted)
        let previous = call.recoveryTask
        call.recoveryTask = Task { @MainActor [weak self, weak call] in
            await previous?.value
            guard let self, let call, owns(call), !Task.isCancelled else { return }
            do {
                if finished {
                    guard audioInterruption == nil, !call.reconnecting else { return }
                    try await call.group?.refresh()
                } else { try await call.group?.suspend() }
            } catch {
                if !(error is CancellationError) { fail(ClientFailure(.secureConnectionRecoveryFailed), call: call) }
            }
        }
    }

    private func fail(_ failure: ClientFailure, call: ActiveCall) {
        guard owns(call) else { return }
        errorMessage = failure; record(.failed, failure: failure)
        // A failure in the old call cannot cancel a new room's password preflight.
        detachCurrentCall()
    }

    private var identityAllowsSending: Bool { roomIdentity.map { $0.social.voiceAllowed && ($0.trust == .solo || $0.trust == .trusted) } ?? dependencies.authorizeIdentity() }
    private func updateIdentityStatus() {
        guard current != nil, [.securing, .verifying, .active, .recovering].contains(phase), let roomIdentity else { return }
        if roomIdentity.trust == .pending {
            if phase != .verifying { transition(.verifying, message: "等待身份核验"); record(.verificationPending) }
            if encryptionStatus != "正在核对房间设备，语音、文字和附件均已暂停。" {
                encryptionStatus = "正在核对房间设备，语音、文字和附件均已暂停。"
            }
        } else if phase == .verifying {
            transition(.securing, message: "正在建立安全群组")
            encryptionStatus = "正在更新群组密钥"
        }
    }
    private func suspendForIdentityTransition(clearMicrophoneIntent: Bool) {
        guard let call = current else { return }
        if clearMicrophoneIntent { isMuted = true }
        call.keysReady = false
        call.microphoneTask?.cancel()
        call.media?.suspendSending()
        pauseChat()
        // A signed denial can arrive and be superseded between group watchdog ticks.
        // Include rounds that have started key agreement but do not yet have a lease.
        Task.immediate { @MainActor in
            do { try await call.group?.invalidateRosterApproval() }
            catch { if !(error is CancellationError) { fail(ClientFailure(.secureConnectionRecoveryFailed), call: call) } }
        }
    }

    private func checkRecordingPermission(_ call: ActiveCall) {
        if !isMuted && !dependencies.microphoneAccessGranted() {
            isMuted = true
            call.media?.revokeMicrophone()
            errorMessage = ClientFailure(.microphonePermissionRequired)
        }
    }

    /// Capture the action displayed by this control. A mute follows its admission across rekeys.
    var toggleMute: @MainActor () -> Void {
        guard canToggleMicrophone, let call = current else { return {} }
        let enabled = isMuted, epoch = call.transportGeneration, groupID = call.group?.groupID
        let revision = call.microphoneRevision
        return { [weak self, weak call] in
            guard let self, let call, self.owns(call) else { return }
            if enabled {
                guard self.isMuted, self.canToggleMicrophone, call.transportGeneration == epoch,
                      call.group?.groupID == groupID, call.microphoneRevision == revision else { return }
            } else if self.isMuted && !self.isChangingMicrophone { return }
            self.setMicrophone(enabled: enabled, call: call)
        }
    }

    private func setMicrophone(enabled: Bool, call: ActiveCall) {
        let epoch = call.transportGeneration, groupID = call.group?.groupID
        let previous = call.microphoneTask
        if !enabled {
            isMuted = true
            call.media?.revokeMicrophone()
            previous?.cancel()
        }
        if enabled { record(.microphoneRequested) }
        call.microphoneRevision &+= 1
        let revision = call.microphoneRevision
        isChangingMicrophone = true
        call.microphoneTask = Task { @MainActor [weak self, weak call] in
            guard let self, let call else { return }
            defer {
                if owns(call), call.microphoneRevision == revision { isChangingMicrophone = false; call.microphoneTask = nil }
            }
            do {
                await previous?.value
                try require(call)
                if enabled {
                    guard call.transportGeneration == epoch, call.group?.groupID == groupID,
                          maySend(call), isMuted else { throw CancellationError() }
                    let allowed = await dependencies.requestMicrophoneAccess()
                    try require(call)
                    guard call.transportGeneration == epoch, call.group?.groupID == groupID,
                          maySend(call), isMuted else { throw CancellationError() }
                    guard allowed, dependencies.microphoneAccessGranted() else {
                        isMuted = true
                        errorMessage = ClientFailure(.microphonePermissionRequired)
                        return
                    }
                    record(.microphonePermissionGranted)
                    isMuted = false
                    errorMessage = nil
                }
                try await call.media?.setMicrophone(enabled: enabled, authorized: { [weak self, weak call] in
                    guard let self, let call else { return false }
                    return self.maySend(call) && !self.isMuted && self.dependencies.microphoneAccessGranted()
                        && call.microphoneRevision == revision && call.transportGeneration == epoch && call.group?.groupID == groupID
                })
                try require(call)
                guard call.transportGeneration == epoch, call.group?.groupID == groupID else { return }
                audioProcessingStatus = isMuted ? "已选：\(audioPreset.title)；麦克风已静音" : "已生效：\(audioPreset.title)"
                record(.microphoneChanged)
            } catch {
                guard owns(call), !Task.isCancelled, call.microphoneRevision == revision, call.transportGeneration == epoch,
                      call.group?.groupID == groupID else { return }
                if error is CancellationError { checkRecordingPermission(call); return }
                if enabled && !maySend(call) { return }
                isMuted = true; fail(ClientFailure(.microphoneUpdateFailed), call: call)
            }
        }
    }

    func changeAudioPreset(to preset: AudioPreset) async throws {
        guard preset != audioPreset else { return }
        guard canChangeAudioPreset else { throw ClientFailure(.audioPresetBusy) }
        let id = UUID(), call = current, previous = audioPreset
        presetChangeID = id; isChangingAudioPreset = true
        let task = Task { @MainActor [self] in
            try await dependencies.validateAudioPreset(preset)
            try Task.checkCancellation()
            guard presetChangeID == id, current === call else { throw CancellationError() }
            do {
                if let media = call?.media {
                    audioProcessingStatus = "正在应用：\(preset.title)"
                    try await media.applyAudioPreset(preset, microphoneEnabled: !isMuted)
                }
                try Task.checkCancellation()
                guard presetChangeID == id, current === call else { throw CancellationError() }
                audioPreset = preset; preset.save(to: defaults)
                audioProcessingStatus = call?.media?.hasMicrophone == true && !isMuted
                    ? "已生效：\(preset.title)" : "已保存：\(preset.title)；麦克风开启后确认"
                record(.audioPresetChanged)
            } catch {
                if let call, owns(call), let media = call.media, !(error is CancellationError) {
                    do {
                        try await media.applyAudioPreset(previous, microphoneEnabled: !isMuted)
                        if owns(call) { audioProcessingStatus = "切换未成功，仍使用：\(previous.title)" }
                    } catch { fail(ClientFailure(.audioPresetRecoveryFailed), call: call) }
                }
                throw error
            }
        }
        call?.presetTask = task
        audioPresetTask = task
        defer { if presetChangeID == id { presetChangeID = nil; isChangingAudioPreset = false; call?.presetTask = nil; audioPresetTask = nil } }
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func reportJoinError(_ error: Error) {
        guard !(error is CancellationError) else { return }
        let failure = ClientFailure.capture(error, fallback: .voiceConnectionFailed)
        log.record(.room, "join", outcome: .failed, failure: failure)
        // The live banner follows the window, including its eventual release.
        if failure.code != ClientErrorCode.maintenanceActive.rawValue { errorMessage = failure }
    }
    func updateRoomNames(_ rooms: [RoomOverview]) {
        if let room = rooms.first(where: { $0.roomID == currentRoomID }) { roomDisplayName = room.displayName }
    }
    func updateProfileNames(_ names: [String: String]) {
        profileNames = names
        refreshVerifiedNames()
    }
    func refreshVerifiedNames() {
        guard let call = current else { return }
        let names = Dictionary(call.roster.map { (MemberProfile.memberID(for: $0.identity), displayName($0)) }, uniquingKeysWith: { first, _ in first })
        chat.updateDisplayNames(names)
        updateMembers(call)
    }
    private func displayName(_ peer: MLSPeer) -> String {
        if let call = current, peer.identity == call.admission.identity {
            return profileNames[call.login.member.id] ?? call.login.member.displayName
        }
        guard let binding = peer.binding else { return profileNames[MemberProfile.memberID(for: peer.identity)] ?? peer.name }
        if let friend = roomIdentity?.social.friends.first(where: { $0.accountID == MemberProfile.memberID(for: peer.identity) && $0.accountKey == binding.device.accountKey }) { return friend.name }
        // Nicknames are labels. Device trust is shown separately and never
        // inferred from a server-supplied name or avatar.
        return profileNames[MemberProfile.memberID(for: peer.identity)] ?? peer.name
    }
    private func updateMembers(_ call: ActiveCall) {
        guard owns(call) else { return }
        let updated = call.roster.map { peer in
            let participant = call.participants.first { $0.identity == peer.identity }
            let isLocal = peer.identity == call.admission.identity
            return CallMember(id: peer.identity, name: displayName(peer),
                microphoneEnabled: participant?.microphoneEnabled, speaking: participant?.speaking == true,
                listening: isLocal ? isListening : participant?.listening,
                identityVerified: isLocal || (peer.binding.map { roomIdentity?.social.trusts(accountID: MemberProfile.memberID(for: peer.identity), device: $0.device) ?? true } ?? false))
        }.sorted { $0.name < $1.name }
        if members != updated { members = updated }
    }

    func showsChat(in roomID: String) -> Bool { currentRoomID == roomID && hasSession && chat.isVisible }
    func setChatDraft(_ text: String, entryID: String?) {
        guard hasSession, let entryID else { return }; chat.setDraft(text, entryID: entryID)
    }
    func restoreFailedChat(_ id: UUID, entryID: String) {
        guard hasSession, current?.admission.entryID == entryID else { return }
        chat.restoreFailed(id, entryID: entryID)
    }
    private func updateAttachmentPolicy() {
        attachments.updatePolicy(.forCall(phase: phase, tracks: trackDiagnostics))
    }
    private func pauseChat() {
        chatSendTask?.cancel(); chatSendTask = nil; chatSendID = nil; chat.pause()
    }
    /// Returns true once the current draft is queued for sending.
    @discardableResult
    func sendChat() -> Bool {
        guard canSendChat, let call = current, let deadline = call.group?.sendingDeadline else { return false }
        do {
            guard let sender = try call.media?.encryptedSender(deadline: deadline, loginExpiresAt: call.login.expiresAt) else { return false }
            let (envelope, payload) = try chat.prepare()
            let destinations = call.roster.map(\.identity)
            chatSendID = envelope.id
            chatSendTask = Task { @MainActor [weak self, weak call] in
                var bytes = payload
                defer { bytes.resetBytes(in: 0..<bytes.count) }
                do {
                    try await sender.send(bytes, destinations: destinations)
                    guard let self, let call, owns(call), chatSendID == envelope.id else { return }
                    chat.finish(envelope.id, succeeded: maySend(call) && chat.isReady && chat.groupID == envelope.groupID)
                    chatSendID = nil; chatSendTask = nil
                } catch {
                    guard let self, let call, owns(call), chatSendID == envelope.id else { return }
                    chat.finish(envelope.id, succeeded: false); chatSendID = nil; chatSendTask = nil
                }
            }
            return true
        } catch {
            chat.preparationFailed()
            return false
        }
    }
    private func waitForAttachmentAuthorization(_ call: ActiveCall) async throws {
        while true {
            try require(call)
            guard call.login.expiresAt > Date() else { throw CancellationError() }
            if canTransferAttachment { return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    private func sendAttachmentDescriptor(_ descriptor: AttachmentDescriptor, expectedGroupID: String, call: ActiveCall) async throws {
        while chat.pendingID != nil {
            try require(call)
            guard canTransferAttachment, chat.groupID == expectedGroupID else { throw ClientFailure(.chatNotReady) }
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(call)
        guard canTransferAttachment, chat.groupID == expectedGroupID, let deadline = call.group?.sendingDeadline,
              let sender = try call.media?.encryptedSender(deadline: deadline, loginExpiresAt: call.login.expiresAt) else { throw ClientFailure(.chatNotReady) }
        let (envelope, payload) = try chat.prepareAttachment(descriptor)
        let destinations = call.roster.map(\.identity)
        var bytes = payload
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        do {
            for start in stride(from: 0, to: destinations.count, by: 8) {
                try await sender.send(bytes, destinations: Array(destinations[start..<min(start + 8, destinations.count)]))
            }
            try require(call)
            guard maySend(call), chat.isReady, chat.groupID == envelope.groupID,
                  chat.pendingID == envelope.id else { throw CancellationError() }
            chat.finish(envelope.id, succeeded: true)
        } catch {
            if owns(call) { chat.finish(envelope.id, succeeded: false) }
            throw error
        }
    }
}

extension CallController {
    var canStartMicrophoneTest: Bool {
        current == nil && preparationID == nil && cleanupID == nil && !isChangingAudioPreset && audio.isAvailable
    }
    var canResumeAudio: Bool { audioInterruption == .waitingForSystem || audioInterruption == .needsUser }

    func startMicrophoneTest(owner: UUID? = nil) async throws {
        guard canStartMicrophoneTest else { throw ClientFailure(.audioControlBusy) }
        try await audio.startTest(preset: audioPreset, owner: owner)
    }

    #if os(macOS)
    func toggleListening() {
        guard let call = current else { return }
        isListening.toggle()
        if !isListening { audio.stopRoomSounds() }
        call.media?.setPlayback(listening: isListening, volumes: memberVolumes)
        updateMembers(call)
        record(.listeningChanged)
    }
    #endif

    func canAdjustVolume(for identity: String) -> Bool {
        guard let call = current else { return false }
        return identity != call.admission.identity && call.roster.contains { $0.identity == identity }
    }

    func setMemberVolume(_ volume: Double, for identity: String) {
        guard canAdjustVolume(for: identity), volume.isFinite else { return }
        memberVolumes[identity] = min(2, max(0, volume))
        current?.media?.setPlayback(listening: isListening, volumes: memberVolumes)
    }

    func recordVolumeChange() { record(.memberVolumeChanged) }

    func audioStatus(for identity: String) -> CallMemberAudioStatus {
        guard let call = current, call.participants.contains(where: { $0.identity == identity }) else { return .noTransport }
        let tracks = trackDiagnostics.filter { $0.identity == identity }
        guard !tracks.isEmpty else { return .noTrack }
        let audible = tracks.filter { !$0.muted }
        guard !audible.isEmpty else { return .muted }
        if audible.contains(where: { $0.quality == .lost }) { return .networkProblem }
        if audible.contains(where: { $0.subscriptionFailed }) { return .subscriptionProblem }
        guard audible.allSatisfy(\.subscribed) else { return .notSubscribed }
        if audible.contains(where: { [.missingKey, .decryptionFailed, .failed].contains($0.encryption) }) { return .decryptionProblem }
        return audible.allSatisfy { $0.encryption == .verified && $0.subscribed } ? .verified : .waiting
    }

    private func updateEncryptionSummary(_ call: ActiveCall) {
        guard owns(call), call.keysReady else { return }
        let audible = trackDiagnostics.filter { !$0.muted && $0.subscribed }
        let count = audible.filter { [.missingKey, .decryptionFailed, .failed].contains($0.encryption) }.count
        if count > 0 { encryptionStatus = "有 \(count) 个音轨等待恢复解密" }
        else if !audible.isEmpty && audible.allSatisfy({ $0.encryption == .verified }) { encryptionStatus = "已验证所有活跃音轨的解密" }
        else { encryptionStatus = "等待有效的加密音频" }
    }

    private func handleAudioEvent(_ event: CallAudioSystemEvent) {
        switch event {
        case .takenOverByAnotherApp:
            guard current != nil || preparationID != nil else { return }
            let failure = ClientFailure(.audioTakenOver)
            isMuted = true
            errorMessage = failure
            record(.audioInterrupted, failure: failure)
            leave(releaseAdmissionImmediately: true)
        case .routeChanged:
            audio.stopRoomSounds()
            record(.audioRouteChanged)
            if let call = current {
                do { try call.media?.setOutputDeviceID(audio.devices.outputID == "system" ? nil : audio.devices.outputID) }
                catch { fail(ClientFailure(.audioDeviceChangeFailed), call: call); return }
            }
            if let call = current, phase == .active, audioInterruption == nil { queueAudioRecovery(call, resume: false) }
        case .interrupted, .systemSleep:
            cancelPreparation()
            guard let call = current, audioInterruption == nil || audioInterruption == .resuming else { return }
            if case .interrupted = event {
                isMuted = true
                audioProcessingStatus = "已选：\(audioPreset.title)；麦克风已静音"
            }
            let microphone = call.microphoneTask
            microphone?.cancel()
            audioInterruption = .waitingForSystem
            record(.audioInterrupted)
            audio.stopRoomSounds(); call.presence.resynchronize()
            call.media?.suspendAudio()
            call.presetTask?.cancel()
            call.audioGeneration &+= 1; call.audioResumeTask?.cancel(); call.audioResumeTask = nil
            call.keysReady = false; pauseChat()
            transition(.recovering, message: "系统音频已中断")
            let previous = call.recoveryTask
            // Retire the group's lease and any in-flight rotation in this actor turn.
            call.recoveryTask = Task.immediate { @MainActor [weak self, weak call] in
                guard let self, let call, owns(call), !Task.isCancelled else { return }
                do {
                    try await call.group?.suspend()
                    await previous?.value
                    // A publish already inside the SDK can finish after cancellation.
                    await microphone?.value
                    try require(call)
                    if case .interrupted = event { try await call.media?.releaseMicrophone() }
                } catch {
                    if !(error is CancellationError) { fail(ClientFailure(.voiceDisconnected), call: call) }
                }
            }
        case let .becameActive(otherAudioPlaying):
            if !otherAudioPlaying, audioInterruption == .waitingForSystem { resumeAudio() }
        case .resumeRecommended: resumeAudio()
        case .resumeDeclined:
            guard let call = current, audioInterruption != nil else { return }
            if audioInterruption == .resuming {
                call.audioResumeTask?.cancel()
                call.audioResumeTask = nil
                call.media?.suspendAudio()
            }
            audioInterruption = .needsUser
            record(.audioResumeDeclined)
        case .servicesReset:
            record(.audioServicesReset)
            if let call = current { fail(ClientFailure(.audioServicesReset), call: call) }
        }
    }

    func resumeAudio() {
        guard let call = current, canResumeAudio else { return }
        queueAudioRecovery(call, resume: true)
    }

    private func queueAudioRecovery(_ call: ActiveCall, resume: Bool) {
        call.media?.suspendSending()
        call.keysReady = false; pauseChat()
        transition(.recovering, message: "正在恢复音频与安全连接")
        let previous = call.recoveryTask
        let pendingPreset = call.presetTask
        pendingPreset?.cancel()
        let generation = call.audioGeneration
        if resume { audioInterruption = .resuming }
        let task = Task { @MainActor [weak self, weak call] in
            await previous?.value
            _ = try? await pendingPreset?.value
            guard let self, let call, owns(call), !Task.isCancelled else { return }
            guard call.audioGeneration == generation, resume || audioInterruption == nil else { return }
            if resume {
                do {
                    try await call.media?.resumeAudio()
                    try require(call)
                } catch {
                    guard owns(call), !Task.isCancelled, call.audioGeneration == generation else { return }
                    audioInterruption = .waitingForSystem
                    call.audioResumeTask = nil
                    return
                }
                guard call.audioGeneration == generation else { return }
                audioInterruption = nil; call.audioResumeTask = nil
                record(.audioResumed)
            }
            guard !call.reconnecting else { return }
            do {
                try await call.group?.refresh()
            } catch {
                if !(error is CancellationError) { fail(ClientFailure(.secureConnectionRecoveryFailed), call: call) }
            }
        }
        call.recoveryTask = task
        if resume { call.audioResumeTask = task }
    }

    private func recoverPersistentDecryptionFailure(_ call: ActiveCall) {
        guard isConnected else { return }
        let now = dependencies.now()
        let bad = trackDiagnostics.filter {
            !$0.muted && $0.subscribed && [.missingKey, .decryptionFailed].contains($0.encryption)
        }
        let ids = Set(bad.map(\.id))
        call.decryptionIssues = call.decryptionIssues.filter { ids.contains($0.key) }
        for track in bad {
            guard let packets = track.packetsReceived, packets > 0 else { continue }
            guard let issue = call.decryptionIssues[track.id] else {
                call.decryptionIssues[track.id] = (now, packets); continue
            }
            // Silence, no track and late old-round packets alone never trigger recovery.
            guard packets > issue.packets, issue.since.duration(to: now) >= .seconds(5) else { continue }
            if let last = call.lastDecryptionRecovery, last.duration(to: now) >= .seconds(60) { call.decryptionAttempts = 0 }
            guard call.decryptionAttempts < 2 else { fail(ClientFailure(.audioDecryptionRecoveryFailed), call: call); return }
            call.decryptionAttempts += 1; call.lastDecryptionRecovery = now; call.decryptionIssues = [:]
            record(.decryptionRecovery)
            queueAudioRecovery(call, resume: false)
            return
        }
    }

    private func diagnosticSample() -> CallDiagnosticSample {
        let now = ContinuousClock.now
        func milliseconds(_ duration: Duration) -> Int {
            let parts = duration.components
            return Int(max(0, min(86_400_000, parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000)))
        }
        let tracks = trackDiagnostics.sorted { $0.id < $1.id }.enumerated().map { index, track in
            CallDiagnosticSample.Track(number: index + 1, muted: track.muted, subscribed: track.subscribed, subscriptionFailed: track.subscriptionFailed,
                encryption: track.encryption, quality: track.quality,
                lastDecryptionEventAgeMS: track.lastDecryption.map { milliseconds($0.duration(to: now)) },
                packetsReceived: track.packetsReceived, packetsLost: track.packetsLost,
                jitterMS: CallDiagnosticSample.boundedMetric(track.jitterMS), roundTripMS: CallDiagnosticSample.boundedMetric(track.roundTripMS))
        }
        return CallDiagnosticSample(phase: phase, microphoneMuted: isMuted, listening: isListening,
            audioInterrupted: audioInterruption != nil, route: audio.devices.route, preset: audioPreset,
            mediaLeaseValid: current?.group?.maySend == true,
            mediaLeaseRemainingMS: current?.group?.sendingDeadline.map { milliseconds(now.duration(to: $0)) },
            tracks: tracks)
    }
}
