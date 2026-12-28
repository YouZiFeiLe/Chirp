import AVFoundation
import Foundation
import Synchronization
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp
@testable import LiveKit
#if os(iOS)
import SwiftUI
#endif
#endif

@Test(arguments: [false, true])
func microphoneAuthorizationReturnsTheSystemDecision(allowed: Bool) async {
    #expect(await MicrophoneAuthorization.request { $0(allowed) } == allowed)
}

@Test func cancelledMicrophoneAuthorizationNeverStartsASystemRequest() async {
    let started = Mutex(false)
    let task = Task {
        try? await Task.sleep(for: .seconds(10))
        return await MicrophoneAuthorization.request { completion in
            started.withLock { $0 = true }
            completion(true)
        }
    }
    task.cancel()
    #expect(await task.value == false)
    #expect(!started.withLock { $0 })
}

@Test func microphoneAuthorizationCancellationDoesNotWaitForALateSystemDecision() async throws {
    let pending = Mutex<(@Sendable (Bool) -> Void)?>(nil)
    let task = Task { await MicrophoneAuthorization.request { completion in pending.withLock { $0 = completion } } }
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while pending.withLock({ $0 == nil }) {
        guard ContinuousClock.now < deadline else { task.cancel(); throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(1))
    }
    task.cancel()
    // This must return before we deliver the simulated system callback.
    #expect(await task.value == false)
    let completion = try #require(pending.withLock { $0 })
    completion(true)
    completion(false) // A duplicate callback must not resume the continuation twice.
}

@Test func microphoneSampleIsBoundedDecodableAndRejectsLateFramesAfterErasure() throws {
    let sample = MicrophoneSample(), frame = Array(repeating: Float(0.25), count: 8_000)
    #expect(!sample.hasFrames)
    for _ in 0..<5 { sample.append(frame, sampleRate: 8_000) }
    #expect(sample.hasFrames)
    let data = try #require(sample.finish(includeSample: true))
    #expect(data.count == 44 + 8_000 * 2 * 3)
    let player = try AVAudioPlayer(data: data)
    #expect(abs(player.duration - 3) < 0.01)
    #expect(!sample.hasFrames)
    sample.append(frame, sampleRate: 8_000)
    #expect(sample.finish(includeSample: true) == nil)
}

@Test func testReplayUsesAppVolumeWithSaturatingPCM() throws {
    func rendered(_ percent: Int) throws -> [Int16] {
        let sample = MicrophoneSample()
        sample.append([0.5, 1, -1], sampleRate: 48_000)
        let data = try #require(sample.finish(includeSample: true, playbackPercent: percent))
        return data.dropFirst(44).withUnsafeBytes { bytes in
            (0..<3).map { bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self) }
        }
    }
    #expect(try rendered(0) == [0, 0, 0])
    #expect(try rendered(100) == [16_383, 32_767, -32_767])
    #expect(try rendered(200) == [32_766, .max, .min])
}

#if os(macOS)
@Test @MainActor func desktopVolumesAreIndependentAndRemembered() throws {
    let domain = "audio-test-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let audio = CallAudioController(hardware: nil, defaults: defaults)
    #expect(audio.inputPercent == 100 && audio.playbackPercent == 100)
    var applied = [Int]()
    audio.onPlaybackChange = { applied.append($0) }
    audio.setInputVolume(172)
    audio.setInputVolume(.infinity)
    audio.setPlaybackVolume(-2)
    audio.setPlaybackVolume(.nan)
    audio.setPlaybackVolume(0)
    #expect(audio.voiceActivation.control.inputPercent == 170 && applied == [0])
    let restored = CallAudioController(hardware: nil, defaults: defaults)
    #expect(restored.inputPercent == 170 && restored.playbackPercent == 0)
    restored.setInputVolume(0)
    restored.setPlaybackVolume(500)
    #expect(restored.voiceActivation.control.inputPercent == 0 && restored.playbackPercent == 200)
}
#endif

