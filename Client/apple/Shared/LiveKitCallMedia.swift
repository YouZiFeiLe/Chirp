import AVFoundation
import Foundation
import LiveKit
import ChirpMLS

/// One adapter owns one Room, its audio lifetime and all native key providers.
@MainActor
final class LiveKitCallMedia: NSObject, CallMedia, RoomDelegate {
    private nonisolated static let listeningAttribute = "chirp.listening"
    private let room: Room
    private let event: @MainActor (CallMediaEvent) -> Void
    private var preset: AudioPreset
    private var closed = false
    private var mediaReady = false
    private var keyLifetime: UInt64 = 0
    var supportsSmoothRotation: Bool { true }
    private var changingMembership = false
    private var identities = Set<String>()
    private var gate = CallMediaGate()
    private var contentGate = MediaContentGate()
    private var pendingProvider: BaseKeyProvider?
    private var stagedDeadline: ContinuousClock.Instant?
    private var microphoneRequested = false
    private var monitor: Task<Void, Never>?
    private var stopping: Task<Void, Never>?
    private var playback: RoomAudioPlayback?
    private var outputDeviceID: String?
    private var captureProcessor: CaptureAudioProcessor?
    private var voiceActivation = VoiceActivationControl()
    private var changingAudio = false
    private var audioSuspended = false
    private var listening = true
    private var needsListeningUpdate = true
    private var listeningUpdate: Task<Void, Never>?
    private var volumes: [String: Double] = [:]
    private var mixing: Task<Void, Never>?
    private var encryption: [String: (state: CallTrackEncryption, lastSuccess: ContinuousClock.Instant?)] = [:]
    private var failedSubscriptions = Set<String>()

    var isConnected: Bool { !closed && room.connectionState == .connected }
    var hasMicrophone: Bool {
        room.localParticipant.trackPublications.values.contains { $0.source == .microphone }
    }

    func setVoiceActivation(_ control: VoiceActivationControl) { voiceActivation = control }

    init(preset: AudioPreset, event: @escaping @MainActor (CallMediaEvent) -> Void) {
        self.preset = preset; self.event = event
        room = Room(roomOptions: RoomOptions(defaultAudioCaptureOptions: preset.captureOptions,
            encryptionOptions: EncryptionOptions(keyProvider: Self.emptyKeyProvider(contentGate)), reportRemoteTrackStatistics: true))
        super.init()
        room.add(delegate: self)
    }

    func connect(url: URL, token: String) async throws {
        try check()
        configureCaptureProcessing(preset)
        if !audioSuspended {
            #if os(iOS)
            do { try startPlaybackIfNeeded() }
            catch {
                emit(.audioSystem(Self.audioInterruption(for: error) ?? .interrupted))
                try check()
            }
            #else
            try startPlaybackIfNeeded()
            #endif
        }
        do {
            try await room.connect(url: url.absoluteString, token: token,
                connectOptions: ConnectOptions(autoSubscribe: false, enableMicrophone: false))
            try check()
            startMonitor()
        } catch {
            await room.disconnect()
            CaptureAudioProcessor.remove(captureProcessor); captureProcessor = nil
            self.playback?.stop(); self.playback = nil
            throw error
        }
    }

    func authorizeMedia(until deadline: ContinuousClock.Instant?, voiceKeyIndex: Int32?) -> Bool {
        if deadline == nil { suspendSending(); return true }
        guard contentGate.authorize(until: deadline) else {
            suspendSending(); return false
        }
        if let voiceKeyIndex {
            (pendingProvider ?? room.e2eeManager?.keyProvider)?.chirpAuthorizeVoiceKeyIndex(voiceKeyIndex)
        }
        return true
    }

    func invalidate() {
        collectVoiceTiming()
        keyLifetime &+= 1
        contentGate.revoke()
        pendingProvider = nil
        closed = true; mediaReady = false; identities = []
        captureProcessor?.resetGate()
        gate.revoke(); monitor?.cancel(); monitor = nil
        playback?.suspend()
        listeningUpdate?.cancel()
        mixing?.cancel(); encryption = [:]; failedSubscriptions = []
    }

