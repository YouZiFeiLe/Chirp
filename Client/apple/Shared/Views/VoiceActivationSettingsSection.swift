import SwiftUI

struct VoiceActivationSettingsSection: View {
    @ObservedObject var activation: VoiceActivationController
    let capturing: Bool
    let muted: Bool
    var testing = false
    var startTest: (() -> Void)?

    private var status: LocalizedMessage {
        if testing && !capturing { return "未在录音" }
        if muted { return "麦克风已静音" }
        if !capturing || !activation.reading.isProcessing { return "等待麦克风输入" }
        if !activation.settings.enabled { return "语音激活已关闭" }
        return activation.reading.isOpen ? "已激活" : "等待声音超过阈值"
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 9) {
            Toggle(isOn: Binding(get: { activation.settings.enabled }, set: activation.setEnabled)) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 9) {
                        Text("语音激活").font(.title3.weight(.semibold))
                        if activation.settings.enabled && capturing && activation.reading.isProcessing && !testing && !muted {
                            MacActivationPill(open: activation.reading.isOpen)
                        }
                    }
                    Group {
                        if testing {
                            Text("试音时，声音够响才会激活。等待激活时仍在录音。")
                        } else {
                            Text("开麦后，声音够响才会激活。等待时麦克风仍在采集。")
                        }
                    }
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("启用语音激活")
            .messageAccessibilityHint(status)
            .accessibilityIdentifier("voice-activation-enabled")
            if activation.settings.enabled {
                let value = Text(verbatim: "\(Int(activation.settings.thresholdDBFS)) dBFS")
                HStack(spacing: 10) {
                    Text("触发音量").font(.callout).frame(width: 86, alignment: .leading)
                    // Match the meter's -80…0 dBFS scale while retaining the -10 dBFS upper limit.
                    Slider(value: Binding(get: { activation.settings.thresholdDBFS }, set: activation.setThreshold),
                           in: -80.0...0, enabledBounds: VoiceActivationSettings.thresholdRange) {
                        MessageText("激活阈值")
                    } onEditingChanged: { editing in
                        if !editing { ClientLog.shared.record(.audio, "changeActivationThreshold") }
                    }
                    .labelsHidden().accessibilityValue(value)
                    .accessibilityIdentifier("voice-activation-threshold")
                    value.font(.callout.monospacedDigit()).foregroundStyle(ChirpTheme.accent)
                        .frame(width: 95, alignment: .trailing)
                }
                HStack {
                    Text("更灵敏")
                    Spacer()
                    Text("更不易触发")
                }
                .padding(.leading, 96).padding(.trailing, 105)
                .font(.caption).foregroundStyle(ChirpTheme.secondary)
            }
            if !testing && (capturing || activation.settings.enabled) {
                VoiceInputMeter(activation: activation, capturing: capturing, identifier: "voice-activation-level", muted: muted, comparingLevel: true)
            }
            if activation.settings.enabled {
                HStack(spacing: 14) {
                    Text("轻声说话断续时向左调，环境声易触发时向右调。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let startTest {
                        Spacer(minLength: 0)
                        Text("未在录音").font(.callout).foregroundStyle(ChirpTheme.secondary).fixedSize()
                        Button("开始试音", systemImage: "waveform", action: startTest)
                            .macAction(.primary, compact: true)
                            .accessibilityIdentifier("start-microphone-test")
                    }
                }
            }
        }
        .soundPanel()
        #else
        Section {
            Toggle(isOn: Binding(get: { activation.settings.enabled }, set: activation.setEnabled)) {
                MessageLabel("启用语音激活", systemImage: "waveform")
                    .labelStyle(PhoneSectionIcon(colors: ChirpTheme.teal))
            }
            .accessibilityIdentifier("voice-activation-enabled")
            if activation.settings.enabled {
                VStack(spacing: 8) {
                    LabeledContent("激活阈值") {
                        Text(verbatim: "\(Int(activation.settings.thresholdDBFS)) dBFS").monospacedDigit()
                            .foregroundStyle(ChirpTheme.secondary)
                    }
                    Slider(value: Binding(get: { activation.settings.thresholdDBFS }, set: activation.setThreshold),
                           in: -80.0...0, step: 1, enabledBounds: VoiceActivationSettings.thresholdRange) {
                        MessageText("激活阈值")
                    } onEditingChanged: { editing in
                        if !editing { ClientLog.shared.record(.audio, "changeActivationThreshold") }
                    }
                    .labelsHidden()
                    .frame(minHeight: 44)
                    .accessibilityValue(Text(verbatim: "\(Int(activation.settings.thresholdDBFS)) dBFS"))
                    .accessibilityIdentifier("voice-activation-threshold")
                    HStack {
                        MessageText("更灵敏")
                        Spacer()
                        MessageText("更不易触发")
                    }
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
                }
            }
            let showsMeter = !testing && capturing && !muted
            if showsMeter {
                VoiceInputMeter(activation: activation, capturing: true, identifier: "voice-activation-level",
                                belowThresholdSlider: activation.settings.enabled)
            }
            if activation.settings.enabled && !testing {
                Text("轻声说话断续时向左调，环境声易触发时向右调。调整立即生效并保存在本机。")
                    .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            }
            if activation.settings.enabled && !(showsMeter && activation.reading.isProcessing) {
                let active = !muted && capturing
                    && activation.reading.isProcessing && activation.reading.isOpen
                let label = MessageLabel(status, systemImage: muted ? "mic.slash.fill" : active ? "waveform" : "mic")
                    .labelStyle(.titleAndIcon)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(active ? ChirpTheme.success.foreground : ChirpTheme.secondary)
                    .accessibilityIdentifier("voice-activation-status")
                if let startTest {
                    Button("开始试音", action: startTest)
                        .phoneAction(.secondary)
                        .accessibilityIdentifier("start-microphone-test")
                        .adaptiveActionRow { label }
                } else {
                    label
                }
            }
        } footer: {
            Group {
                if testing {
                    if activation.settings.enabled {
                        Text("轻声断续向左调，环境声易触发向右调。调整立即生效并保存在本机。试音仅在本机录音，最多 10 秒，超过阈值才会激活。")
                    } else {
                        Text("试音仅在本机录音，最多 10 秒。录音时，声音超过阈值才会激活。")
                    }
                } else if muted {
                    Text("开麦后，声音超过阈值时才会激活。等待激活时，麦克风仍在采集声音。")
                } else {
                    Text("声音超过阈值时才会激活。等待时麦克风仍在采集，如需静音，请手动关闭麦克风。")
                }
            }
            .foregroundStyle(ChirpTheme.secondary)
            .lineSpacing(2)
        }
        #endif
    }
}

