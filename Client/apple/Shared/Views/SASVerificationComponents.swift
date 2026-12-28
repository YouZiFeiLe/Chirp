import Accessibility
import SwiftUI

struct SASDecimalGroups: View {
    let decimals: [String]
    var roomStyle = false
    #if os(iOS)
    @ScaledMetric(relativeTo: .title) private var digitSize: CGFloat = 28
    #endif

    private var codeSize: CGFloat {
        #if os(iOS)
        roomStyle ? digitSize * 0.94 : digitSize
        #else
        roomStyle ? 31 : 30
        #endif
    }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 12) { groups(inRow: true) }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityIdentifier("sas-decimal-groups")
        #else
        ViewThatFits(in: .horizontal) {
            HStack(spacing: roomStyle ? 12 : 8) { groups(inRow: true) }
            VStack(spacing: 12) { groups(inRow: false) }
        }
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityIdentifier("sas-decimal-groups")
        #endif
    }

    private func groups(inRow: Bool) -> some View {
        ForEach(Array(decimals.enumerated()), id: \.offset) { index, value in
            VStack(spacing: 6) {
                MessageText("第 \(index + 1) 组")
                    .font(roomStyle ? .callout.weight(.medium) : .caption)
                    .foregroundStyle(ChirpTheme.secondary)
                Text(verbatim: value)
                    .font(.system(size: codeSize, weight: .semibold, design: .monospaced))
                    .foregroundStyle(roomStyle ? ChirpTheme.teal.ink : ChirpTheme.accent).textSelection(.enabled)
                    #if os(iOS)
                    .lineLimit(1).minimumScaleFactor(0.65)
                    // Stack the groups before reducing the size of a security code.
                    .fixedSize(horizontal: inRow, vertical: true)
                    #else
                    .fixedSize()
                    #endif
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 8)
            .background(roomStyle ? ChirpTheme.surface : ChirpTheme.hero, in: .rect(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ChirpTheme.separator, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .accessibilityElement(children: .ignore)
            .messageAccessibilityLabel("第 \(index + 1) 组安全码")
            .accessibilityValue(Text(verbatim: value.map(String.init).joined(separator: " ")))
        }
    }
}

extension DevicePairingSession.Phase {
    func roomTitle(incoming: Bool) -> LocalizedMessage {
        switch self {
        case .waiting: incoming ? "正在连接对方设备" : "等待对方接受邀请"
        case .comparing: "核对三组安全码"
        case .confirming: "等待对方确认"
        case .finalizing, .finished: "正在保存核验结果"
        case .cancelled: "核验已取消，可重新发起"
        }
    }

    var canCancelRoomVerification: Bool {
        switch self {
        case .waiting, .comparing, .confirming: true
        case .finalizing, .finished, .cancelled: false
        }
    }
}

#if os(macOS)
extension View {
    func macVerificationSheet() -> some View {
        macFittedSheet().interactiveDismissDisabled()
    }
}

struct MacRoomVerification: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let phase: DevicePairingSession.Phase
    let incoming: Bool
    let invitationID: Data
    let code: String?
    let deadline: ContinuousClock.Instant
    let peer: TrustedDevice
    let nickname: String?
    let platform: String
    @Binding var label: String
    let busy: Bool
    let confirm: (String) -> Void
    let reject: () -> Void
    let collapse: () -> Void
    let cancel: () -> Void
    @Environment(\.locale) private var locale

    @FocusState private var readingCode: Bool

    private var title: LocalizedMessage {
        if phase == .confirming { return "你已确认，等待对方确认" }
        if phase == .waiting && !incoming { return "等待好友接受邀请" }
        return phase.roomTitle(incoming: incoming)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ViewThatFits(in: .vertical) {
                details.fixedSize(horizontal: false, vertical: true)
                ScrollView { details }
            }
            .frame(maxHeight: 400)
            footer
        }
        .frame(width: 470)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(ChirpTheme.ink)
        .background(ChirpTheme.canvas)
        .privacySensitive()
        .onChange(of: title) { _, value in
            AccessibilityNotification.Announcement(value.localized(in: locale)).post()
        }
    }

    private var details: some View {
        VStack(spacing: 14) {
            if phase == .comparing, let code {
                SASDecimalGroups(decimals: code.split(separator: "-").map(String.init), roomStyle: true)
                    .focusable().focusEffectDisabled().focused($readingCode)
                    .onAppear { readingCode = true }
            }
            peerPanel
            if phase == .comparing, code != nil { decisions }
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }

    private var header: some View {
        HStack(spacing: 12) {
            if phase != .comparing {
                GullArtwork(pose: phase == .waiting ? .mail : .friends, size: 60)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    MessageText(title)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    if phase != .comparing && phase != .cancelled {
                        Image(systemName: "progress.indicator")
                            .font(.system(size: 15, weight: .semibold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(ChirpTheme.link)
                            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: !reduceMotion)
                            .frame(width: 26, height: 26)
                            .background(ChirpTheme.surface.opacity(0.95), in: .circle)
                            .accessibilityHidden(true)
                    }
                }
                if phase == .comparing {
                    Text("请读出每一位数字，包括开头的零。同房间的人也能听见。首次核验建议当面核对，或通过其他可信渠道核对。")
                        .font(.body).lineSpacing(2).foregroundStyle(ChirpTheme.secondary)
                } else if phase == .waiting && !incoming {
                    Text("等待回应期间无法核验其他设备。")
                        .font(.callout).lineSpacing(2).foregroundStyle(ChirpTheme.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 22).padding(.trailing, 106).padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
        .background { CoastalCover(daylight: .sail, textWidth: 342) }
    }

    private var peerPanel: some View {
        VStack(spacing: 12) {
            MacVerificationPeer(peer: peer, nickname: nickname, platform: platform)
            if phase == .waiting {
                Divider()
                HStack {
                    Text("邀请编号").foregroundStyle(ChirpTheme.secondary)
                    Spacer()
                    Text(verbatim: invitationID.prefix(6).hexString).font(.body.monospaced())
                        .textSelection(.enabled)
                }
            } else if phase == .comparing {
                Divider()
                FriendLabelField(text: $label, brief: true)
            }
        }
        .padding(14)
        .macPanel()
    }

    private var decisions: some View {
        let name = FriendDevice.normalizedLabel(label)
        return HStack(spacing: 12) {
            Button(role: .destructive, action: reject) {
                Label("数字不一致", systemImage: "xmark").frame(maxWidth: .infinity, minHeight: 36)
            }
            .macDestructiveAction()
            .accessibilityIdentifier("reject-verification")
            Button {
                if let name { confirm(name) }
            } label: {
                Label("三组数字一致", systemImage: "checkmark").frame(maxWidth: .infinity, minHeight: 36)
            }
            .macAction(.primary)
            .disabled(busy || name == nil)
            .accessibilityIdentifier("confirm-verification")
        }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if phase.canCancelRoomVerification {
                DeadlineLabel(deadline: deadline, purpose: .verification).fixedSize()
            }
            Spacer(minLength: 0)
            if phase.canCancelRoomVerification {
                Button(action: cancel) {
                    Text(phase == .waiting && !incoming ? "撤回邀请" : "取消核验").foregroundStyle(ChirpTheme.secondary)
                        .padding(.horizontal, 6).frame(minHeight: 30).contentShape(.rect)
                }
                .buttonStyle(.plain).chirpPlainHover()
                .messageHelp(phase == .waiting && !incoming ? "取消后可核验其他设备。" : "取消核验")
                .accessibilityIdentifier("cancel-verification")
            }
            Button("收起核验", systemImage: "chevron.down", action: collapse)
                .macAction(.neutral, compact: true)
                .keyboardShortcut(.cancelAction)
                .help("保留本次核验，可从房间继续。")
                .accessibilityHint("保留本次核验，可从房间继续。")
                .accessibilityIdentifier("collapse-verification")
        }
        .padding(.horizontal, 22).padding(.vertical, 12)
        .background(ChirpTheme.raised)
        .overlay(alignment: .top) { Divider().overlay(ChirpTheme.separator) }
    }
}

private struct MacVerificationPeer: View {
    let peer: TrustedDevice
    let nickname: String?
    let platform: String
    @State private var showingDetails = false

    var body: some View {
        let account = peer.account.prefix(6).hexString
        HStack(spacing: 12) {
            ProfileAvatar(name: nickname ?? "?", account: peer.account, size: 44)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let nickname {
                        Text(verbatim: nickname).lineLimit(1).truncationMode(.middle)
                            .help(Text(verbatim: nickname))
                    } else {
                        MessageText("账号 \(account)").lineLimit(1)
                    }
                    PlatformBadge(platform: platform)
                }
                .font(.system(size: 15, weight: .semibold))
                if nickname != nil {
                    ViewThatFits(in: .horizontal) {
                        MessageText("账号 \(account) · 昵称仅供参考").fixedSize()
                        VStack(alignment: .leading, spacing: 3) {
                            MessageText("账号 \(account)")
                            Text("昵称仅供参考")
                        }
                    }
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
                }
            }
            Spacer(minLength: 0)
            Button { showingDetails = true } label: {
                Label("设备信息", systemImage: "info.circle")
            }
            .macAction(.link, compact: true).fixedSize()
            .accessibilityLabel("设备信息与指纹").help("设备信息与指纹")
            .accessibilityIdentifier("verification-device-info")
            .popover(isPresented: $showingDetails, arrowEdge: .trailing) {
                DeviceReferences(peer: peer)
                    .padding(18).frame(width: 392)
                    .foregroundStyle(ChirpTheme.ink)
                    .background(ChirpTheme.raised)
                    .withPresentationPreferences()
            }
        }
    }
}
#endif