    func suspendSending() {
        mediaReady = false
        contentGate.revoke()
        gate.revoke()
        revokeMicrophone()
    }

    func stop() async {
        if let stopping { await stopping.value; return }
        invalidate()
        let task = Task { @MainActor [self] in
            if let manager = room.e2eeManager { await manager.chirpReplaceKeyProvider(Self.emptyKeyProvider(contentGate)) }
            await mixing?.value
            _ = try? await room.localParticipant.setMicrophone(enabled: false)
            await room.disconnect()
            CaptureAudioProcessor.remove(captureProcessor); captureProcessor = nil
            playback?.stop(); playback = nil
            room.remove(delegate: self)
        }
        stopping = task
        await task.value
    }

    func pause() async throws {
        try check()
        keyLifetime &+= 1
        suspendSending()
        pendingProvider = nil; stagedDeadline = nil
        // Retire cryptographic sending before any device/signaling operation
        // that can fail or wait. Muting alone cannot be the security boundary.
        guard let manager = room.e2eeManager else {
            // Cleanup can pause an adapter before it has connected. There are
            // no transport keys to retire until LiveKit creates a connection.
            guard room.connectionState == .disconnected, !hasMicrophone else { throw ClientFailure(.secureConnectionNotReady) }
            return
        }
        collectVoiceTiming()
        await manager.chirpReplaceKeyProvider(Self.emptyKeyProvider(contentGate))
        try check()
        try await releaseMicrophone()
    }

    func installKeys(_ native: MLSClient, members: [MLSPeer]) async throws {
        try await installKeys(native, members: members, firstSlot: 0)
    }
    func installKeys(_ native: MLSClient, members: [MLSPeer], firstSlot: Int32) async throws {
        try check()
        keyLifetime &+= 1
        let lifetime = keyLifetime
        contentGate.revoke()
        pendingProvider = nil
        encryption = [:]
        let started = ContinuousClock.now
        let hardDeadline = started.advanced(by: .milliseconds(try await native.keyLifetimeMilliseconds()))
        // Old capture callbacks and their DSP history remain bound to the revoked gate.
        let nextGate = MediaContentGate()
        let provider = Self.emptyKeyProvider(nextGate)
        provider.setCurrentKeyIndex(firstSlot)
        defer { if pendingProvider !== provider { provider.chirpRetireKeys() } }
        for member in members {
            var key = try await native.senderKey(for: member.identity)
            defer { key.resetBytes(in: 0..<key.count) }
            try check()
            guard keyLifetime == lifetime else { throw CancellationError() }
            provider.setKey(keyData: key, participantId: member.identity, index: firstSlot)
        }
        guard room.e2eeManager != nil, hardDeadline > .now else { throw ClientFailure(.secureConnectionNotReady) }
        // The SDK retains existing subscriptions through rekey. Keep the new
        // provider off their receivers until the first verified lease arrives.
        pendingProvider = provider
        contentGate = nextGate
        gate.revoke(); gate = CallMediaGate()
        identities = Set(members.map(\.identity))
        contentGate.install(keyDeadline: hardDeadline) { provider.chirpRetireKeys() }
    }

    func activate(authorized: @escaping @MainActor () -> Bool) async throws {
        try check()
        let lifetime = keyLifetime
        guard authorized(), contentGate.permitsReceiving(), isConnected, !audioSuspended,
              let manager = room.e2eeManager else { throw CancellationError() }
        if let provider = pendingProvider {
            collectVoiceTiming()
            await manager.chirpReplaceKeyProvider(provider)
            guard !closed, !Task.isCancelled, lifetime == keyLifetime, pendingProvider === provider, authorized(),
                  contentGate.permitsReceiving() else { provider.chirpRetireKeys(); throw CancellationError() }
            pendingProvider = nil
        }
        mediaReady = true
        for participant in room.remoteParticipants.values {
            for publication in participant.trackPublications.values {
                if let publication = publication as? RemoteTrackPublication { try await subscribe(publication, from: participant) }
            }
        }
        try check()
        guard authorized() else { throw CancellationError() }
        for publication in room.localParticipant.trackPublications.values where publication.kind == .audio {
            guard publication.encryptionType == .gcm else { throw ClientFailure(.localTrackUnencrypted) }
        }
        publishParticipants()
    }