@Test func aSilentMicrophoneFrameStillConfirmsThatCaptureIsRunning() {
    let sample = MicrophoneSample()
    sample.append(Array(repeating: 0, count: 480), sampleRate: 48_000)
    #expect(sample.hasFrames)
    _ = sample.finish(includeSample: false)
    #expect(!sample.hasFrames)
}

@MainActor final class TestAudioHardware: CallAudioHardware {
    var onEvent: (@MainActor @Sendable (CallAudioEvent) -> Void)?
    var isTestPlaying = false
    var recording = false
    var failStop = false
    private var devices: CallAudioSnapshot
    private(set) var recordingPreset: AudioPreset?

    init(devices: CallAudioSnapshot = CallAudioSnapshot()) {
        self.devices = devices
    }

    func acquireSettingsSession() async throws -> () -> Void { {} }
    func setVoiceActivation(_ control: VoiceActivationControl) {}
    func refresh() async { onEvent?(.devices(devices)) }
    func selectInput(_ id: String) async throws { devices.inputID = id }
    func selectOutput(_ id: String) async throws { devices.outputID = id }
    func preferOutput(_ output: CallAudioOutput) async throws {
        devices.route = switch output {
        case .system: .other
        case .speaker: .speaker
        case .receiver: .receiver
        }
    }
    func startTest(preset: AudioPreset) async throws {
        recording = true
        recordingPreset = preset
    }
    func finishTest(playSample: Bool, playbackPercent: Int = 100) async throws {
        if failStop { throw ClientFailure(.microphoneTestFailed) }
        recording = false
        isTestPlaying = playSample
    }
}

@MainActor @Test func preCallAudioSelectionDoesNotCaptureAndCarriesIntoTheTest() async throws {
    let hardware = TestAudioHardware(), audio = CallAudioController(hardware: hardware)
    let release = try await audio.acquireSettingsSession()
    defer { release() }
    try await audio.selectInput("desk")
    #if os(macOS)
    try await audio.selectOutput("headphones")
    #else
    try await audio.preferOutput(.speaker)
    #endif
    #expect(!hardware.recording && audio.devices.inputID == "desk")
    #if os(macOS)
    #expect(audio.devices.outputID == "headphones")
    #else
    #expect(audio.output == .speaker)
    #endif
    try await audio.startTest(preset: .appleOnly)
    #expect(hardware.recordingPreset == .appleOnly && audio.testPhase == .measuring)
    await #expect(throws: ClientFailure(.audioControlBusy)) { try await audio.selectInput("system") }
    try await audio.prepareForCall()
    #expect(audio.testPhase == .idle && !hardware.recording && audio.devices.inputID == "desk")
}

@Test @MainActor func joiningWaitsForLocalCaptureAndPlaybackToStop() async throws {
    let hardware = TestAudioHardware()
    let audio = CallAudioController(hardware: hardware)
    try await audio.startTest(preset: .appleOnly)
    hardware.failStop = true
    await #expect(throws: ClientFailure(.microphoneTestFailed)) { try await audio.prepareForCall() }
    #expect(hardware.recording && audio.hasPendingWork)
    hardware.failStop = false
    try await audio.prepareForCall()
    #expect(!hardware.recording && !audio.hasPendingWork)

    try await audio.startTest(preset: .appleOnly)
    await audio.cancelTest(playSample: true)?.value
    #expect(hardware.isTestPlaying)
    try await audio.prepareForCall()
    #expect(!hardware.isTestPlaying && !audio.hasPendingWork)
}

#if os(iOS) && !SWIFT_PACKAGE
@MainActor struct InitialAudioOutputTests {
    @Test func speakerIsTheDefaultAndExplicitChoicesSurviveRelaunch() async throws {
        let domain = "audio-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let phone = TestAudioHardware(devices: .init(route: .receiver, supportsReceiver: true))
        let audio = CallAudioController(hardware: phone, defaults: defaults)
        #expect(audio.output == .speaker)
        try await audio.prepareForCall()
        #expect(audio.devices.route == .speaker && !phone.recording)

        try await audio.preferOutput(.receiver)
        let next = TestAudioHardware(devices: .init(route: .speaker, supportsReceiver: true))
        let restored = CallAudioController(hardware: next, defaults: defaults)
        let release = try await restored.acquireSettingsSession()
        defer { release() }
        #expect(restored.devices.route == .receiver && !next.recording)

        try await restored.preferOutput(.system)
        let following = CallAudioController(hardware: phone, defaults: defaults)
        try await following.prepareForCall()
        await following.refresh()
        #expect(following.devices.route == .receiver)
    }

