import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import Accessibility
#endif

private struct PairingImageExport: Transferable {
    weak var pairing: DevicePairingSession?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            guard let pairing = item.pairing else { throw ClientFailure(.verificationEnded) }
            return try await pairing.pairingPNG()
        }
    }
}

struct VerificationQR: View {
    let value: String

    private var image: Image? {
        guard let png = try? DevicePairingImages.png(value) else { return nil }
        #if os(iOS)
        guard let image = UIImage(data: png) else { return nil }
        return Image(uiImage: image)
        #else
        guard let image = NSImage(data: png) else { return nil }
        return Image(nsImage: image)
        #endif
    }

    var body: some View {
        if let image {
            image.interpolation(.none).resizable().scaledToFit()
                .frame(maxWidth: 256, maxHeight: 256)
                .padding(14)
                .background(.white, in: .rect(cornerRadius: 20, style: .continuous))
                .shadow(color: ChirpTheme.shadow, radius: 12, y: 4)
                .accessibilityLabel("核验二维码")
                .privacySensitive()
        } else {
            FailureText(ClientFailure(.qrGenerationFailed)).foregroundStyle(ChirpTheme.danger.foreground)
        }
    }
}

struct SASVerificationView: View {
    let app: ApplicationSession
    let pairing: DevicePairingSession
    #if os(iOS)
    @Environment(\.locale) private var locale
    @State private var verificationPosition = ScrollPosition()
    @State private var codesVisible = true
    #endif
    @State private var exporting = false
    @State private var exportResult: Bool?

    var body: some View {
        #if os(macOS)
        if let request = pairing.request {
            let nickname = app.profileName(request.account)
            MacRoomVerification(
                phase: pairing.phase, incoming: request.invitationID != nil,
                invitationID: pairing.id, code: pairing.code, deadline: pairing.deadline,
                peer: request.room.peer, nickname: nickname, platform: app.call?.platform(request.room.peerEntry) ?? "",
                label: Binding(get: { pairing.roomLabelDraft ?? nickname ?? "" },
                               set: { pairing.roomLabelDraft = $0 }),
                busy: app.busy,
                confirm: { app.confirmVerification(pairing, label: $0) },
                reject: { app.rejectVerification(pairing) },
                collapse: { app.pairingCollapsed = true },
                cancel: {
                    guard pairing.phase.canCancelRoomVerification else { return }
                    app.stopPairing(pairing)
                }
            )
            .id(ObjectIdentifier(pairing))
            .environment(app)
            .safeAreaInset(edge: .top, spacing: 0) { macFailure }
            .macVerificationSheet()
            .withPresentationPreferences()
        } else {
            standardVerification
                .macVerificationSheet()
                .withPresentationPreferences()
        }
        #else
        standardVerification
        #endif
    }