    func prepareKeys(_ native: MLSClient, members: [MLSPeer], index: Int32) async throws {
        try check()
        guard mediaReady, let manager = room.e2eeManager, Set(members.map(\.identity)) == identities else { throw CancellationError() }
        let lifetime = keyLifetime, provider = manager.keyProvider
        let started = ContinuousClock.now
        let deadline = started.advanced(by: .milliseconds(try await native.keyLifetimeMilliseconds(staged: true)))
        var keys: [String: Data] = [:]
        defer { for identity in Array(keys.keys) { keys[identity]?.resetBytes(in: 0..<32) } }
        for member in members { keys[member.identity] = try await native.senderKey(for: member.identity, staged: true) }
        try check()
        guard mediaReady, keyLifetime == lifetime, manager.chirpStageKeys(keys, index: index, using: provider) else { throw CancellationError() }
        stagedDeadline = deadline
    }

    func switchKeys(index: Int32) async throws {
        try check()
        guard mediaReady, let manager = room.e2eeManager else { throw CancellationError() }
        let lifetime = keyLifetime, provider = manager.keyProvider
        let previousIndex = provider.getCurrentKeyIndex()
        let receiveDeadline = min(contentGate.leaseDeadline ?? .now, ContinuousClock.now.advanced(by: .seconds(1)))
        // Close queued data authorization before the RTC executor changes the
        // shared provider's sending index. Capture/playout do not use this gate.
        gate.revoke()
        guard await manager.chirpActivateKeyIndex(index, using: provider) else { throw CancellationError() }
        try check()
        guard mediaReady, keyLifetime == lifetime else { throw CancellationError() }
        // Queued data messages retain the old gate and cannot silently migrate
        // across the cutover. RTP cryptors and microphone state remain intact.
        provider.chirpExpireKeyIndex(previousIndex, at: receiveDeadline)
        gate = CallMediaGate()
        guard let stagedDeadline, stagedDeadline > .now else { throw V5IdentityError.expired }
        contentGate.install(keyDeadline: stagedDeadline) { provider.chirpRetireKeys() }
        contentGate.microphone(microphoneRequested)
        self.stagedDeadline = nil
    }