    @Test(arguments: [CallAudioRoute.wired, .bluetooth, .usb, .airPlay, .other])
    func firstCallKeepsExternalAudio(route: CallAudioRoute) async throws {
        let domain = "audio-test-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let hardware = TestAudioHardware(devices: .init(route: route, supportsReceiver: true))
        let audio = CallAudioController(hardware: hardware, defaults: defaults)
        try await audio.prepareForCall()
        #expect(audio.devices.route == route && audio.output == .system)
    }
}

@Test func systemDeactivationDistinguishesCompetingAudioFromADeviceChange() {
    func event(_ reason: AVAudioSession.InterruptionReason?, source: AVAudioSession.DeactivationSource = .system,
               category: AVAudioSession.Category = .playAndRecord,
               playing: Bool = false, inputAvailable: Bool = true,
               options: AVAudioSession.CategoryOptions = [.mixWithOthers, .defaultToSpeaker]) -> CallAudioSystemEvent? {
        CallAudioSystemEvent(deactivationSource: source, reason: reason, category: category, options: options,
                             otherAudioPlaying: playing, inputAvailable: inputAvailable)
    }
    #expect(event(.default) == .mixedInputInterrupted)
    #expect(event(.default, playing: true) == .interrupted)
    #expect(event(.default, playing: true, inputAvailable: false) == .mixedInputInterrupted)
    #expect(event(.default, category: .playback) == .interrupted)
    #expect(event(.default, options: []) == .interrupted)
    #expect(event(.routeDisconnected, inputAvailable: false) == .interrupted)
    #expect(event(.builtInMicMuted) == .interrupted)
    #expect(event(nil) == .interrupted)
    #expect(event(.default, source: .app) == nil)
}

@Test @MainActor func playbackHintsAndCameraInterruptionsDoNotSignalMicrophoneTakeover() {
    let hardware = LiveKitAudioHardware()
    var events = [CallAudioSystemEvent]()
    hardware.onEvent = { if case .system(let event) = $0 { events.append(event) } }
    let center = NotificationCenter.default
    center.post(name: AVAudioSession.silenceSecondaryAudioHintNotification, object: AVAudioSession.sharedInstance(),
                userInfo: [AVAudioSessionSilenceSecondaryAudioHintTypeKey: AVAudioSession.SilenceSecondaryAudioHintType.begin.rawValue])
    func interrupt(_ reason: AVCaptureSession.InterruptionReason) {
        center.post(name: AVCaptureSession.wasInterruptedNotification, object: nil,
                    userInfo: [AVCaptureSessionInterruptionReasonKey: reason.rawValue])
    }
    interrupt(.videoDeviceInUseByAnotherClient)
    #expect(events.isEmpty)
    interrupt(.audioDeviceInUseByAnotherClient)
    #expect(events == [.takenOverByAnotherApp])
}