struct VoiceInputMeter: View {
    @ObservedObject var activation: VoiceActivationController
    let capturing: Bool
    let identifier: String
    #if os(macOS)
    var compact = false
    var muted = false
    var comparingLevel = false
    #else
    var belowThresholdSlider = false
    #endif

    var body: some View {
        let reading = activation.reading
        let hasInput = capturing && reading.isProcessing
        let value = hasInput ? "\(Int(reading.inputDBFS.rounded())) dBFS" : "—"
        Group {
            #if os(macOS)
            HStack(spacing: 10) {
                Text("输入音量")
                    .frame(width: compact ? nil : 86, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                AudioInputLevelMeter(level: hasInput ? reading.level : 0,
                                     isOpen: hasInput && activation.settings.enabled && reading.isOpen,
                                     thresholdDBFS: activation.settings.enabled ? activation.settings.thresholdDBFS : nil)
                    .accessibilityHidden(true)
                    .help(Text(verbatim: value))
                Group {
                    if muted {
                        Label("已静音", systemImage: "mic.slash.fill")
                    } else if !hasInput {
                        Text("等待输入")
                    } else if activation.settings.enabled && !comparingLevel {
                        MacActivationPill(open: reading.isOpen, compact: compact)
                    } else {
                        Text(verbatim: value).monospacedDigit()
                    }
                }
                .frame(width: compact ? 82 : 95, alignment: .trailing)
            }
            .font(.callout).foregroundStyle(ChirpTheme.secondary)
            #else
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text("输入音量")
                    Spacer(minLength: 0)
                    if hasInput && activation.settings.enabled {
                        ChirpStatusPill(reading.isOpen ? "已激活" : "未触发",
                                        tone: reading.isOpen ? ChirpTheme.success : .init(foreground: ChirpTheme.secondary, background: ChirpTheme.surfaceSubtle, border: ChirpTheme.separator))
                            .accessibilityIdentifier("voice-activation-status")
                    }
                    Text(verbatim: value).monospacedDigit().foregroundStyle(ChirpTheme.secondary)
                }
                AudioInputLevelMeter(level: hasInput ? reading.level : 0,
                                     isOpen: hasInput && activation.settings.enabled && reading.isOpen,
                                     thresholdDBFS: activation.settings.enabled ? activation.settings.thresholdDBFS : nil)
                    // Match the thumb’s travel on the -80…0 dBFS slider directly above.
                    .padding(.horizontal, belowThresholdSlider ? 18 : 0)
                    .accessibilityHidden(true)
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(ChirpTheme.ink)
            .padding(.vertical, 3)
            #endif
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(identifier)
    }
}

/// Both settings meters use the same sampled reading, scale and animation.
struct AudioInputLevelMeter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let level: Double
    var isOpen = false
    var thresholdDBFS: Double?