    func handoff(_ native: MLSClient, state: GroupSnapshot, deadline: ContinuousClock.Instant, authorized: @escaping @MainActor () -> Bool) async throws {
        try check()
        let next = Set(state.members.map(\.identity)), additional = next.subtracting(identities)
        guard !changingMembership, !changingAudio, isConnected, identities.isSubset(of: next), additional.count == 1, let entrant = additional.first,
              let manager = room.e2eeManager, mediaReady, authorized(), let oldLease = contentGate.leaseDeadline else { throw CancellationError() }
        let provider = manager.keyProvider, previous = provider.getCurrentKeyIndex(), index = state.slot(for: 0)
        guard index == (previous ^ 1) else { throw ClientFailure(.groupConfirmationMismatch) }
        changingMembership = true
        defer { changingMembership = false }
        let began = ContinuousClock.now
        let hard = began.advanced(by: .milliseconds(try await native.keyLifetimeMilliseconds()))
        var keys: [String: Data] = [:]
        defer { for id in Array(keys.keys) { keys[id]?.resetBytes(in: 0..<32) } }
        for peer in state.members { keys[peer.identity] = try await native.senderKey(for: peer.identity) }
        let publication = room.localParticipant.audioTracks.first as? LocalTrackPublication
        let track = publication?.track as? LocalAudioTrack
        let recording = microphoneRequested
        do {
            guard authorized(), contentGate.permitsReceiving() else { throw CancellationError() }
            gate.revoke(); contentGate.microphone(false)
            captureProcessor?.retire()
            if recording {
                guard track != nil, let captureProcessor else { throw CancellationError() }
                try await captureProcessor.waitForRetiredCapture(until: min(oldLease, deadline))
            }
            if let track { try await track.chirpSetMembershipEncoding(false, recording: recording) }
            guard authorized(), manager.chirpStageKeys(keys, index: index, using: provider, adding: entrant),
                  await manager.chirpActivateKeyIndex(index, using: provider, replacing: publication) else { throw CancellationError() }
            provider.chirpExpireKeyIndex(previous, at: min(oldLease, began.advanced(by: .seconds(1))))
            guard authorized(), contentGate.handoff(keyDeadline: hard, lease: deadline) else { throw CancellationError() }
            provider.chirpAuthorizeVoiceKeyIndex(index)
            configureCaptureProcessing(preset)
            if let track {
                try await track.chirpSetMembershipEncoding(true, recording: microphoneRequested && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
            }
            guard authorized(), contentGate.permitsReceiving() else { throw CancellationError() }
            identities = next; gate = CallMediaGate()
            contentGate.microphone(microphoneRequested && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
        } catch { suspendSending(); throw error }
    }

    func retireKeys(index: Int32) throws {
        try check()
        guard mediaReady, let manager = room.e2eeManager,
              manager.chirpRetireKeyIndex(index, using: manager.keyProvider) else { throw CancellationError() }
    }

    func revokeMicrophone() {
        microphoneRequested = false
        contentGate.microphone(false)
        captureProcessor?.resetGate()
    }

    func setMicrophone(enabled: Bool, authorized: @escaping @MainActor () -> Bool) async throws {
        try check()
        if !enabled {
            revokeMicrophone()
            _ = try await room.localParticipant.setMicrophone(enabled: false)
            publishParticipants()
            return
        }
        let captureGate = contentGate
        let canCapture: @MainActor () -> Bool = {
            self.mediaReady && !self.changingMembership && !self.audioSuspended && captureGate === self.contentGate
                && captureGate.permitsReceiving() && authorized()
        }
        guard canCapture() else { throw CancellationError() }
        if microphoneRequested && captureGate.permitsCapture() { return }
        do {
            try await enableMicrophone(authorized: canCapture)
        } catch {
            captureGate.microphone(false)
            guard !Task.isCancelled, canCapture() else { throw CancellationError() }
            #if os(iOS)
            if let interruption = Self.audioInterruption(for: error) {
                emit(.audioSystem(interruption))
                throw CancellationError()
            }
            #endif
            throw error
        }
    }

    private func enableMicrophone(authorized: @MainActor () -> Bool) async throws {
        changingAudio = true
        defer { changingAudio = false }
        configureCaptureProcessing(preset)
        captureProcessor?.resetGate()
        let publication: LocalTrackPublication
        if let existing = room.localParticipant.trackPublications.values.first(where: { $0.source == .microphone }) as? LocalTrackPublication {
            publication = existing
        } else {
            let track = await LocalAudioTrack.createTrack(options: preset.captureOptions)
            try check()
            guard authorized() else { throw CancellationError() }
            try await track.mute()
            try check()
            guard authorized() else { throw CancellationError() }
            publication = try await room.localParticipant.publish(audioTrack: track)
        }
        do {
            try check()
            guard publication.encryptionType == .gcm, let manager = room.e2eeManager,
                  let identity = room.localParticipant.identity,
                  await manager.chirpPrepareLocalTrack(publication, identity: identity),
                  let track = publication.track as? LocalAudioTrack else {
                throw ClientFailure(.microphoneEncryptorNotReady)
            }
            try await AudioPresetRuntime.apply(preset, to: track)
            try check()
            guard mediaReady, authorized() else { throw CancellationError() }
            try await publication.unmute()
            try check()
            guard mediaReady, authorized() else { throw CancellationError() }
            try await AudioPresetRuntime.waitUntilApplied(preset)
            try check()
            guard mediaReady, authorized() else { throw CancellationError() }
            microphoneRequested = true
            contentGate.microphone(true)
            emit(.audioStatus("已生效：\(preset.title)"))
            publishParticipants()
        } catch {
            try? await publication.mute()
            throw error
        }
    }

    func releaseMicrophone() async throws {
        try check()
        // Muting alone retains the input track. Unpublishing also stops local capture.
        if let publication = try await room.localParticipant.setMicrophone(enabled: false) {
            try await room.localParticipant.unpublish(publication: publication)
        }
        publishParticipants()
    }

    func applyAudioPreset(_ next: AudioPreset, microphoneEnabled: Bool) async throws {
        try check()
        changingAudio = true
        defer { changingAudio = false }
        if let track = room.localParticipant.trackPublications.values
            .first(where: { $0.source == .microphone })?.track as? LocalAudioTrack {
            try await AudioPresetRuntime.apply(next, to: track)
            try check()
            configureCaptureProcessing(next)
            captureProcessor?.resetGate()
            if microphoneEnabled { try await AudioPresetRuntime.waitUntilApplied(next) }
        } else {
            configureCaptureProcessing(next)
        }
        try check()
        preset = next
    }

    private func configureCaptureProcessing(_ preset: AudioPreset) {
        captureProcessor = CaptureAudioProcessor.configure(for: preset, voiceActivation: voiceActivation, reusing: captureProcessor, authorization: contentGate) { [weak self] failure in
            self?.emit(.failed(failure))
        }
    }

    func encryptedSender(deadline: ContinuousClock.Instant, loginExpiresAt: Date) throws -> any CallEncryptedSender {
        try check()
        guard mediaReady, isConnected, let manager = room.e2eeManager,
              manager.dataChannelEncryptionType == .gcm, gate.isValid else { throw ClientFailure(.chatNotReady) }
        return LiveKitEncryptedSender(room: room, provider: manager.keyProvider, gate: gate,
            deadline: deadline, loginExpiresAt: loginExpiresAt)
    }

    func suspendAudio() {
        audioSuspended = true
        microphoneRequested = false
        suspendSending()
        captureProcessor?.resetGate()
        playback?.suspend()
    }

    func resumeAudio() async throws {
        try check()
        do {
            #if os(iOS)
            guard try await AVAudioSession.sharedInstance().activate() else { throw ClientFailure(.voiceConnectionFailed) }
            try check()
            #endif
            try startPlaybackIfNeeded()
            try playback?.resume()
            audioSuspended = false
        } catch {
            #if os(iOS)
            if case .takenOverByAnotherApp = Self.audioInterruption(for: error) {
                emit(.audioSystem(.takenOverByAnotherApp))
            }
            #endif
            throw error
        }
    }

    #if os(iOS)
    static func audioInterruption(for error: Error,
                                  otherAudioHasPriority: Bool = AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint) -> CallAudioSystemEvent? {
        if (error as? ClientFailure) == ClientFailure(.audioTakenOver) { return .takenOverByAnotherApp }
        let status = error as NSError
        let underlying = status.userInfo[NSUnderlyingErrorKey] as? NSError
        for candidate in [underlying, status].compactMap({ $0 }) where candidate.domain == NSOSStatusErrorDomain {
            switch AVAudioSession.ErrorCode(rawValue: candidate.code) {
            case .insufficientPriority, .siriIsRecording: return .takenOverByAnotherApp
            case .cannotInterruptOthers: return otherAudioHasPriority ? .takenOverByAnotherApp : .interrupted
            case .cannotStartRecording, .resourceNotAvailable, .isBusy: return .interrupted
            default: break
            }
        }
        // LiveKit can report a session configuration failure without retaining the OSStatus.
        if (error as? LiveKitError)?.type == .audioSession || (error as? ClientFailure) == ClientFailure(.voiceConnectionFailed) {
            return otherAudioHasPriority ? .takenOverByAnotherApp : .interrupted
        }
        return nil
    }
    #endif

    private func startPlaybackIfNeeded() throws {
        guard playback == nil else { return }
        let playback = RoomAudioPlayback()
        try playback.setOutputDeviceID(outputDeviceID)
        try playback.start {
            let requirement = try AudioManager.shared.acquireSessionRequirement(.playbackOnly)
            return { try? requirement.release() }
        }
        self.playback = playback
    }

    func setOutputDeviceID(_ id: String?) throws {
        guard !closed else { return }
        outputDeviceID = id
        try playback?.setOutputDeviceID(id)
    }

    func setPlayback(listening: Bool, volumes: [String: Double]) {
        guard !closed else { return }
        if self.listening != listening {
            self.listening = listening
            needsListeningUpdate = true
            publishListeningIfNeeded()
        }
        self.volumes = volumes
        applyPlayback()
    }

    private func publishListeningIfNeeded() {
        guard needsListeningUpdate, listeningUpdate == nil, isConnected,
              room.localParticipant.permissions.canUpdateMetadata else { return }
        listeningUpdate = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { listeningUpdate = nil }
            // A toggle or reconnect during a send queues the latest value behind it.
            while needsListeningUpdate, isConnected, !Task.isCancelled {
                needsListeningUpdate = false
                do {
                    try await room.localParticipant.set(attributes: [Self.listeningAttribute: String(listening)])
                } catch {
                    needsListeningUpdate = true
                    return  // The room monitor retries while connected.
                }
            }
        }
    }

    private func applyPlayback() {
        guard !closed else { return }
        mixing?.cancel()
        let tracks = room.remoteParticipants.values.flatMap { participant -> [(RemoteAudioTrack, Double)] in
            guard let identity = participant.identity?.stringValue else { return [] }
            let volume = listening ? volumes[identity] ?? 1 : 0
            return participant.trackPublications.values.compactMap { publication in
                guard let track = publication.track as? RemoteAudioTrack else { return nil }
                return (track, volume)
            }
        }
        mixing = Task { @MainActor in
            guard !Task.isCancelled else { return }
            try? await CallAudioQueue.perform { for (track, volume) in tracks { track.volume = volume } }
        }
    }

    private func publishTrackDiagnostics() {
        guard !closed else { return }
        var tracks: [CallTrackDiagnostic] = []
        for participant in room.remoteParticipants.values {
            guard let identity = participant.identity?.stringValue, identities.contains(identity) else { continue }
            let quality: CallNetworkQuality
            switch participant.connectionQuality {
            case .excellent: quality = .excellent
            case .good: quality = .good
            case .poor: quality = .poor
            case .lost: quality = .lost
            default: quality = .unknown
            }
            for publication in participant.trackPublications.values where publication.source == .microphone && publication.kind == .audio {
                let id = publication.sid.stringValue, state = encryption[id]
                let stats = publication.track?.statistics, inbound = stats?.inboundRtpStream.first
                let pair = stats?.iceCandidatePair.first { $0.id == stats?.transportStats?.selectedCandidatePairId }
                tracks.append(CallTrackDiagnostic(id: id, identity: identity, muted: publication.isMuted,
                    subscribed: publication.isSubscribed, encryption: state?.state ?? .waiting, quality: quality,
                    lastDecryption: state?.lastSuccess, packetsReceived: inbound?.packetsReceived,
                    packetsLost: inbound?.packetsLost, jitterMS: inbound?.jitter.map { $0 * 1_000 },
                    roundTripMS: pair?.currentRoundTripTime.map { $0 * 1_000 }, subscriptionFailed: failedSubscriptions.contains(id)))
            }
        }
        let ids = Set(tracks.map(\.id)); encryption = encryption.filter { ids.contains($0.key) }
        failedSubscriptions.formIntersection(ids)
        emit(.trackDiagnostics(tracks))
    }

    private func check() throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
    }