@Test func roomAudioMixesAcrossCapturePresetsMuteAndRouteChanges() {
    var state = AudioSessionEngineObserver.State()
    let room = UUID(), engine = UUID()
    state.sessionRequirements[room] = .chirpRoomPlayback
    let listener = AudioSessionEngineObserver.selectConfiguration(state: state)
    #expect(listener.category == .playback && listener.categoryOptions.contains(.mixWithOthers))
    #expect(!state.isRecordingEnabled)
    for platform in [true, false] {
        state.isPlatformVoiceProcessingExpected = platform
        for speaker in [true, false] {
            state.chirpSpeakerOutputOverride = speaker
            state.sessionRequirements[engine] = .playbackAndRecording
            let live = AudioSessionEngineObserver.selectConfiguration(state: state)
            #expect(live.category == .playAndRecord && live.categoryOptions.contains(.mixWithOthers))
            #expect(live.categoryOptions.contains(.defaultToSpeaker) == speaker)
            #expect(live.categoryOptions.contains(.allowBluetoothHFP) && !live.categoryOptions.contains(.duckOthers))
            #expect(live.mode == (platform ? (speaker ? .videoChat : .voiceChat) : .default))
            state.hasRecorded = true
            state.sessionRequirements[engine] = .playbackOnly
            #expect(AudioSessionEngineObserver.selectConfiguration(state: state) == live)
        }
    }
    state.sessionRequirements[room] = nil
    #expect(!AudioSessionEngineObserver.selectConfiguration(state: state).categoryOptions.contains(.mixWithOthers))
}

@Test func microphoneReplayUsesMediaVolumeOnlyAfterCaptureStops() {
    var state = AudioSessionEngineObserver.State()
    let settings = UUID(), engine = UUID(), replay = UUID(), room = UUID()
    state.sessionRequirements[settings] = .chirpRouteSelection
    for speaker in [nil, true, false] as [Bool?] {
        state.chirpSpeakerOutputOverride = speaker
        let idle = AudioSessionEngineObserver.selectConfiguration(state: state)
        #expect(idle.mode == (speaker == false ? .voiceChat : .videoChat))
        state.sessionRequirements[engine] = .recordingOnly
        state.hasRecorded = true
        state.sessionRequirements[replay] = .chirpMicrophoneReplay
        #expect(AudioSessionEngineObserver.selectConfiguration(state: state) == idle)

        state.sessionRequirements[engine] = nil
        state.hasRecorded = false
        let playback = AudioSessionEngineObserver.selectConfiguration(state: state)
        #expect(playback.category == .playAndRecord)
        #expect(playback.categoryOptions.contains(.defaultToSpeaker) == (speaker ?? true))
        #expect(playback.mode == (speaker == false ? .voiceChat : .default))

        state.sessionRequirements[room] = .chirpRoomPlayback
        let call = AudioSessionEngineObserver.selectConfiguration(state: state)
        #expect(call.mode == idle.mode && call.categoryOptions.contains(.mixWithOthers))
        state.sessionRequirements[room] = nil
        state.sessionRequirements[replay] = nil
        #expect(AudioSessionEngineObserver.selectConfiguration(state: state) == idle)
    }
}

@Test @MainActor func audioPriorityDenialsAreDistinctFromLocalDeviceFailures() {
    func status(_ code: AVAudioSession.ErrorCode) -> NSError { NSError(domain: NSOSStatusErrorDomain, code: code.rawValue) }
    #expect(LiveKitCallMedia.audioInterruption(for: status(.insufficientPriority)) == .takenOverByAnotherApp)
    let wrapped = LiveKitError(.audioSession, internalError: status(.siriIsRecording))
    #expect(LiveKitCallMedia.audioInterruption(for: wrapped) == .takenOverByAnotherApp)
    #expect(LiveKitCallMedia.audioInterruption(for: status(.resourceNotAvailable)) == .interrupted)
    #expect(LiveKitCallMedia.audioInterruption(for: status(.cannotInterruptOthers)) == .interrupted)
    #expect(LiveKitCallMedia.audioInterruption(for: status(.cannotStartRecording)) == .interrupted)
    #expect(LiveKitCallMedia.audioInterruption(for: LiveKitError(.audioSession)) == .interrupted)
    #expect(LiveKitCallMedia.audioInterruption(for: ClientFailure(.voiceConnectionFailed)) == .interrupted)
    let nested = LiveKitError(.audioSession, internalError: LiveKitError(.audioEngine, internalError: status(.insufficientPriority)))
    #expect(LiveKitCallMedia.audioInterruption(for: nested) == .takenOverByAnotherApp)
    #expect(LiveKitCallMedia.audioInterruption(for: AVError(.deviceInUseByAnotherApplication)) == .takenOverByAnotherApp)
    #expect(LiveKitCallMedia.audioInterruption(for: LiveKitError(.deviceAccessDenied)) == nil)
}

