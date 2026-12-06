import SwiftUI

extension EnvironmentValues {
    @Entry var roomIdentity: RoomIdentity? = nil
    @Entry var memberProfiles: MemberProfiles? = nil
}

extension CallController {
    var roomSummary: LocalizedMessage {
        if isConnected { return "\(members.count) 位成员在线" }
        if isBusy || hasSession { return status }
        return "私密语音 · 人数不限"
    }

    var microphoneSummary: LocalizedMessage {
        if !isMuted && !isConnected { return "麦克风暂停发送" }
        if isChangingMicrophone { return "正在更新麦克风" }
        return isMuted ? "麦克风已静音" : "麦克风已开启"
    }
}

extension AudioPreset {
    var shortTitle: LocalizedMessage { title }
}

struct RoomEmblem: View {
    var size: CGFloat = 56
    var prominent = true
    var systemImage = "waveform"

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(prominent ? ChirpTheme.onAccent : ChirpTheme.accent)
            .frame(width: size, height: size)
            .background(
                prominent ? ChirpTheme.accent : ChirpTheme.hero,
                in: .rect(cornerRadius: size * 0.32, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .strokeBorder(
                        prominent ? Color.white.opacity(0.14) : ChirpTheme.accent.opacity(0.18),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

struct IdentityAvatar: View {
    @Environment(\.memberProfiles) private var profiles
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let name: String
    let identity: String
    var size: CGFloat = 40
    var isSpeaking = false

    var body: some View {
        let colors = ChirpTheme.avatarColors(for: identity)
        Group {
            if let image = profiles?.image(for: identity) {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Text(String((profiles?.displayName(for: identity, fallback: name) ?? name).prefix(1)).uppercased())
                    .font(.system(size: size * 0.38, weight: .medium, design: .rounded))
                    .foregroundStyle(colors.ink)
            }
        }
            .frame(width: size, height: size)
            .background(colors.fill, in: .circle)
            .clipShape(.circle)
            .overlay {
                Circle()
                    .strokeBorder(colors.ink.opacity(0.14), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .overlay {
                ZStack {
                    Circle()
                        .strokeBorder(ChirpTheme.accent.opacity(isSpeaking ? 0.18 : 0), lineWidth: 5)
                        .padding(-6)
                    Circle()
                        .strokeBorder(ChirpTheme.accent.opacity(isSpeaking ? 1 : 0), lineWidth: 2)
                        .padding(-3.5)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isSpeaking)
                .allowsHitTesting(false)
            }
            .accessibilityHidden(true)
    }
}

struct MemberAvatar: View {
    @Environment(\.roomIdentity) private var room
    let member: CallMember
    var size: CGFloat = 40
    var allowsIdentityAction = true
    var body: some View {
        Group {
            if allowsIdentityAction, let room, let peer = room.remotePeer(for: member.id) {
                Button { room.presentVerification(peer) } label: {
                    avatar.frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }.buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: member.name)).messageAccessibilityHint("添加好友或核验当前设备")
                    .accessibilityIdentifier("member-identity-\(member.id)")
                    .help(Text("添加好友或核验当前设备"))
            } else { avatar }
        }
    }
    private var avatar: some View { IdentityAvatar(name: member.name, identity: member.id, size: size, isSpeaking: member.isSpeaking) }
}

struct MemberAudioStatus: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let member: CallMember

    private var microphoneTitle: LocalizedMessage {
        switch member.microphoneEnabled {
        case true: member.isSpeaking ? "正在讲话" : "麦克风已开启"
        case false: "麦克风已静音"
        case nil: "麦克风状态待同步"
        }
    }

    private var playbackTitle: LocalizedMessage {
        switch member.listening {
        case true: "房间收听已开启"
        case false: "房间收听已暂停"
        case nil: "收听状态待同步"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            indicator(microphoneTitle, symbol: member.isSpeaking ? "mic.and.signal.meter.fill" : "mic.fill",
                      offSymbol: "mic.slash.fill", enabled: member.microphoneEnabled)
                .symbolEffect(.variableColor, isActive: member.isSpeaking && !reduceMotion)
                .accessibilityIdentifier("member-microphone-state")
            indicator(playbackTitle, symbol: "speaker.wave.2.fill", offSymbol: "speaker.slash.fill", enabled: member.listening)
                .accessibilityIdentifier("member-listening-state")
        }
    }

    private func indicator(_ title: LocalizedMessage, symbol: String, offSymbol: String, enabled: Bool?) -> some View {
        Label {
            MessageText(title)
        } icon: {
            HStack(spacing: 1) {
                Image(systemName: enabled == false ? offSymbol : symbol)
                if enabled == nil { Image(systemName: "questionmark").imageScale(.small) }
            }
        }
        .foregroundStyle(enabled == true ? ChirpTheme.accent : ChirpTheme.secondary)
        .accessibilityElement(children: .ignore)
        .messageAccessibilityLabel(title)
        .messageHelp(title)
    }
}

struct MemberRow: View {
    let member: CallMember

    var body: some View {
        HStack(spacing: 14) {
            MemberAvatar(member: member)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(member.name).font(.body.weight(.medium)).foregroundStyle(ChirpTheme.ink)
                    if member.identityVerified { Image(systemName: "checkmark.shield.fill").foregroundStyle(ChirpTheme.accent).messageAccessibilityLabel("身份签名已核验") }
                }
                MemberAudioStatus(member: member).font(.caption).labelStyle(.iconOnly)
            }
            Spacer(minLength: 0)
            if member.isSpeaking {
                Image(systemName: "waveform").foregroundStyle(ChirpTheme.accent).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

struct MemberCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    let member: CallMember
    var canAdjustAudio = false
    var allowsIdentityAction = true
    var requiresVerification = false

    private var needsExplicitStatus: Bool { requiresVerification || !member.identityVerified }
    private var status: LocalizedMessage {
        requiresVerification ? "待你核验" : "等待身份核验"
    }
    private var statusTint: Color {
        requiresVerification ? ChirpTheme.roomVerificationInk : ChirpTheme.secondary
    }
    private var topGlowColor: Color {
        if requiresVerification { return ChirpTheme.roomVerificationSurface.opacity(0.55) }
        if member.isSpeaking { return ChirpTheme.accent.opacity(colorScheme == .dark ? 0.16 : 0.10) }
        if isHovered && canAdjustAudio { return ChirpTheme.accent.opacity(colorScheme == .dark ? 0.08 : 0.05) }
        return .clear
    }
    private var borderStroke: AnyShapeStyle {
        if requiresVerification {
            return AnyShapeStyle(ChirpTheme.roomVerificationInk.opacity(0.50))
        }
        if member.isSpeaking {
            return AnyShapeStyle(ChirpTheme.accent.opacity(0.82))
        }
        if isHovered && canAdjustAudio {
            return AnyShapeStyle(ChirpTheme.accent.opacity(0.45))
        }
        let isDark = colorScheme == .dark
        return AnyShapeStyle(
            LinearGradient(
                colors: [
                    isDark ? Color.white.opacity(0.09) : ChirpTheme.border.opacity(0.85),
                    ChirpTheme.border.opacity(isDark ? 0.65 : 0.55)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
    }
    private var borderWidth: CGFloat {
        if requiresVerification || member.isSpeaking { return 1.5 }
        if isHovered && canAdjustAudio { return 1.1 }
        return 0.85
    }

    var body: some View {
        VStack(spacing: 14) {
            MemberAvatar(member: member, size: 60, allowsIdentityAction: allowsIdentityAction)
                .padding(.top, 6)
            VStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(member.name)
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(ChirpTheme.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if member.identityVerified && !requiresVerification {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.caption)
                            .foregroundStyle(ChirpTheme.accent)
                            .messageAccessibilityLabel("身份签名已核验")
                    }
                }
                if needsExplicitStatus {
                    MessageLabel(status, systemImage: "exclamationmark.shield.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(statusTint)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            requiresVerification ? ChirpTheme.roomVerificationSurface : ChirpTheme.surfaceSubtle,
                            in: .capsule
                        )
                }
                MemberAudioStatus(member: member)
                    .font(.callout.weight(.semibold))
                    .labelStyle(.iconOnly)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        member.isSpeaking ? ChirpTheme.accent.opacity(0.13) : ChirpTheme.surfaceSubtle.opacity(0.78),
                        in: .capsule
                    )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 148)
        .padding(16)
        .background(ChirpTheme.surface, in: .rect(cornerRadius: ChirpTheme.Radius.card, style: .continuous))
        .background {
            if topGlowColor != .clear {
                RoundedRectangle(cornerRadius: ChirpTheme.Radius.card, style: .continuous)
                    .fill(
                        LinearGradient(colors: [topGlowColor, .clear], startPoint: .top, endPoint: .bottom)
                    )
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: ChirpTheme.Radius.card, style: .continuous)
                .strokeBorder(borderStroke, lineWidth: borderWidth)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            if canAdjustAudio {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isHovered ? ChirpTheme.accent : ChirpTheme.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        isHovered ? ChirpTheme.accent.opacity(0.12) : ChirpTheme.surfaceSubtle.opacity(0.75),
                        in: .circle
                    )
                    #if os(macOS)
                    .opacity(isHovered ? 1 : 0.55)
                    #endif
                    .padding(11)
                    .accessibilityHidden(true)
            }
        }
        .onHover { hovering in
            if canAdjustAudio { isHovered = hovering }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: member.isSpeaking)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
        .accessibilityElement(children: .combine)
    }
}

struct DirectoryMemberCard: View {
    let member: MemberInfo

    var body: some View {
        VStack(spacing: 16) {
            IdentityAvatar(name: member.displayName, identity: member.id, size: 56)
                .padding(.top, 4)
            VStack(spacing: 6) {
                Text(member.displayName)
                    .font(.system(.subheadline, design: .rounded, weight: .semibold))
                    .foregroundStyle(ChirpTheme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                MessageText("房间成员")
                    .font(.caption)
                    .foregroundStyle(ChirpTheme.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(ChirpTheme.surfaceSubtle.opacity(0.75), in: .capsule)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 142)
        .chirpSurface(padding: 16)
        .accessibilityElement(children: .combine)
    }
}

struct ConnectionStatusLabel: View {
    @ObservedObject var call: CallController
    var roomID: String? = nil
    private var preparing: Bool { call.preparingRoomID != nil && (roomID == nil || roomID == call.preparingRoomID) }

    var body: some View {
        Label {
            MessageText(preparing ? call.preparationStatus : call.status)
        } icon: {
            if preparing && call.normalJoinConfirmation != nil {
                Image(systemName: "questionmark.circle")
            } else if call.canResumeAudio {
                Image(systemName: "pause.circle")
            } else if call.phase == .verifying {
                Image(systemName: "exclamationmark.shield")
            } else if preparing || call.isBusy || (call.hasSession && !call.isConnected) {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(call.isConnected ? ChirpTheme.accent : ChirpTheme.secondary.opacity(0.6))
                    .frame(width: 6, height: 6)
            }
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(call.isConnected ? ChirpTheme.accent : ChirpTheme.secondary)
        .accessibilityElement(children: .combine)
    }
}

struct CallNotice: View {
    let message: ClientFailure

    var body: some View {
        Label { FailureText(message) } icon: { Image(systemName: "exclamationmark.circle.fill") }
            .font(.callout)
            .foregroundStyle(ChirpTheme.danger)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(ChirpTheme.danger.opacity(0.08), in: .rect(cornerRadius: ChirpTheme.Radius.control))
            .textSelection(.enabled)
            .accessibilityIdentifier("call-error")
    }
}

struct CallControlsView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.passwordRoom) private var passwordRoom
    #if DEBUG
    @Environment(\.chirpDesignPreview) private var isDesignPreview
    #endif
    @ObservedObject var call: CallController
    let room: RoomOverview
    #if os(macOS)
    let showAudioSettings: () -> Void
    #endif

    private var layout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        Group {
            if call.currentRoomID == room.roomID && (!call.isBusy || !call.isMuted || call.audioInterruption != nil) {
                #if os(macOS)
                MacRoomCallActions(call: call, showAudioSettings: showAudioSettings)
                #else
                standardControls { sessionButtons }
                    .labelStyle(RoomCallLabelStyle())
                #endif
            } else {
                VStack(spacing: 8) {
                    if call.preparingRoomID == room.roomID { JoinWaitDetails(call: call) }
                    standardControls { entryButtons }
                }
            }
        }
    }

    private func standardControls<Controls: View>(@ViewBuilder _ controls: () -> Controls) -> some View {
        GlassEffectContainer(spacing: 10) {
            layout { controls() }
                .controlSize(.large)
                .buttonBorderShape(.capsule)
        }
        #if DEBUG
        .disabled(isDesignPreview)
        #endif
    }

    @ViewBuilder private var entryButtons: some View {
        if call.preparingRoomID == room.roomID {
            #if os(iOS)
            progressBadge(call.preparationStatus)
            #endif
            Button(action: call.cancelPreparation) {
                MessageLabel("取消连接", systemImage: "xmark").modifier(CallControlLabelStyle())
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("cancel-join")
        } else if call.isBusy {
            #if os(iOS)
            progressBadge(call.status)
            #endif
            Button(action: call.leave) {
                MessageLabel("取消连接", systemImage: "xmark").modifier(CallControlLabelStyle())
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("cancel-join")
        } else {
            Button(action: requestJoin) {
                MessageLabel(room.passwordRequired ? "输入密码加入" : call.hasSession ? "切换到此房间" : "加入语音",
                             systemImage: room.passwordRequired ? "lock.fill" : "phone.fill").modifier(CallControlLabelStyle())
                    .modifier(ChirpProminentLabelStyle())
            }
            .buttonStyle(.glassProminent)
            .tint(ChirpTheme.accent)
            .disabled(call.maintenanceActive || call.isChangingAudioPreset || call.preparingRoomID != nil)
            .accessibilityIdentifier("join-call")
            .keyboardShortcut(.return, modifiers: .command)
        }
    }

    #if os(iOS)
    private func progressBadge(_ status: LocalizedMessage) -> some View {
        HStack(spacing: 10) {
            if call.preparingRoomID == room.roomID && call.normalJoinConfirmation != nil {
                Image(systemName: "questionmark.circle")
            } else {
                ProgressView().controlSize(.small)
            }
            MessageText(status).font(.callout)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 48)
        .glassEffect(.regular, in: .capsule)
    }

    @ViewBuilder private var sessionButtons: some View {
        if call.audioInterruption != nil {
            Button(action: call.resumeAudio) {
                MessageLabel("恢复音频", systemImage: "speaker.wave.2")
            }
            .buttonStyle(.glass)
            .disabled(!call.canResumeAudio)
            .accessibilityIdentifier("resume-call-audio")
        } else {
            Button(action: call.toggleMute) {
                MessageLabel(call.isMuted ? "打开麦克风" : "关闭麦克风",
                             systemImage: call.isMuted ? "mic.slash.fill" : "mic.fill")
            }
            .buttonStyle(.glass)
            .disabled(!call.canToggleMicrophone)
            .accessibilityIdentifier("toggle-microphone")
            .messageAccessibilityValue(call.microphoneSummary)
            .keyboardShortcut("m", modifiers: [.command, .shift])
        }

        RoomAudioOutputButton(audio: call.audio)
            .disabled(call.isChangingMicrophone || call.isChangingAudioPreset)

        Button(role: .destructive, action: call.leave) {
            MessageLabel("离开语音", systemImage: "phone.down.fill")
        }
        .buttonStyle(.glassProminent)
        .tint(ChirpTheme.danger)
        .accessibilityIdentifier("leave-call")
        .keyboardShortcut("l", modifiers: [.command, .shift])
    }
    #endif

    private func requestJoin() {
        guard !call.maintenanceActive else { return }
        let target = room
        if target.passwordRequired { passwordRoom.wrappedValue = target; return }
        Task {
            do { try await call.startJoin(room: target) }
            catch let error as APIError where error.needsRoomPassword { passwordRoom.wrappedValue = target }
            catch { call.reportJoinError(error) }
        }
    }
}

struct RoomCallLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 4) {
            configuration.icon.font(.title3.weight(.medium)).frame(minHeight: 19)
            configuration.title.font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: dynamicTypeSize.isAccessibilitySize)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 4)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 48)
        .contentShape(.rect)
    }
}

private struct CallControlLabelStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        content.font(.body.weight(.medium)).frame(minWidth: 108, minHeight: 28)
        #else
        content.font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 30)
        #endif
    }
}

#Preview("成员状态") {
    VStack(spacing: 24) {
        MemberRow(member: CallMember(id: "1", name: "小林", microphoneEnabled: true, speaking: true, listening: true))
        MemberRow(member: CallMember(id: "2", name: "Alex", microphoneEnabled: false, speaking: false, listening: false))
        MemberCard(member: CallMember(id: "3", name: "阿远", microphoneEnabled: true, speaking: false, listening: nil))
    }
    .padding(32)
    .frame(width: 340)
}

struct DirectoryMemberRow: View {
    let member: MemberInfo
    var body: some View {
        HStack(spacing: 12) {
            IdentityAvatar(name: member.displayName, identity: member.id, size: 36)
            Text(member.displayName).font(.body).foregroundStyle(ChirpTheme.ink)
        }
            .padding(.vertical, 7)
            .accessibilityElement(children: .combine)
    }
}