    private func emit(_ value: CallMediaEvent) { if !closed { event(value) } }

    private static func emptyKeyProvider(_ gate: MediaContentGate) -> BaseKeyProvider {
        let provider = BaseKeyProvider(chirpAudioAuthorization: { [weak gate] in gate?.permitsReceiving() == true })
        _ = provider.chirpTakeVoiceDecryptionTiming(generation: ClientLog.shared.recordingGeneration)
        return provider
    }

    private func subscribe(_ publication: RemoteTrackPublication, from participant: RemoteParticipant) async throws {
        guard !closed, mediaReady, publication.kind == .audio, publication.source == .microphone,
              let identity = participant.identity, identities.contains(identity.stringValue),
              room.remoteParticipants[identity] === participant, participant.trackPublications[publication.sid] === publication else { return }
        guard publication.encryptionType == .gcm else { throw ClientFailure(.remoteTrackUnencrypted) }
        try await publication.set(subscribed: true)
    }

    private func publishParticipants() {
        guard isConnected else { return }
        let participants: [Participant] = [room.localParticipant] + Array(room.remoteParticipants.values)
        emit(.participants(participants.compactMap { participant in
            guard let identity = participant.identity?.stringValue else { return nil }
            return CallMediaParticipant(identity: identity, microphoneEnabled: participant.isMicrophoneEnabled(),
                speaking: participant.isSpeaking, listening: participant.attributes[Self.listeningAttribute].flatMap(Bool.init))
        }))
    }

