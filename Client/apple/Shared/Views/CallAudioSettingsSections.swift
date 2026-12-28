import SwiftUI
import AVFoundation
#if os(iOS)
import AVKit

/// Keep the active test and pending preset in the presenter when changing categories.
struct PhoneSoundSettings<Content: View>: View {
    @State private var processing = false
    var deviceTitle: LocalizedStringKey = "设备与收听"
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        VStack(spacing: 0) {
            ChirpCategoryPicker(selection: $processing, options: [
                .init(id: false, title: deviceTitle, icon: "speaker.wave.2", identifier: "sound-devices"),
                .init(id: true, title: "声音处理", icon: "waveform", identifier: "sound-processing")
            ])
            .accessibilityLabel("声音设置分类")
            .frame(maxWidth: 460).padding(.horizontal, 20).padding(.top, 6)
            ChirpForm {
                if processing {
                    Section {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("音频预设").font(.headline).accessibilityAddTraits(.isHeader)
                                Text("所有预设都在本机处理音频后再加密发送。")
                                    .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                            }
                            Spacer(minLength: 0)
                            GullArtwork(pose: .mixer, size: 52)
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        .listRowBackground(Color.clear)
                    }
                }
                content(processing)
            }
            .id(processing)
        }
        .background(ChirpTheme.canvas)
    }
}

struct AudioDeviceSettingsSection: View {
    @ObservedObject var audio: CallAudioController
    let disabled: Bool
    @Binding var error: ClientFailure?

    private var locked: Bool { disabled || audio.hasPendingWork || !audio.isAvailable }

    private var inputLabel: some View {
        MessageLabel("输入设备", systemImage: "mic")
            .labelStyle(PhoneSectionIcon(colors: ChirpTheme.teal, artwork: .microphone))
    }

    private var outputLabel: some View {
        MessageLabel("输出设备", systemImage: "speaker.wave.2")
            .labelStyle(PhoneSectionIcon(colors: ChirpTheme.violet, artwork: .speaker))
    }

    private var selectedInput: LocalizedMessage {
        guard let device = audio.devices.inputs.first(where: { $0.id == audio.devices.inputID }) else {
            return "系统默认"
        }
        return "\(device.name)"
    }

    private var selectedOutput: LocalizedMessage {
        switch audio.output {
        case .system: "跟随系统"
        case .speaker: "扬声器"
        case .receiver: "听筒"
        }
    }

    private func fixedRoute(_ value: LocalizedMessage) -> some View {
        HStack(spacing: 6) {
            MessageText(value).multilineTextAlignment(.trailing)
            Image(systemName: "lock.fill").font(.caption2).accessibilityHidden(true)
        }
        .foregroundStyle(ChirpTheme.secondary)
    }