#if DEBUG
@Test @MainActor func recordingConflictFromTheEngineReachesTheRoomOnTheMainActor() async throws {
    var events = [CallAudioSystemEvent]()
    let media = LiveKitCallMedia(preset: .appleOnly, event: { event in
        if case .audioSystem(let value) = event { events.append(value) }
    })
    defer { media.invalidate() }
    await Task.detached {
        for code in [AVAudioSession.ErrorCode.cannotStartRecording, .insufficientPriority] {
            let status = NSError(domain: NSOSStatusErrorDomain, code: code.rawValue)
            let wrapped = LiveKitError(.audioSession, internalError: status)
            NotificationCenter.default.post(name: AudioSessionEngineObserver.chirpRecordingFailed,
                                            object: AudioManager.shared.audioSession,
                                            userInfo: [NSUnderlyingErrorKey: wrapped])
        }
    }.value
    try await wait { !events.isEmpty }
    #expect(events == [.takenOverByAnotherApp])
}
#endif
#endif

#if !SWIFT_PACKAGE
/// Opt in explicitly: exercises the app's real microphone, without any room,
/// login, publication, audio file or network transport.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CHIRP_AUDIO_HARDWARE_CHECK"] == "1"))
@MainActor struct LocalMicrophoneHardwareTests {
    #if os(iOS)
    @Test(arguments: [CallAudioOutput.system, .speaker, .receiver])
    #else
    @Test(arguments: [CallAudioOutput.system])
    #endif
    func stopAndListenStartsPlaybackAdvancesAndFinishesWithoutRecording(output: CallAudioOutput) async throws {
        var player: AVAudioPlayer?
        let hardware = LiveKitAudioHardware(makeTestPlayer: { data in
            let next = try AVAudioPlayer(data: data)
            player = next
            return next
        })
        let audio = CallAudioController(hardware: hardware)
        let activation = audio.voiceActivation.control
        #if os(iOS)
        let deactivations = Mutex(0)
        var transitionObserver: (any NSObjectProtocol)?
        defer { if let transitionObserver { NotificationCenter.default.removeObserver(transitionObserver) } }
        #endif
        do {
            #if os(iOS)
            if output == .receiver, UIDevice.current.userInterfaceIdiom != .phone { return }
            // The settings view keeps input routes available throughout the test.
            // Also exercise standalone playback without the view for .system.
            let releaseSettings = output == .system ? nil : try await audio.acquireSettingsSession()
            defer { releaseSettings?() }
            try await hardware.preferOutput(output)
            #endif
            try await audio.startTest(preset: .apple)
            try await Task.sleep(for: .seconds(1))
            #if os(iOS)
            transitionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.didBecomeInactiveNotification,
                object: nil, queue: .main) { _ in deactivations.withLock { $0 += 1 } }
            #endif
            await audio.cancelTest(playSample: true)?.value
            #expect(audio.testPhase == .playing, "Playback phase: \(audio.testPhase), error: \(String(describing: audio.error))")
            let playing = try #require(player, "The recorded sample was never handed to the player")
            #expect(playing.isPlaying && !activation.reading.isProcessing && !AudioManager.shared.isEngineRunning)
            try await Task.sleep(for: .milliseconds(250))
            #expect(playing.isPlaying && playing.currentTime > 0.1)
            #if os(iOS)
            #expect(deactivations.withLock { $0 } == 0, "Recording-to-playback must keep the session active")
            if output != .system {
                let session = AVAudioSession.sharedInstance()
                let port: AVAudioSession.Port = output == .speaker ? .builtInSpeaker : .builtInReceiver
                #expect(session.currentRoute.outputs.first?.portType == port)
                if output == .speaker { #expect(session.mode == .default) }
            }
            if let token = transitionObserver { NotificationCenter.default.removeObserver(token); transitionObserver = nil }
            #endif
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            while audio.testPhase != .idle, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(audio.testPhase == .idle && !hardware.isTestPlaying && !playing.isPlaying)
        } catch {
            await audio.cancelTest()?.value
            throw error
        }
    }