    private func collectVoiceTiming() {
        let generation = ClientLog.shared.recordingGeneration
        if let sample = room.e2eeManager?.keyProvider.chirpTakeVoiceDecryptionTiming(generation: generation) {
            ClientLog.shared.record(.crypto, "voiceDecrypt", details: .decryption(frames: sample.frames,
                totalNS: sample.totalNS, maxNS: sample.maxNS), generation: generation)
        }
    }

    private func startMonitor() {
        monitor?.cancel()
        monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, !closed else { return }
                do {
                    #if os(iOS)
                    try playback?.ensurePlaying(otherAudioHasPriority: AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint)
                    #else
                    try playback?.ensurePlaying()
                    #endif
                } catch {
                    #if os(iOS)
                    emit(.audioSystem(Self.audioInterruption(for: error) ?? .interrupted))
                    if closed { return }
                    #else
                    emit(.failed(ClientFailure(.voiceDisconnected))); return
                    #endif
                }
                publishListeningIfNeeded()
                collectVoiceTiming()
                publishTrackDiagnostics()
                if !changingAudio, isConnected, mediaReady, room.localParticipant.isMicrophoneEnabled() {
                    let selected = preset
                    let observation = await AudioPresetRuntime.observation()
                    if !closed, !changingAudio, selected == preset,
                       room.localParticipant.isMicrophoneEnabled() {
                        emit(.audioStatus(observation.matches(selected) ? "已生效：\(selected.title)" : "尚未确认预设生效；可离开房间后重新加入"))
                    }
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    nonisolated func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) {
        Task { @MainActor [weak self] in
            guard let self, self.room === room, !closed else { return }
            if connectionState == .connected {
                needsListeningUpdate = true
                publishListeningIfNeeded()
                emit(.connected); publishParticipants()
            }
        }
    }
    nonisolated func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        Task { @MainActor [weak self] in self?.emit(.disconnected) }
    }
    nonisolated func room(_ room: Room, didStartReconnectWithMode reconnectMode: ReconnectMode) {
        Task { @MainActor [weak self] in
            guard let self, !closed else { return }
            mediaReady = false; gate.revoke(); contentGate.revoke(); emit(.reconnecting)
        }
    }
    nonisolated func room(_ room: Room, didCompleteReconnectWithMode reconnectMode: ReconnectMode) {
        Task { @MainActor [weak self] in self?.emit(.reconnected); self?.publishParticipants() }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didPublishTrack publication: RemoteTrackPublication) {
        Task { @MainActor [weak self] in
            guard let self, !closed else { return }
            do { try await subscribe(publication, from: participant); publishParticipants() }
            catch { emit(.failed(ClientFailure.capture(error, fallback: .voiceConnectionFailed))) }
        }
    }
    nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        Task { @MainActor [weak self] in self?.publishParticipants() }
    }
    nonisolated func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        Task { @MainActor [weak self] in self?.publishParticipants(); self?.publishTrackDiagnostics() }
    }
    nonisolated func room(_ room: Room, participant: Participant, didUpdateAttributes attributes: [String: String]) {
        guard attributes[Self.listeningAttribute] != nil else { return }
        Task { @MainActor [weak self] in self?.publishParticipants() }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnpublishTrack publication: RemoteTrackPublication) {
        Task { @MainActor [weak self] in self?.publishParticipants(); self?.publishTrackDiagnostics() }
    }
    nonisolated func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) {
        Task { @MainActor [weak self] in self?.publishParticipants() }
    }
    nonisolated func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        Task { @MainActor [weak self] in self?.publishParticipants(); self?.publishTrackDiagnostics() }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        Task { @MainActor [weak self] in
            self?.failedSubscriptions.remove(publication.sid.stringValue)
            self?.applyPlayback(); self?.publishTrackDiagnostics()
        }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didFailToSubscribeTrackWithSid trackSid: Track.Sid, error: LiveKitError) {
        Task { @MainActor [weak self] in
            self?.failedSubscriptions.insert(trackSid.stringValue)
            self?.publishTrackDiagnostics()
        }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        Task { @MainActor [weak self] in self?.publishTrackDiagnostics() }
    }
    nonisolated func room(_ room: Room, participant: Participant, didUpdateConnectionQuality quality: ConnectionQuality) {
        Task { @MainActor [weak self] in self?.publishTrackDiagnostics() }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType: EncryptionType) {
        guard topic == RoomChat.topic, data.count <= RoomChat.maxPacketBytes else { return }
        let sender = participant?.identity?.stringValue
        Task { @MainActor [weak self] in self?.emit(.data(data, sender: sender, encrypted: encryptionType == .gcm)) }
    }
    nonisolated func room(_ room: Room, trackPublication: TrackPublication, didUpdateE2EEState state: E2EEState) {
        Task { @MainActor [weak self] in
            guard let self, !closed else { return }
            let id = trackPublication.sid.stringValue
            var stateValue = encryption[id] ?? (.waiting, nil)
            switch state {
            case .ok: stateValue = (.verified, .now)
            case .new, .key_ratcheted: stateValue.state = .waiting
            case .missing_key: stateValue.state = .missingKey
            case .decryption_failed: stateValue.state = .decryptionFailed
            case .encryption_failed, .internal_error: emit(.failed(ClientFailure(.audioEncryptionFailed)))
            @unknown default: emit(.failed(ClientFailure(.audioEncryptionUnknown)))
            }
            if trackPublication is RemoteTrackPublication { encryption[id] = stateValue; publishTrackDiagnostics() }
        }
    }
}

