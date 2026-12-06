import AVFoundation
import SwiftUI

func feedbackDuration(_ seconds: Int, locale: Locale) -> String {
    Duration.seconds(max(0, seconds)).formatted(
        .units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 3).locale(locale))
}

private func secondsLeft(_ deadline: ContinuousClock.Instant, at now: ContinuousClock.Instant) -> Int {
    let parts = now.duration(to: deadline).components
    return max(0, Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0))
}

struct JoinWaitDetails: View {
    @ObservedObject var call: CallController
    @Environment(\.locale) private var locale

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = ContinuousClock.now
            VStack(spacing: 8) {
                switch call.preparationProgress {
                case let .queued(_, deadline):
                    limit(deadline, now: now)
                case let .full(retryAt, deadline):
                    if retryAt < deadline {
                        MessageText("\(feedbackDuration(secondsLeft(retryAt, at: now), locale: locale)) 后重试")
                    }
                    limit(deadline, now: now)
                default: EmptyView()
                }
            }
            .font(.callout).monospacedDigit()
        }
    }

    private func limit(_ deadline: ContinuousClock.Instant, now: ContinuousClock.Instant) -> some View {
        MessageText("本次申请剩余 \(feedbackDuration(secondsLeft(deadline, at: now), locale: locale))")
            .font(.caption).foregroundStyle(ChirpTheme.secondary)
    }
}

struct ServiceNotices: View {
    @Environment(ApplicationSession.self) private var application
    @Environment(\.locale) private var locale
    @ObservedObject var call: CallController
    @State private var showsDiagnostics = false

    var body: some View {
        let feedback = application.feedback
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = ContinuousClock.now
            VStack(spacing: 0) {
                if call.maintenanceActive {
                    VStack(alignment: .leading, spacing: 3) {
                        MessageLabel("维护中，暂停新入房和发送新附件", systemImage: "wrench.and.screwdriver")
                            .fontWeight(.semibold)
                        if let deadline = feedback.maintenanceDeadline, let clock = feedback.clock {
                            let remaining = clock.remaining(until: deadline, at: now)
                            MessageText(remaining > 0 ? "距计划时间还有 \(feedbackDuration(remaining, locale: locale))" : "已到计划时间，等待服务端解除维护")
                                .font(.caption).monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).padding(.vertical, 9)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("maintenance-notice")
                }
                ForEach(feedback.notices(at: now)) { notice in
                    HStack {
                        Button { showsDiagnostics = true } label: {
                            let remaining = feedback.report?.clock.remaining(until: notice.expiresAt, at: now) ?? 0
                            let time = feedbackDuration(remaining, locale: locale)
                            MessageLabel(notice.subject == .login ? "登录将在 \(time) 后到期，请安排重新登录" : "设备授权将在 \(time) 后到期，请检查个人设备并安排重新登记",
                                         systemImage: notice.urgent ? "exclamationmark.triangle.fill" : "clock")
                                .fontWeight(notice.urgent ? .semibold : .regular)
                                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(.plain)
                        Spacer(minLength: 4)
                        Button { feedback.dismiss(notice) } label: {
                            MessageLabel("关闭提醒", systemImage: "xmark").labelStyle(.iconOnly).roomActionTarget()
                        }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 4)
                }
            }
            .font(.subheadline)
            .foregroundStyle(ChirpTheme.ink)
            .background(ChirpTheme.warning.opacity(0.12))
        }
        .sheet(isPresented: $showsDiagnostics) { ServiceDiagnosticsView(call: call) }
    }
}

struct DiagnosticsButton: View {
    @ObservedObject var call: CallController
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            MessageLabel("通话与登录诊断", systemImage: "waveform.path.ecg")
        }
        .messageHelp("通话与登录诊断")
        .accessibilityIdentifier("room-diagnostics")
        .sheet(isPresented: $presented) { ServiceDiagnosticsView(call: call) }
    }
}