    private var fillStyle: Color {
        if thresholdDBFS != nil && !isOpen {
            return ChirpTheme.border
        }
        #if os(macOS)
        return ChirpTheme.success.border
        #else
        return isOpen && thresholdDBFS != nil ? ChirpTheme.success.foreground : ChirpTheme.accent
        #endif
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                #if os(macOS)
                // Segments and a distinct tint keep the read-only meter separate from the volume slider.
                ZStack(alignment: .leading) {
                    Rectangle().fill(ChirpTheme.surfaceSubtle)
                    Rectangle()
                        .fill(fillStyle)
                        .frame(width: max(0, geometry.size.width * level))
                }
                .frame(height: 9)
                .mask {
                    Canvas { context, size in
                        let count = max(1, Int(size.width / 8))
                        let pitch = size.width / CGFloat(count)
                        for index in 0..<count {
                            let bar = CGRect(x: CGFloat(index) * pitch, y: 0, width: max(1, pitch - 2), height: size.height)
                            context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(.white))
                        }
                    }
                }
                #else
                Capsule()
                    .fill(ChirpTheme.surfaceSubtle)
                    .overlay {
                        Capsule()
                            .strokeBorder(ChirpTheme.separator, lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .frame(height: 10)
                Capsule()
                    .fill(fillStyle)
                    .frame(width: max(0, geometry.size.width * level), height: 10)
                #endif
                if let thresholdDBFS {
                    Capsule()
                        .fill(ChirpTheme.ink)
                        .frame(width: 2.5, height: 14)
                        .background { Capsule().inset(by: -1.5).fill(ChirpTheme.surface) }
                        .offset(x: max(0, (geometry.size.width - 2.5) * (thresholdDBFS + 80) / 80))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 14)
        .animation(reduceMotion ? nil : .linear(duration: 0.1), value: level)
    }
}

#if os(macOS)
private struct MacActivationPill: View {
    let open: Bool
    var compact = false

    var body: some View {
        let title: LocalizedStringKey = open ? "已激活" : compact ? "未触发" : "低于触发音量"
        ChirpStatusPill(title, tone: open ? ChirpTheme.success : .init(foreground: ChirpTheme.secondary,
                                                                     background: ChirpTheme.surfaceSubtle,
                                                                     border: ChirpTheme.separator))
            .fixedSize().accessibilityIdentifier("voice-activation-status")
    }
}
#endif