@MainActor
private struct LiveKitEncryptedSender: CallEncryptedSender {
    let room: Room
    let provider: BaseKeyProvider
    let gate: CallMediaGate
    let deadline: ContinuousClock.Instant
    let loginExpiresAt: Date

    func send(_ data: Data, destinations: [String]) async throws {
        let gate = gate, deadline = deadline, expiry = loginExpiresAt
        try await room.localParticipant.chirpPublishEncrypted(data: data, topic: RoomChat.topic,
            destinations: destinations.map { Participant.Identity(from: $0) }, keyProvider: provider,
            authorization: { gate.isValid && deadline > .now && expiry > Date() })
    }
}

extension CallDependencies {
    static var liveKit: CallDependencies {
        liveKit(identity: DeviceIdentityStore(persistence: KeychainIdentityPersistence()))
    }

    static func liveKit(identity: DeviceIdentityStore) -> CallDependencies {
        return CallDependencies(identity: identity, supportsSmoothJoin: true, validateRoomIdentity: { login, roomID in
            let device = try identity.requireDevice()
            guard login.deviceIdentity == device else { throw V5IdentityError.wrongDevice }
            try V5RoomPolicy.mutual(origin: ServerAddress.identityOrigin(login.connection.passkeyOrigin), roomID: roomID).allows(device)
        }, prepare: {
            guard Room.chirpNoExternalICEServers, Room.chirpLocalMicrophoneIntent else { throw ClientFailure(.secureTransportMissing) }
            try Task.checkCancellation()
        }, makeAPI: { APIClient(baseURL: $0.connection.apiURL, credential: $0.credential) },
        makeMedia: { LiveKitCallMedia(preset: $0, event: $1) },
        makeGroup: { login, admission, callbacks in
            try GroupSession(login: login, admission: admission, identity: identity, callbacks: callbacks)
        }, validateAudioPreset: { try await AudioPresetRuntime.validate($0) }, makeAudio: { LiveKitAudioHardware() },
        requestMicrophoneAccess: { await MicrophoneAuthorization.request() },
        microphoneAccessGranted: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized })
    }
}

extension CallController {
    convenience init() { self.init(dependencies: .liveKit) }
}

extension ApplicationSession {
    convenience init() { self.init(dependencies: .liveKit, loginVault: KeychainLoginVault()) }
}
