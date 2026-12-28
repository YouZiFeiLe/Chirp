import SwiftUI

struct AudioPresetSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var call: CallController
    @ObservedObject private var audio: CallAudioController
    @State private var selection: AudioPreset
    @State private var errorMessage: ClientFailure?
    @State private var deviceError: ClientFailure?

    init(call: CallController) {
        self.call = call
        audio = call.audio
        _selection = State(initialValue: call.audioPreset)
    }

    private var canApplySelection: Bool {
        !call.isChangingAudioPreset && (selection != call.audioPreset || call.audioPresetNeedsRetry)
    }

    var body: some View {
        #if os(macOS)
        macSettings
        #else
        phoneSettings
        #endif
    }

    #if os(macOS)
    private var macSettings: some View {
        MacSoundSettings(subtitle: call.microphoneDescription,
                         applying: call.isChangingAudioPreset, inCall: true) { page in
            if let failure = deviceError ?? audio.error { ChirpFailureNotice(failure) }
            if let failure = call.error { ChirpFailureNotice(failure, dismiss: call.dismissError) }
            if let errorMessage { ChirpFailureNotice(errorMessage) }
            if let interruption = call.audioInterruption {
                HStack(spacing: 12) {
                    MessageLabel(call.canResumeAudio ? "音频已中断，请手动恢复。" : interruption.status,
                                 systemImage: "pause.circle.fill")
                    Spacer(minLength: 0)
                    if call.canResumeAudio {
                        Button("恢复音频", action: call.resumeAudio)
                            .macAction(.primary, compact: true)
                            .accessibilityIdentifier("resume-call-audio")
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .chirpNotice(ChirpTheme.warning)
            }
            switch page {
            case .devices:
                MacSoundDevices(audio: audio,
                                disabled: call.isBusy || call.isChangingAudioPreset || call.isChangingMicrophone,
                                error: $deviceError, microphoneMuted: call.isMuted) {
                    VoiceInputMeter(activation: audio.voiceActivation,
                                    capturing: call.isConnected && call.isMicrophoneEnabled,
                                    identifier: "voice-activation-level", muted: call.isMuted)
                } listening: {
                    if call.hasSession {
                        Toggle(isOn: Binding(get: { call.listening }, set: {
                            if $0 != call.listening { call.toggleListening() }
                        })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("收听房间音频").font(.body.weight(.medium))
                                if !call.listening && !call.isMuted {
                                    Label("已暂停收听，麦克风仍开启。", systemImage: "mic.fill")
                                        .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.warning.foreground)
                                } else {
                                    Text("暂停收听只会关闭本机播放，不会让麦克风静音。")
                                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .accessibilityIdentifier("listen-to-call")
                        .help("收听开关只影响本机播放，麦克风静音状态保持不变。")
                    }
                }
            case .processing:
                MacSoundPresets(selection: $selection, current: call.audioPreset,
                                disabled: call.isChangingAudioPreset, status: call.macAudioProcessingStatus,
                                needsRetry: call.audioPresetNeedsRetry)
                VoiceActivationSettingsSection(activation: audio.voiceActivation,
                                               capturing: call.isConnected && call.isMicrophoneEnabled,
                                               muted: call.isMuted)
            }
        } footer: {
            if call.isChangingAudioPreset {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    MessageText("正在应用「\(selection.macTitle)」…").fontWeight(.medium)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 36)
                .macSheetFooter()
            } else if canApplySelection {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        MessageText(selection.macTitle).font(.body.weight(.semibold))
                        Text("切换时声音可能短暂中断。麦克风的静音状态不会改变。")
                            .font(.callout).foregroundStyle(ChirpTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("不应用预设并关闭") { dismiss() }.macAction(.neutral, compact: true)
                    applyButton
                }
                .macSheetFooter()
            }
        }
        .onChange(of: selection) { errorMessage = nil }
        .onAppear { ClientLog.shared.record(.navigation, "audioSettings") }
        .monitorAudioSettings(audio, error: $deviceError)
    }
    #else
    private var phoneSettings: some View {
        NavigationStack {
            PhoneSoundSettings { processing in
                if let failure = deviceError ?? audio.error { ChirpFailureNotice(failure) }
                if let failure = call.error { ChirpFailureNotice(failure, dismiss: call.dismissError) }
                if let errorMessage { ChirpFailureNotice(errorMessage) }
                if let interruption = call.audioInterruption {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            MessageLabel(interruption.status, systemImage: "exclamationmark.circle.fill")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(ChirpTheme.warning.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                            if call.canResumeAudio {
                                Button("恢复音频", action: call.resumeAudio)
                                    .accessibilityIdentifier("resume-call-audio")
                                    .chirpPrimaryAction()
                            }
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(ChirpTheme.warning.background)
                    }
                }
                if processing {
                    presetSections
                    VoiceActivationSettingsSection(activation: audio.voiceActivation,
                                                   capturing: call.isConnected && call.isMicrophoneEnabled,
                                                   muted: call.isMuted)
                } else {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                SettingsArt(pose: .music, tint: ChirpTheme.hero)
                                VStack(alignment: .leading, spacing: 4) {
                                    MessageText(call.microphoneDescription)
                                        .font(.headline).foregroundStyle(ChirpTheme.ink)
                                    MessageText(call.status)
                                        .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            if call.isConnected && call.isMicrophoneEnabled {
                                VoiceInputMeter(activation: audio.voiceActivation, capturing: true,
                                                identifier: "voice-activation-level")
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    CallListeningSettingsSection(call: call)
                    AudioDeviceSettingsSection(audio: audio,
                                               disabled: call.isBusy || call.isChangingAudioPreset || call.isChangingMicrophone,
                                               error: $deviceError)
                    RoomCuesSettingsSection(audio: audio)
                }
            }
            .messageNavigationTitle("声音设置")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if canApplySelection || call.isChangingAudioPreset {
                    VStack(spacing: 8) {
                        if call.isChangingAudioPreset {
                            ProgressView("正在切换音频预设")
                        } else {
                            MessageText(selection.phoneTitle).font(.subheadline.bold())
                            Text("切换时声音可能短暂中断。麦克风的静音状态不会改变。")
                                .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                            applyButton
                        }
                    }
                    .phoneFooter()
                }
            }
            .onChange(of: selection) { errorMessage = nil }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(canApplySelection ? "关闭" : "完成") { dismiss() }
                        .disabled(call.isChangingAudioPreset)
                }
            }
            .interactiveDismissDisabled(call.isChangingAudioPreset)
        }
        .onAppear { ClientLog.shared.record(.navigation, "audioSettings") }
        .monitorAudioSettings(audio, error: $deviceError)
    }
    #endif

    private var applyButton: some View {
        Button(action: apply) {
            Text(call.audioPresetNeedsRetry && selection == call.audioPreset ? "重新应用" : "应用此预设")
        }
            .chirpPrimaryAction().controlSize(.large)
            .disabled(!call.canChangeAudioPreset)
            .accessibilityIdentifier("apply-audio-preset")
    }

    #if os(iOS)
    @ViewBuilder private var presetSections: some View {
        Section {
            AudioPresetPicker(selection: $selection).disabled(call.isChangingAudioPreset)
            if !call.isChangingAudioPreset {
                VStack(alignment: .leading, spacing: 7) {
                    if call.isMuted || call.audioPresetNeedsRetry || selection != call.audioPreset {
                        LabeledContent("当前预设") {
                            MessageText(call.audioPreset.phoneTitle)
                                .foregroundStyle(ChirpTheme.ink)
                        }
                        .font(.subheadline.weight(.semibold))
                    }
                    MessageLabel(call.audioProcessingStatus, systemImage: call.audioPresetNeedsRetry ? "exclamationmark.circle" : "waveform")
                        .font(.subheadline)
                        .foregroundStyle(call.audioPresetNeedsRetry ? ChirpTheme.warning.foreground : ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("audio-preset-status")
                }
                .padding(.vertical, 4)
            }
        }
    }
    #endif

    private func apply() {
        let next = selection
        errorMessage = nil
        Task {
            do { try await call.changeAudioPreset(to: next) }
            catch is CancellationError { return }
            catch { errorMessage = ClientFailure.capture(error, fallback: .audioPresetUnconfirmed) }
        }
    }
}

#if os(iOS)
private extension AudioPreset {
    var phoneTitle: LocalizedMessage {
        switch self {
        case .apple: "加强降噪"
        case .appleOnly: "Apple 系统处理"
        case .webRTC: "WebRTC 回声消除"
        }
    }

    var phoneSummary: LocalizedMessage {
        switch self {
        case .apple: "在 Apple 系统降噪后，再用 RNNoise 过滤背景声。"
        case .appleOnly: summary
        case .webRTC: summary
        }
    }
}

struct AudioPresetPicker: View {
    @Binding var selection: AudioPreset

    var body: some View {
        VStack(spacing: 8) {
            ForEach(AudioPreset.allCases) { preset in
                let chosen = selection == preset
                Button {
                    selection = preset
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(chosen ? ChirpTheme.accent : ChirpTheme.border)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                MessageText(preset.phoneTitle)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(chosen ? ChirpTheme.accent : ChirpTheme.ink)
                                if preset == .defaultPreset {
                                    Text("默认")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(ChirpTheme.secondary)
                                }
                            }
                            MessageText(preset.phoneSummary)
                                .font(.footnote)
                                .foregroundStyle(ChirpTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(11)
                    .background(chosen ? ChirpTheme.accentSubtle : ChirpTheme.surface,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(chosen ? ChirpTheme.accent : ChirpTheme.separator, lineWidth: chosen ? 1.5 : 0.75)
                            .allowsHitTesting(false)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .messageAccessibilityHint(preset.explanation)
                .accessibilityIdentifier("audio-preset-" + preset.rawValue)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("处理方式")
        .accessibilityIdentifier("audio-preset-picker")
    }
}
#endif