    private var standardVerification: some View {
        NavigationStack {
            ScrollView {
                #if os(iOS)
                let spacing: CGFloat = pairing.phase == .comparing
                    && (pairing.candidateID == nil || app.replacingFingerprint != nil) ? 12 : 18
                #else
                let spacing: CGFloat = 12
                #endif
                VStack(alignment: .leading, spacing: spacing) {
                    if pairing.isDevicePairing { NetworkClockNotice(clock: app.networkClock) }
                    #if os(iOS)
                    if let request = pairing.request {
                        roomHeading(request)
                    }
                    #endif
                    if let code = pairing.code, pairing.request == nil || pairing.phase == .comparing {
                        comparison(code)
                    } else {
                        if let qr = pairing.qr, pairing.phase == .waiting {
                            Text("请用已登录的设备扫描此二维码").font(.title2.bold())
                                .foregroundStyle(ChirpTheme.ink).accessibilityAddTraits(.isHeader)
                                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            #if os(macOS)
                            Text("在已登录设备的账号设置中选择「授权新设备」。")
                                .foregroundStyle(ChirpTheme.secondary)
                                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            #else
                            Text("在那台设备上打开「我的」，选择「授权新设备」。")
                                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                                .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            #endif
                            VerificationQR(value: qr).frame(maxWidth: .infinity)
                                #if os(macOS)
                                .frame(height: 270)
                                #endif
                            Button {
                                guard pairing.phase == .waiting, .now < pairing.deadline else { return }
                                exportResult = nil
                                exporting = true
                            } label: {
                                Label("保存配对码为 PNG", systemImage: "square.and.arrow.down")
                            }
                            #if os(macOS)
                            .macSecondaryAction()
                            .frame(maxWidth: .infinity)
                            #else
                            .buttonStyle(ChirpButtonStyle(shape: RoundedRectangle(cornerRadius: 13), tone: .secondary,
                                                         fullSize: true, compact: app.signedIn, outlined: !app.signedIn))
                            #endif
                            .accessibilityIdentifier("export-device-pairing-png")
                            Label("图片仅供你自己的已登录设备使用，配对结束后失效。两台设备仍需核对三组数字。", systemImage: "lock.shield")
                                .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let exportResult {
                                if exportResult {
                                    Label("配对码图片已保存", systemImage: "checkmark.circle")
                                        .foregroundStyle(ChirpTheme.success.foreground)
                                        .accessibilityIdentifier("pairing-image-saved")
                                } else {
                                    Label("未能保存图片，请检查保存位置后重试。", systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(ChirpTheme.danger.foreground)
                                }
                            }
                        }
                        #if os(iOS)
                        if let request = pairing.request {
                            roomPeer(request)
                        } else if pairing.qr == nil {
                            waitingForDevice
                        } else {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small).tint(ChirpTheme.accent)
                                Text("等待对方设备")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ChirpTheme.secondary)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        #else
                        if pairing.qr == nil {
                            waitingForDevice
                        } else {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("等待扫码…")
                            }
                            .foregroundStyle(ChirpTheme.secondary)
                            .frame(maxWidth: .infinity)
                        }
                        #endif
                    }
                }
                .foregroundStyle(ChirpTheme.ink)
                .frame(maxWidth: 500, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollDismissesKeyboard(.interactively)
            .background(ChirpTheme.canvas)
            #if os(iOS)
            .navigationTitle(verificationTitle)
            .toolbarBackground(ChirpTheme.canvas, for: .navigationBar)
            .toolbarBackground(codesVisible ? .automatic : .visible, for: .navigationBar)
            .scrollPosition($verificationPosition)
            .safeAreaInset(edge: .bottom) {
                if let failure = app.bannerFailure {
                    PhoneFailureTray(failure: failure) { app.failure = nil }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if pairing.request != nil {
                    HStack {
                        if pairing.phase.canCancelRoomVerification {
                            if pairing.request?.invitationID != nil {
                                // Invitations don't include their issue time. A recipient's local
                                // timeout starts at acceptance and can outlast the server exchange.
                                Label("发出后 10 分钟内有效", systemImage: "clock")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(ChirpTheme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                DeadlineLabel(deadline: pairing.deadline, purpose: .verification)
                            }
                        }
                        Spacer(minLength: 6)
                        collapse
                    }
                    .phoneFooter()
                } else {
                    DeadlineLabel(deadline: pairing.deadline, purpose: .verification)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .background(ChirpTheme.canvas)
                }
            }
            .toolbar {
                // Keep the figures available when editing the note or checking a long fingerprint.
                if !codesVisible, pairing.phase == .comparing, let code = pairing.code {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            if let peer = pairing.friend {
                                HStack(spacing: 5) {
                                    if let name = app.profileName(peer.account), !name.isEmpty {
                                        Text(verbatim: name).truncationMode(.tail)
                                    }
                                    Text(verbatim: peer.account.prefix(6).hexString).monospaced()
                                        .layoutPriority(1)
                                }
                                .font(.caption).foregroundStyle(ChirpTheme.secondary)
                                .lineLimit(1)
                            }
                            Text(verbatim: code.replacingOccurrences(of: "-", with: "  "))
                                .font(.system(.headline, design: .monospaced))
                                .lineLimit(1).minimumScaleFactor(0.8)
                                .foregroundStyle(ChirpTheme.teal.ink)
                                .accessibilityLabel(Text(verbatim: code).speechSpellsOutCharacters())
                        }
                        .privacySensitive()
                    }
                }
                if pairing.request == nil || pairing.phase.canCancelRoomVerification {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", role: .cancel) { app.stopPairing(pairing) }
                            .accessibilityLabel("取消核验")
                            .accessibilityIdentifier("cancel-verification")
                    }
                }
            }
            #else
            .navigationTitle(verificationTitle)
            .safeAreaInset(edge: .top, spacing: 0) { macFailure }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: 10) {
                    DeadlineLabel(deadline: pairing.deadline, purpose: .verification)
                    Spacer(minLength: 0)
                    cancelDevicePairing
                }
                .macSheetFooter()
            }
            #endif
        }
        .fileExporter(isPresented: $exporting, item: PairingImageExport(pairing: pairing), contentTypes: [.png],
                      defaultFilename: "Chirp-pairing.png") { result in
            switch result {
            case .success: exportResult = true
            case .failure: exportResult = false
            }
        } onCancellation: {
            exportResult = nil
        }
        .onChange(of: pairing.phase) { exporting = false; exportResult = nil }
        #if os(macOS)
        .frame(width: 556, height: deviceSheetHeight)
        #else
        .presentationDetents(verificationHeights)
        .presentationDragIndicator(.visible)
        #endif
    }

    #if os(macOS)
    private var deviceSheetHeight: CGFloat {
        if pairing.code == nil { return pairing.qr == nil ? 376 : 598 }
        if pairing.phase != .comparing { return 406 }
        if app.replacingFingerprint != nil { return 600 }
        return pairing.candidateID == nil ? 532 : 442
    }

    @ViewBuilder private var macFailure: some View {
        if let failure = app.bannerFailure {
            MacInlineNotice { ChirpFailureNotice(failure) { app.failure = nil } }
        }
    }

    private var cancelDevicePairing: some View {
        Button("取消核验", role: .cancel) { app.stopPairing(pairing) }
            .accessibilityIdentifier("cancel-verification")
    }
    #endif

    private var verificationTitle: LocalizedStringKey {
        if pairing.request != nil { return "好友核验" }
        if app.replacingFingerprint != nil { return "替换暂存身份" }
        return pairing.candidateID == nil ? "授权新设备" : "配对这台设备"
    }

    #if os(iOS)
    private var verificationHeights: Set<PresentationDetent> {
        if pairing.request != nil {
            if pairing.phase == .waiting { return [.height(634), .large] }
            return pairing.phase == .comparing ? [.large] : [.height(512), .large]
        }
        if pairing.code != nil {
            if app.replacingFingerprint != nil { return [.height(742), .large] }
            if pairing.phase != .comparing { return [.height(524), .large] }
            return [.height(pairing.candidateID == nil ? 742 : 700), .large]
        }
        return pairing.qr == nil ? [.height(416), .large] : [.height(742), .large]
    }

    #endif

    private var waitingForDevice: some View {
        VStack(spacing: 16) {
            GullArtwork(pose: .laptop, size: 90)
                .accessibilityHidden(true)
            Text("等待对方设备")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("请保持两台设备在线。连接后，两块屏幕会显示三组安全码。")
                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView().tint(ChirpTheme.accent).padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }

    #if os(iOS)
    private func roomHeading(_ request: VerificationOptions.Request) -> some View {
        let comparing = pairing.phase == .comparing
        let title: LocalizedMessage = pairing.phase == .confirming
            ? "你已确认，等待对方确认"
            : pairing.phase.roomTitle(incoming: request.invitationID != nil)
        return PhoneCoastalHeading(scene: .sail, compact: comparing) {
            HStack(spacing: 10) {
                if !comparing { GullArtwork(pose: pairing.phase == .waiting ? .mail : .friends, size: 60) }
                VStack(alignment: .leading, spacing: 8) {
                    MessageText(title)
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if !comparing && pairing.phase != .cancelled {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("room-verification-status")
        .onChange(of: title) { _, value in
            // The previous step may have been scrolled deep into an expanded fingerprint.
            if comparing { verificationPosition.scrollTo(edge: .top) }
            AccessibilityNotification.Announcement(value.localized(in: locale)).post()
        }
    }

    private func roomPeer(_ request: VerificationOptions.Request) -> some View {
        PhoneVerificationPeerCard(peer: request.room.peer, nickname: app.profileName(request.account),
                                  platform: app.call?.platform(request.room.peerEntry) ?? "") {
            if pairing.phase == .waiting {
                Divider()
                PhoneReferenceValue(title: "邀请编号", value: pairing.id.hexString, size: .compact)
                if request.invitationID == nil {
                    Text("等待回应期间无法核验其他设备。取消即可撤回邀请。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                }
            }
        }
    }

    private var collapse: some View {
        Button("收起核验", systemImage: "chevron.down") { app.pairingCollapsed = true }
            .phoneAction(.neutral)
            .accessibilityHint("保留本次核验，可从房间继续。")
            .accessibilityIdentifier("collapse-verification")
    }
    #endif

    #if os(iOS)
    @ViewBuilder private var comparisonIdentity: some View {
        Text(verbatim: pairing.api.site.authority).privacySensitive()
        if pairing.phase == .comparing, let account = pairing.pairingAccount {
            PhoneAccountPrefix(value: account.prefix(6).hexString)
                .monospaced().privacySensitive()
        }
    }
    #endif

    @ViewBuilder private func comparison(_ code: String) -> some View {
        if pairing.request == nil {
            #if os(iOS)
            if app.replacingFingerprint != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { comparisonIdentity }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { comparisonIdentity }
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(ChirpTheme.secondary)
            } else {
                PhoneCoastalHeading(scene: .sail) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(pairing.phase == .comparing ? "核对三组安全码" : "等待对方确认")
                            .font(.system(.title2, design: .rounded, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Group { comparisonIdentity }
                            .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                    }
                }
            }
            #else
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(pairing.phase == .comparing ? "核对三组安全码" : "等待另一台设备确认")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    if pairing.phase != .comparing {
                        ProgressView().controlSize(.small).accessibilityHidden(true)
                    }
                }
                HStack(spacing: 12) {
                    Label {
                        Text(verbatim: pairing.api.site.authority).lineLimit(1).truncationMode(.middle)
                    } icon: { Image(systemName: "lock.fill") }
                    if let account = pairing.pairingAccount {
                        MessageText("账号 \(account.prefix(6).hexString)").monospaced()
                    }
                }
                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                .privacySensitive()
            }
            #endif
        }
        if pairing.friend != nil {
            Text("逐组核对，开头的零也要读。在房内念出数字时，其他人也能听见。首次核验请优先当面或通过独立可信的渠道核对。")
                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            if pairing.phase == .comparing {
                Text(app.replacingFingerprint == nil
                     ? "逐组核对两台设备上的数字，包括开头的零。如有差异，选「数字不一致」。"
                     : "请再次逐组核对数字，包括开头的零。")
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                #if os(macOS)
                Label("本机已确认数字一致", systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.success.foreground)
                #else
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("已确认数字一致，请等待另一台设备确认。")
                        .font(.callout.weight(.medium))
                }
                .foregroundStyle(ChirpTheme.accent)
                #endif
            }
        }
        SASDecimalGroups(decimals: code.split(separator: "-").map(String.init), roomStyle: pairing.request != nil)
            .privacySensitive()
            #if os(iOS)
            // Once the numbers move into the navigation bar, avoid showing
            // a second cut-off row immediately below it.
            .opacity(codesVisible || pairing.phase != .comparing ? 1 : 0)
            .onScrollVisibilityChange(threshold: 0.55) { visible in
                codesVisible = visible
            }
            #endif
        if pairing.isDevicePairing && pairing.candidateID == nil && pairing.phase == .comparing {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text("仅授权你自己的设备").fontWeight(.semibold)
                    Text("确认后，新设备可以登录你的账号。")
                }
            } icon: { Image(systemName: "lock.shield") }
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).chirpNotice(ChirpTheme.warning)
        }
        if pairing.friend == nil {
            Group {
                #if os(macOS)
                if pairing.phase == .comparing {
                    Text("新设备保存成功前，请保持两台设备在线。取消或超时后，到「个人设备」核对登记结果。")
                }
                #else
                Text("新设备保存成功前，请保持两台设备在线。取消或超时后，到「个人设备」核对登记结果。")
                #endif
            }
            .font(.callout).foregroundStyle(ChirpTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        let mentionReplacement = pairing.candidateID != nil && app.replacingFingerprint == nil
        if mentionReplacement {
            Text("如果本机已有同账号身份，新身份登录并通过授权核验后会替换它。")
                .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        if pairing.phase == .comparing {
            VerificationConfirmation(app: app, pairing: pairing,
                                     label: pairing.roomLabelDraft ?? pairing.friend.flatMap { app.profileName($0.account) } ?? "")
                .id(ObjectIdentifier(pairing))
        } else if pairing.request == nil {
            #if os(macOS)
            Label("新设备保存成功前，请保持两台设备在线。取消或超时后，到「个人设备」核对登记结果。",
                  systemImage: "info.circle")
                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        }
    }
}

struct DeadlineLabel: View {
    enum Purpose { case verification, confirmation, join }
    let deadline: ContinuousClock.Instant
    let purpose: Purpose

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let seconds = max(0, remaining.seconds + (remaining.attoseconds > 0 ? 1 : 0))
            let clock = String(format: "%lld:%02lld", seconds / 60, seconds % 60)
            let message: LocalizedMessage = switch purpose {
            case .verification: "核验剩余 \(clock)"
            case .confirmation: "确认剩余 \(clock)"
            case .join: "申请剩余 \(clock)"
            }
            MessageLabel(message, systemImage: "clock")
                .font(.callout.monospacedDigit())
                #if os(iOS)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityShowsLargeContentViewer()
                #endif
                .foregroundStyle(seconds <= 30 ? ChirpTheme.warning.foreground : ChirpTheme.secondary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(seconds <= 30 ? ChirpTheme.warning.background : ChirpTheme.surfaceSubtle, in: .capsule)
                .overlay { Capsule().strokeBorder(seconds <= 30 ? ChirpTheme.warning.border : ChirpTheme.separator) }
        }
    }
}

private extension ApplicationSession {
    func confirmVerification(_ pairing: DevicePairingSession, label: String?, replacing: Data? = nil) {
        run {
            guard self.pairing === pairing else { return }
            try await self.confirmPairing(friendLabel: label, replacing: replacing)
        }
    }

    func rejectVerification(_ pairing: DevicePairingSession) {
        guard self.pairing === pairing, pairing.phase == .comparing else { return }
        stopPairing(pairing)
        failure = ClientFailure(.verificationMismatch)
    }
}

#if os(iOS)
struct PhoneVerificationPeerCard<Content: View>: View {
    let peer: TrustedDevice
    let nickname: String?
    let platform: String
    @ViewBuilder let content: Content

    var body: some View {
        let account = peer.account.prefix(6).hexString
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ProfileAvatar(name: nickname ?? "?", account: peer.account, size: 44)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        if let nickname {
                            Text(verbatim: nickname).lineLimit(1).truncationMode(.middle)
                        } else {
                            PhoneAccountPrefix(value: account).monospaced()
                        }
                        PlatformBadge(platform: platform)
                    }
                    .font(.headline).foregroundStyle(ChirpTheme.ink)
                    if nickname != nil {
                        MessageText("账号 \(account) · 昵称仅供参考")
                            .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            content
            DisclosureGroup {
                DeviceReferences(peer: peer).padding(.top, 8)
            } label: {
                Label("设备信息与指纹", systemImage: "touchid").font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("verification-device-info")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).phonePanel().privacySensitive()
    }
}
#endif

private struct VerificationConfirmation: View {
    let app: ApplicationSession
    let pairing: DevicePairingSession
    @State var label: String
    @State private var numbersChecked = false

    var body: some View {
        let friend = pairing.friend
        let name = friend == nil ? nil : FriendDevice.normalizedLabel(label)
        #if os(iOS)
        if let friend {
            let platform = pairing.request.flatMap { app.call?.platform($0.room.peerEntry) }
            PhoneVerificationPeerCard(peer: friend, nickname: app.profileName(friend.account),
                                      platform: platform ?? "") {
                Divider()
                FriendLabelField(text: $label, brief: true)
                    .onChange(of: label) { if pairing.request != nil { pairing.roomLabelDraft = label } }
                if let nickname = app.profileName(friend.account), !nickname.isEmpty, label != nickname {
                    Button("填入对方昵称", systemImage: "text.badge.plus") { label = nickname }
                        .phoneAction(.neutral, expand: true)
                        .disabled(app.busy)
                        .accessibilityIdentifier("use-friend-nickname")
                }
            }
        }
        #endif
        let replacing = app.replacingFingerprint
        if let replacing { PendingIdentityWarning(fingerprint: replacing) }
        let grantsAccess = pairing.isDevicePairing && pairing.candidateID == nil
        let needsCheck = grantsAccess || replacing != nil
        if needsCheck {
            Toggle("两台设备的三组数字完全一致", isOn: $numbersChecked)
                #if os(macOS)
                .toggleStyle(MacAcknowledgementStyle())
                #endif
                .font(.callout.weight(.semibold))
                .tint(ChirpTheme.accent)
                .frame(minHeight: 44)
                .disabled(app.busy)
                .accessibilityIdentifier("device-code-match")
                .onChange(of: pairing.code) { numbersChecked = false }
                .onChange(of: replacing) { numbersChecked = false }
        }
        let awaitingCheck = needsCheck && !numbersChecked
        let title: LocalizedStringKey = if replacing != nil { "替换暂存身份" }
            else if grantsAccess { "授权新设备登录" }
            else { "三组数字一致，接收身份" }
        let confirm = Button {
            app.confirmVerification(pairing, label: name, replacing: replacing)
        } label: {
            #if os(macOS)
            Label(title, systemImage: "checkmark")
            #else
            if friend != nil && replacing == nil {
                Label("三组数字一致", systemImage: "checkmark")
            } else {
                Text(title).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
            }
            #endif
        }
        .controlSize(.large)
        .disabled(app.busy || awaitingCheck || (friend != nil && name == nil)
                  || (pairing.isDevicePairing && app.networkClock.status != .ready))
        .accessibilityIdentifier("confirm-verification")
        let reject = Button(role: .destructive) {
            app.rejectVerification(pairing)
        } label: {
            #if os(macOS)
            Label("数字不一致", systemImage: "xmark")
            #else
            if friend != nil { Label("数字不一致", systemImage: "xmark") }
            else { Text("数字不一致").frame(maxWidth: .infinity) }
            #endif
        }
        .accessibilityIdentifier("reject-verification")
        #if os(macOS)
        LoginActions(centered: true) {
            reject.macStandardAction()
            confirm.macAction(replacing == nil ? .primary : .danger)
        }
        #else
        if friend != nil || replacing != nil {
            PhoneGridLayout {
                reject.phoneAction(replacing == nil ? .quietDanger : .secondary, expand: true)
                confirm.phoneAction(replacing == nil ? .primary : .danger, expand: true)
            }
        } else {
            VStack(spacing: 10) {
                confirm.chirpPrimaryAction(destructive: replacing != nil)
                reject.phoneAction(.quietDanger, expand: true)
            }
        }
        #endif
    }
}