    var body: some View {
        Section(header: Text("麦克风与播放设备").foregroundStyle(ChirpTheme.secondary)) {
            VStack(alignment: .leading, spacing: 4) {
                if audio.testPhase != .idle {
                    LabeledContent { fixedRoute(selectedInput) } label: { inputLabel }
                        .accessibilityIdentifier("audio-input-device")
                } else {
                    Picker(selection: Binding(get: { audio.devices.inputID }, set: { id in
                        perform { try await audio.selectInput(id) }
                    })) {
                        MessageText("系统默认").tag("system")
                        ForEach(audio.devices.inputs) { Text($0.name).tag($0.id) }
                    } label: {
                        inputLabel
                    }
                    .disabled(locked)
                    .accessibilityIdentifier("audio-input-device")
                }
                if !audio.devices.inputName.isEmpty {
                    currentDevice("当前输入", value: "\(audio.devices.inputName)")
                        .accessibilityIdentifier("audio-current-input")
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if audio.testPhase != .idle {
                    LabeledContent { fixedRoute(selectedOutput) } label: { outputLabel }
                        .accessibilityIdentifier("audio-output-device")
                } else {
                    Picker(selection: Binding(get: { audio.output }, set: { output in
                        perform { try await audio.preferOutput(output) }
                    })) {
                        MessageText("跟随系统").tag(CallAudioOutput.system)
                        MessageText("扬声器").tag(CallAudioOutput.speaker)
                        if audio.devices.supportsReceiver {
                            MessageText("听筒").tag(CallAudioOutput.receiver)
                        }
                    } label: {
                        outputLabel
                    }
                    .pickerStyle(.menu)
                    .disabled(locked)
                    .accessibilityIdentifier("audio-output-device")
                }
                if !audio.devices.outputName.isEmpty {
                    currentDevice("当前输出", value: audio.devices.outputTitle)
                        .accessibilityIdentifier("audio-current-output")
                }
            }
            HStack {
                MessageLabel("耳机与蓝牙", systemImage: "headphones").labelStyle(PhoneSectionIcon(colors: ChirpTheme.violet))
                Spacer(minLength: 4)
                if audio.testPhase == .idle {
                    CallAudioRoutePicker().frame(width: 44, height: 44)
                        .accessibilityLabel("耳机与蓝牙")
                } else {
                    Image(systemName: "lock.fill").font(.caption2)
                        .frame(height: 44).foregroundStyle(ChirpTheme.secondary)
                        .accessibilityHidden(true)
                }
            }
            .disabled(locked)
            if audio.devices.fellBackToDefault {
                MessageLabel("原设备已断开，已回退到系统默认设备", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
                    .listRowBackground(ChirpTheme.warning.background)
            }
            if audio.isChangingDevice { ProgressView("正在切换音频设备") }
        }
    }

    private func currentDevice(_ title: LocalizedMessage, value: LocalizedMessage) -> some View {
        LabeledContent {
            MessageText(value).multilineTextAlignment(.trailing)
        } label: { MessageText(title) }
        .font(.footnote).foregroundStyle(ChirpTheme.secondary)
        .padding(.leading, 46)
        .accessibilityElement(children: .ignore)
        .messageAccessibilityLabel(title)
        .messageAccessibilityValue(value)
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        error = nil
        Task { @MainActor in
            do { try await action() }
            catch is CancellationError { return }
            catch { self.error = ClientFailure.capture(error, fallback: .audioDeviceChangeFailed) }
        }
    }
}


struct RoomCuesSettingsSection: View {
    @ObservedObject var audio: CallAudioController

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { audio.membershipSounds }, set: { audio.setMembershipSounds($0) })) {
                MessageLabel("成员进出提示", systemImage: "bell")
                    .labelStyle(PhoneSectionIcon(colors: ChirpTheme.sand, artwork: .chime))
            }
            .accessibilityIdentifier("room-membership-sounds")
        } header: {
            Text("房间提示音").foregroundStyle(ChirpTheme.secondary)
        } footer: {
            Text("有人加入或离开时播放语音。核验邀请和安全提醒单独播放。")
                .font(.footnote).foregroundStyle(ChirpTheme.secondary).lineSpacing(2)
        }
    }
}

struct CallListeningSettingsSection: View {
    @ObservedObject var call: CallController

    var body: some View {
        if call.hasSession {
            Section(header: Text("通话声音").foregroundStyle(ChirpTheme.secondary)) {
                Toggle(isOn: Binding(get: { call.listening }, set: { if $0 != call.listening { call.toggleListening() } })) {
                    MessageLabel("收听房间音频", systemImage: "ear").chirpSectionIcon()
                }
                .accessibilityIdentifier("listen-to-call")
                if !call.listening && !call.isMuted {
                    Label("已暂停收听，麦克风仍开启。", systemImage: "mic.fill")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                        .listRowBackground(ChirpTheme.warning.background)
                }
                if call.listening || call.isMuted {
                    MessageText("暂停收听只会关闭本机播放，不会让麦克风静音。")
                        .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 2)
                }
            }
        }
    }
}

#endif