struct ServiceDiagnosticsView: View {
    @Environment(ApplicationSession.self) private var application
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @ObservedObject var call: CallController
    @State private var page = UUID()
    private var feedback: ServiceFeedback { application.feedback }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let now = ContinuousClock.now
                Form {
                    deadlines(now)
                    admission(now)
                    group(now)
                    LocalAudioDiagnostics(call: call, audio: call.audio, now: now)
                    if let requestID = feedback.report?.requestID, !feedback.failed {
                        Section {
                            LabeledContent { Text(verbatim: requestID).font(.caption.monospaced()).textSelection(.enabled) }
                                label: { MessageText("诊断请求编号") }
                        }
                    }
                }
                .formStyle(.grouped).chirpForm()
            }
            .messageNavigationTitle("通话与登录诊断")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { feedback.refresh() } label: { MessageLabel("刷新", systemImage: "arrow.clockwise") }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 550, idealHeight: 660)
        #endif
        .privacySensitive()
        .onChange(of: phase, initial: true) { feedback.setVisible(page, phase == .active, diagnostics: true) }
        .onDisappear { feedback.setVisible(page, false, diagnostics: true) }
    }

    private func countdown(_ expiry: Int64?, now: ContinuousClock.Instant) -> LocalizedMessage {
        guard let expiry, let clock = feedback.report?.clock else { return "暂时未知" }
        let seconds = clock.remaining(until: expiry, at: now)
        return seconds == 0 ? "已到期" : "\(feedbackDuration(seconds, locale: locale))"
    }

    private func deadlines(_ now: ContinuousClock.Instant) -> some View {
        Section {
            if feedback.failed {
                MessageText("诊断刷新失败。已有倒计时按上次采样估算。").foregroundStyle(ChirpTheme.warning)
            } else if feedback.report == nil && application.login.session != nil {
                ProgressView()
            }
            let data = feedback.report?.diagnostics
            diagnosticRow("登录剩余时间", countdown(data?.credentialExpiresAt, now: now))
            diagnosticRow("设备证书剩余时间", countdown(data?.deviceExpiresAt, now: now))
        } header: { MessageText("登录与设备") }
        footer: { MessageText("登录到期前请安排重新登录。设备证书到期前，请在「个人设备」检查授权并安排重新登记。") }
    }

    private func admission(_ now: ContinuousClock.Instant) -> some View {
        Section {
            if let value = feedback.matchingAdmission(at: now) {
                diagnosticRow("本次入房剩余时间", countdown(value.expiresAt, now: now))
                diagnosticRow("附件连接", value.attachmentStream.title)
                diagnosticRow("预留或上传中", "\(String(value.uploads))")
                diagnosticRow("已暂停上传", "\(String(value.pausedUploads))")
                diagnosticRow("等待本机回执", "\(String(value.pendingDownloads))")
            } else if !call.hasSession {
                MessageText("尚未加入")
            } else {
                MessageText("暂时无法确认本次入房的服务端状态")
            }
        } header: { MessageText("本次入房与附件") }
    }

    @ViewBuilder private func group(_ now: ContinuousClock.Instant) -> some View {
        if call.hasSession {
            Section {
                diagnosticRow("本机通话", call.status)
                diagnosticRow("安全群组", call.verifiedGroupID == nil ? "等待有效的群组与媒体许可" : "群组已核验，媒体许可有效")
                if let current = call.verifiedGroupID, let info = call.roomPublicInformation,
                   info.groupID == current, info.isFresh(at: now) {
                    diagnosticRow("换钥进度", info.information.progress)
                    if let seconds = info.nextRotationSeconds(at: now) {
                        diagnosticRow("下次计划换钥", "\(feedbackDuration(seconds, locale: locale))")
                    } else {
                        diagnosticRow("下次计划换钥", "暂时未知")
                    }
                } else {
                    diagnosticRow("下次计划换钥", "暂时未知")
                }
            } header: { MessageText("加密与换钥详情") }
        }
    }
}

@MainActor private func diagnosticRow(_ title: LocalizedMessage, _ value: LocalizedMessage) -> some View {
    LabeledContent { MessageText(value).monospacedDigit().multilineTextAlignment(.trailing) }
        label: { MessageText(title) }
}

private extension PersonalDiagnostics.Stream {
    var title: LocalizedMessage {
        switch self {
        case .connected: "在线"
        case .grace: "短暂断开，仍在宽限期"
        case .disconnected: "已断开"
        case .unavailable: "不可用"
        case .unknown: "暂时未知"
        }
    }
}

private struct LocalAudioDiagnostics: View {
    @Environment(\.locale) private var locale
    @ObservedObject var call: CallController
    @ObservedObject var audio: CallAudioController
    let now: ContinuousClock.Instant
    @State private var devices = CallAudioSnapshot()

    var body: some View {
        Section {
            diagnosticRow("麦克风权限", permission)
            if call.hasSession {
                diagnosticRow("本机麦克风", call.isMuted ? "已静音" : "已开启")
                diagnosticRow("本机收听", call.isListening ? "正在收听" : "已暂停收听")
                if let interruption = call.audioInterruption { MessageText(interruption.status) }
            }
            diagnosticRow("输入设备", devices.inputName.isEmpty ? "暂时未知" : "\(devices.inputName)")
            diagnosticRow("输出设备", devices.outputName.isEmpty ? "暂时未知" : devices.outputTitle)
                .task(id: audio.devices) {
                    let snapshot = await audio.readDevices()
                    if !Task.isCancelled { devices = snapshot ?? CallAudioSnapshot() }
                }
        } header: { MessageText("本机声音") }

        if call.hasSession {
            let tracks = call.diagnosticTracks(at: now)
            Section {
                if tracks.isEmpty { MessageText("暂无可确认的接收音轨") }
                ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                    diagnosticRow("音轨 \(index + 1)", call.audioStatus(for: track.identity).title)
                    diagnosticRow("最近通过验证的语音", lastVoice(track))
                    diagnosticRow("累计丢包", track.packetsLost.flatMap { $0 >= 0 ? "\($0.formatted())" : nil } ?? "暂时未知")
                    diagnosticRow("抖动", jitter(track))
                }
            } header: { MessageText("本机语音接收") }
        }
    }

    private var permission: LocalizedMessage {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: "已允许"
        case .denied: "已拒绝"
        case .restricted: "受系统限制"
        case .notDetermined: "尚未请求"
        @unknown default: "暂时未知"
        }
    }

    private func lastVoice(_ track: CallTrackDiagnostic) -> LocalizedMessage {
        let current = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        guard let last = track.lastAuthenticatedVoiceNS, last <= current else { return "暂时未知" }
        let seconds = Int((current - last) / 1_000_000_000)
        return "\(feedbackDuration(seconds, locale: locale)) 前"
    }

    private func jitter(_ track: CallTrackDiagnostic) -> LocalizedMessage {
        guard let value = CallDiagnosticSample.boundedMetric(track.jitterMS) else { return "暂时未知" }
        return "\(value.formatted(.number.precision(.fractionLength(0...1)).locale(locale))) ms"
    }
}