    @Test func everyPresetMetersFromAColdStartAndStopsCleanly() async throws {
        let hardware = LiveKitAudioHardware(), activation = VoiceActivationControl()
        hardware.setVoiceActivation(activation)
        do {
            for preset in AudioPreset.allCases {
                do { try await hardware.startTest(preset: preset) }
                catch {
                    Issue.record("Preset \(preset) failed; effective state: \(await AudioPresetRuntime.observation()); error: \(error)")
                    throw error
                }
                #expect(activation.reading.isProcessing, "No capture frames for \(preset)")
                #expect(AudioManager.shared.isEngineRunning)
                try await hardware.finishTest(playSample: false)
                #expect(!activation.reading.isProcessing && !AudioManager.shared.isEngineRunning)
            }
        } catch {
            try? await hardware.finishTest(playSample: false)
            throw error
        }
    }

    #if os(iOS)
    @Test func openingPreCallSettingsListsInputsWithoutStartingAudioAndRestoresPlayback() async throws {
        let manager = AudioManager.shared
        try manager.audioSession.chirpSetSpeakerOutputOverride(nil)
        let session = AVAudioSession.sharedInstance()
        try #require(!manager.isEngineRunning)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let permission = AVCaptureDevice.authorizationStatus(for: .audio)
        let hardware = LiveKitAudioHardware(), audio = CallAudioController(hardware: hardware)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MicrophoneTestView(audio: audio))
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }

        for _ in 0..<60 where audio.devices.inputs.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try #require(audio.devices.inputs.contains { !$0.id.isEmpty })
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.category == .playAndRecord)
        #expect(!manager.isEngineRunning && !hardware.isTestPlaying && audio.testPhase == .idle)
        #expect(AVCaptureDevice.authorizationStatus(for: .audio) == permission)
        #expect(scene.activationState == .foregroundActive)

        // A separate component starts listening while the settings are open.
        // Its playback session should survive dismissal using its own category.
        let listener = try manager.acquireSessionRequirement(.playbackOnly)
        defer { try? listener.release() }
        window.rootViewController = UIViewController()
        for _ in 0..<60 where session.category != .playback { try await Task.sleep(for: .milliseconds(50)) }
        #expect(session.category == .playback)
        #expect(!manager.isEngineRunning && !hardware.isTestPlaying)
        #expect(AVCaptureDevice.authorizationStatus(for: .audio) == permission)
    }

    @Test func receiverAndSpeakerWorkWhileListeningAndCapturing() async throws {
        let hardware = LiveKitAudioHardware()
        var snapshot = CallAudioSnapshot()
        hardware.onEvent = { if case let .devices(devices) = $0 { snapshot = devices } }
        await hardware.refresh()
        guard snapshot.supportsReceiver else { return }
        // Use the same session lifetime as the real settings view, before
        // joining a room or starting capture. No WebRTC engine is running.
        let releaseSettings = try await hardware.acquireSettingsSession()
        defer { releaseSettings() }
        await hardware.refresh()
        let idleInputID = try #require(snapshot.inputs.first?.id)
        try await hardware.selectInput(idleInputID)
        await hardware.refresh()
        #expect(snapshot.inputID == idleInputID && !AudioManager.shared.isEngineRunning)
        try await hardware.selectInput("system")
        for output in [CallAudioOutput.speaker, .receiver, .speaker] {
            try await hardware.preferOutput(output)
            for _ in 0..<20 {
                await hardware.refresh()
                if snapshot.route.output == output { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(snapshot.route.output == output, "Idle selection did not reach \(output)")
            #expect(!AudioManager.shared.isEngineRunning)
        }
        let requirement = try AudioManager.shared.acquireSessionRequirement(.chirpRoomPlayback)
        do {
            for output in [CallAudioOutput.receiver, .speaker, .receiver] {
                try await hardware.preferOutput(output)
                for _ in 0..<20 {
                    await hardware.refresh()
                    if snapshot.route.output == output { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                #expect(snapshot.route.output == output)
                #expect(AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers))
                #expect(!AudioManager.shared.isEngineRunning)
            }
            let inputID = try #require(snapshot.inputs.first?.id)
            try await hardware.preferOutput(.system)
            try await hardware.selectInput(inputID)
            await hardware.refresh()
            #expect(snapshot.inputID == inputID && !AudioManager.shared.isEngineRunning)
            try await hardware.selectInput("system")
            for preset in [AudioPreset.apple, .webRTC] {
                try await hardware.startTest(preset: preset)
                for output in [CallAudioOutput.speaker, .receiver] {
                    try await hardware.preferOutput(output)
                    for _ in 0..<20 {
                        await hardware.refresh()
                        if snapshot.route.output == output { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    #expect(snapshot.route.output == output)
                    #expect(AVAudioSession.sharedInstance().categoryOptions.contains(.mixWithOthers))
                    try await AudioPresetRuntime.waitUntilApplied(preset)
                }
                try await hardware.finishTest(playSample: false)
            }
            try await hardware.preferOutput(.system)
            try requirement.release()
        } catch {
            try? await hardware.finishTest(playSample: false)
            try? await hardware.preferOutput(.system)
            try? requirement.release()
            throw error
        }
    }
    #endif
}
#endif

@Test func microphoneSampleNeverSerializesNonFiniteValuesAndDiscardingReturnsNoAudio() throws {
    let sample = MicrophoneSample()
    sample.append([.nan, .infinity, -.infinity, 9, -9], sampleRate: 48_000)
    let wav = try #require(sample.finish(includeSample: true))
    #expect(Array(wav.dropFirst(44)) == [0, 0, 0, 0, 0, 0, 255, 127, 1, 128])
    let discarded = MicrophoneSample()
    discarded.append([0.5], sampleRate: 48_000)
    #expect(discarded.finish(includeSample: false) == nil && !discarded.hasFrames)
    let changing = MicrophoneSample()
    changing.append(Array(repeating: 0.1, count: 8_000), sampleRate: 8_000)
    changing.append(Array(repeating: 0.2, count: 4_000), sampleRate: 16_000)
    let player = try AVAudioPlayer(data: #require(changing.finish(includeSample: true)))
    #expect(abs(player.duration - 0.25) < 0.01)
}

@MainActor private final class DelayedMicrophone: MicrophoneMedia {
    var revokeCount = 0
    var requests = [Bool]()
    var beforeOpening: (() -> Void)?
    var acceptedLateOpen = false

    func revokeMicrophone() { revokeCount += 1 }

    func setMicrophone(enabled: Bool, authorized: @escaping @MainActor () -> Bool) async throws {
        requests.append(enabled)
        if enabled {
            beforeOpening?()
            // Simulate a delayed SDK callback which ignores task cancellation.
            await Task.yield()
            acceptedLateOpen = authorized()
        }
    }
}

@MainActor @Test(arguments: [false, true])
func windowCloseRevokesPendingPermissionAndTrackPublication(duringPermission: Bool) async {
    let changes = MicrophoneChanges()
    let media = DelayedMicrophone()
    await withCheckedContinuation { done in
        let close = {
            changes.apply(.mute, to: media, authorize: {
                Issue.record("Muting must never ask for permission")
            }, permitted: { false }, finish: { failure in
                #expect(failure == nil)
                done.resume()
            })
            #expect(media.revokeCount == 1)
        }
        if !duringPermission { media.beforeOpening = close }
        changes.apply(.unmute, to: media, authorize: {
            if duringPermission { close() }
            await Task.yield()
        }, permitted: { true }, finish: { _ in
            Issue.record("A superseded unmute must not update the UI")
        })
    }
    media.beforeOpening = nil
    #expect(media.requests == (duringPermission ? [false] : [true, false]))
    #expect(!media.acceptedLateOpen)
}