extension View {
    func monitorAudioSettings(_ audio: CallAudioController, error failure: Binding<ClientFailure?>) -> some View {
        task { @MainActor in
            var releaseSession: (() -> Void)?
            do { releaseSession = try await audio.acquireSettingsSession() }
            catch is CancellationError { return }
            catch { failure.wrappedValue = .capture(error, fallback: .audioDeviceChangeFailed) }
            defer { releaseSession?() }
            guard !Task.isCancelled else { return }
            await audio.refresh()
            while !Task.isCancelled {
                audio.voiceActivation.refresh()
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }
}

// A local test never creates a LiveKit room or a membership reservation.
struct MicrophoneTestView: View {
    #if os(iOS)
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var audio: CallAudioController
    @ObservedObject private var activation: VoiceActivationController
    @AppStorage(AudioPreset.preferenceKey) private var preset: AudioPreset = .defaultPreset
    @State private var testEnd: Date?
    @State private var request: UUID?
    @State private var owner = UUID()
    private let requestMicrophoneAccess: @MainActor () async -> Bool
    @State private var error: ClientFailure?

    private var permissionNeeded: Bool {
        (error ?? audio.error)?.code == ClientErrorCode.microphonePermissionRequired.rawValue
    }

    private var canStartTest: Bool {
        !permissionNeeded && request == nil && audio.testPhase == .idle && !audio.hasPendingWork
    }

    #if os(iOS)
    @ViewBuilder private var testExplanation: some View {
        switch audio.testPhase {
        case .playing:
            PhonePageSummary(title: "回听刚才的声音",
                             detail: "正在播放最近录下的片段，最长 3 秒。播放结束后可以再试一次。", pose: .music)
        case .measuring:
            PhonePageSummary(title: "仅在本机录音",
                             detail: "点「停止并试听」回听最后 3 秒。倒计时结束时会自动停止，不保留录音。", pose: .microphone)
        case .starting, .stopping:
            PhonePageSummary(title: "正在调整测试音频", detail: "录音不会上传，也不会存成文件。", pose: .music)
        case .idle:
            PhonePageSummary(title: "仅在本机试听",
                             detail: "说几句话，在 10 秒内点「停止并试听」回听最后 3 秒。录音不会上传，也不会存成文件。",
                             pose: .music)
        }
    }

    private var testMeter: some View {
        VoiceInputMeter(activation: activation, capturing: audio.testPhase == .measuring,
                        identifier: "microphone-test-level")
    }
    #endif

    init(audio: CallAudioController,
         requestMicrophoneAccess: @escaping @MainActor () async -> Bool = { await MicrophoneAuthorization.request() }) {
        self.audio = audio
        self.requestMicrophoneAccess = requestMicrophoneAccess
        activation = audio.voiceActivation
    }

    var body: some View {
        Group {
            #if os(macOS)
            MacSoundSettings(subtitle: "入房前可以先试听自己的声音。") { page in
                if permissionNeeded {
                    HStack(spacing: 16) {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("仍可收听。允许使用麦克风后即可试音和发言。").font(.headline)
                                Text("在「隐私与安全性」→「麦克风」中允许 Chirp 访问。")
                                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                        } icon: { Image(systemName: "mic.badge.xmark") }
                        Spacer(minLength: 0)
                        Button("打开系统设置") {
                            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .macAction(.primary, compact: true)
                    }
                    .padding(12).chirpNotice(ChirpTheme.warning)
                } else if let failure = error ?? audio.error {
                    ChirpFailureNotice(failure)
                }
                switch page {
                case .devices:
                    MacSoundDevices(audio: audio, disabled: request != nil, error: $error, forTesting: true) {
                        if !permissionNeeded && audio.testPhase == .idle && request == nil {
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 3) {
                                    if audio.playbackPercent == 0 && audio.inputPercent == 0 {
                                        Text("试音前请调高麦克风和播放音量。")
                                            .foregroundStyle(ChirpTheme.warning.foreground)
                                    } else if audio.inputPercent == 0 {
                                        Text("试音前请调高麦克风音量。")
                                            .foregroundStyle(ChirpTheme.warning.foreground)
                                    } else if audio.playbackPercent == 0 {
                                        Text("点「开始试音」可查看音量表。回听前请调高播放音量。")
                                            .foregroundStyle(ChirpTheme.warning.foreground)
                                    } else {
                                        Text("点「开始试音」后说话。10 秒内点「停止并试听」可回听最后 3 秒。")
                                    }
                                    Text("录音不会上传，也不会存成文件。")
                                }
                                .foregroundStyle(ChirpTheme.secondary)
                                .font(.callout).lineSpacing(2)
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                Button("开始试音", systemImage: "waveform") { request = UUID() }
                                    .macAction(audio.playbackPercent == 0 ? .secondary : .primary, compact: true)
                                    .disabled(!canStartTest || audio.inputPercent == 0)
                                    .accessibilityIdentifier("start-microphone-test")
                            }
                        }
                    } listening: {
                        if audio.playbackPercent > 0 && audio.playbackPercent <= 100 {
                            Text("仅调节 Chirp，不改变 Mac 系统音量。")
                                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        }
                    }
                case .processing:
                    MacSoundPresets(selection: $preset, current: nil, disabled: audio.hasPendingWork || request != nil,
                                    status: "此预设用于下次麦克风测试和通话。")
                    VoiceActivationSettingsSection(activation: activation, capturing: audio.testPhase == .measuring,
                                                   muted: false, testing: true,
                                                   startTest: canStartTest && audio.inputPercent > 0 ? { request = UUID() } : nil)
                    if canStartTest && audio.inputPercent == 0 && activation.settings.enabled {
                        Text("试音前请在「设备与试音」中调高麦克风音量。")
                            .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
                    }
                }
            } footer: {
                if request != nil || audio.testPhase != .idle { macTestControls }
            }
            .onChange(of: scenePhase) {
                guard scenePhase == .active, permissionNeeded,
                      AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
                error = nil
            }
            #else
            NavigationStack {
                PhoneSoundSettings(deviceTitle: "设备与试音") { processing in
                    if let failure = error ?? audio.error {
                        ChirpFailureNotice(failure)
                        if permissionNeeded {
                            Button("打开系统设置", systemImage: "gearshape") {
                                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                            }
                            .phoneAction(.primary, expand: true)
                            .accessibilityIdentifier("microphone-open-settings")
                        }
                    }
                    if processing {
                        Section {
                            AudioPresetPicker(selection: $preset).disabled(audio.hasPendingWork || request != nil)
                        } footer: {
                            Text("此预设用于下次麦克风测试和通话。")
                        }
                        VoiceActivationSettingsSection(activation: activation, capturing: audio.testPhase == .measuring,
                                                       muted: false, testing: true,
                                                       startTest: canStartTest ? { request = UUID() } : nil)
                    } else {
                        AudioDeviceSettingsSection(audio: audio, disabled: request != nil, error: $error)
                        if !permissionNeeded {
                            Section {
                                VStack(spacing: 12) {
                                    testExplanation
                                    if audio.testPhase == .idle && request == nil {
                                        Button { request = UUID() } label: {
                                            Label("开始麦克风测试", systemImage: "mic.fill").frame(maxWidth: .infinity)
                                        }
                                        .chirpPrimaryAction().controlSize(.large)
                                        .disabled(audio.hasPendingWork)
                                        .accessibilityIdentifier("start-microphone-test")
                                    }
                                }
                                .padding(.vertical, 6)
                            }
                        }
                        RoomCuesSettingsSection(audio: audio)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if request != nil || audio.testPhase != .idle { phoneTestControls.phoneFooter() }
                }
                .onChange(of: scenePhase) {
                    guard scenePhase == .active, permissionNeeded,
                          AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
                    error = nil
                }
                .messageNavigationTitle("入房前声音设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            }
            #endif
        }
        .onChange(of: audio.testPhase) {
            testEnd = audio.testPhase == .measuring ? Date().addingTimeInterval(10) : nil
        }
        .task(id: request) {
            guard request != nil else { return }
            defer { request = nil }
            error = nil
            do {
                let granted = await requestMicrophoneAccess()
                try Task.checkCancellation()
                guard granted else { throw ClientFailure(.microphonePermissionRequired) }
                try await audio.startTest(preset: preset, owner: owner)
            } catch is CancellationError { return }
            catch { self.error = .capture(error, fallback: .microphoneTestFailed) }
        }
        .monitorAudioSettings(audio, error: $error)
        .onDisappear { audio.cancelTest(owner: owner) }
    }

    #if os(macOS)
    // Keep stop and playback in reach on both tabs, even when the body scrolls.
    private var macTestControls: some View {
        HStack(spacing: 10) {
            if audio.testPhase == .measuring, let testEnd {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Label("正在录音", systemImage: "record.circle.fill")
                            .font(.body.weight(.semibold)).foregroundStyle(ChirpTheme.danger.foreground)
                        Text("剩余")
                        Text(timerInterval: testEnd.addingTimeInterval(-10)...testEnd, countsDown: true)
                            .monospacedDigit().frame(width: 37)
                        Text(audio.playbackPercent == 0 ? "回听前请调高播放音量" : "可回听最后 3 秒")
                            .font(.callout).foregroundStyle(audio.playbackPercent == 0 ? ChirpTheme.warning.foreground : ChirpTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VoiceInputMeter(activation: activation, capturing: true, identifier: "microphone-test-level",
                                    compact: true)
                }
            } else if audio.testPhase == .playing {
                MessageLabel("正在回放刚才的录音，最长 3 秒。", systemImage: "speaker.wave.2.fill")
                Spacer()
            } else {
                ProgressView("正在调整测试音频").controlSize(.small)
                Spacer()
            }
            if audio.testPhase != .idle {
                Button { audio.cancelTest(owner: owner) } label: {
                    Label(audio.testPhase == .playing ? "停止播放" : "停止测试", systemImage: "stop.fill")
                }
                .macAction(.neutral, compact: true)
                .accessibilityIdentifier("stop-microphone-test")
            }
            if audio.testPhase == .measuring {
                Button { audio.cancelTest(owner: owner, playSample: true) } label: {
                    Label("停止并试听", systemImage: "play.fill")
                }
                .macAction(.primary, compact: true)
                .disabled(audio.playbackPercent == 0)
                .accessibilityIdentifier("play-microphone-test")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(ChirpTheme.raised)
        .overlay(alignment: .top) { Divider() }
    }
    #else
    private var phoneTestControls: some View {
        VStack(spacing: 10) {
            if audio.testPhase == .measuring {
                if let testEnd {
                    LabeledContent {
                        HStack(spacing: 4) {
                            Text("剩余")
                            Text(timerInterval: testEnd.addingTimeInterval(-10)...testEnd, countsDown: true)
                                .monospacedDigit().frame(width: 42, alignment: .trailing)
                        }
                    } label: { Label("正在录音", systemImage: "record.circle") }
                    .font(.subheadline.bold()).foregroundStyle(ChirpTheme.danger.foreground)
                }
                testMeter
            } else if audio.testPhase == .playing {
                Label {
                    Text("正在试听本机录音")
                } icon: {
                    Image(systemName: "speaker.wave.3.fill")
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                }
                .font(.subheadline.bold()).foregroundStyle(ChirpTheme.accent)
            } else {
                ProgressView("正在调整测试音频")
            }
            if audio.testPhase != .idle {
                HStack(spacing: 10) {
                    Button { audio.cancelTest(owner: owner) } label: {
                        Label(audio.testPhase == .playing ? "停止播放" : "停止测试", systemImage: "stop.fill")
                    }
                    .phoneAction(.neutral, expand: true)
                    .accessibilityIdentifier("stop-microphone-test")
                    if audio.testPhase == .measuring {
                        Button { audio.cancelTest(owner: owner, playSample: true) } label: {
                            Label("停止并试听", systemImage: "play.fill")
                        }
                        .phoneAction(.primary, expand: true)
                        .accessibilityIdentifier("play-microphone-test")
                    }
                }
            }
        }
    }
    #endif
}

#if os(iOS)
struct CallAudioRoutePicker: UIViewRepresentable {
    @Environment(\.locale) private var locale
    var showsSystemIcon = true

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        let tint = showsSystemIcon ? UIColor(ChirpTheme.accent) : .clear
        picker.activeTintColor = tint
        picker.tintColor = tint
        return picker
    }
    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        let message: LocalizedMessage = "切换音频路由"
        picker.accessibilityLabel = message.localized(in: locale)
    }
}
#endif
