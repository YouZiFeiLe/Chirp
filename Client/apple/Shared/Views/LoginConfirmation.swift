import SwiftUI

private struct LoginReviewHeader: View {
    let title: LocalizedStringKey
    var approved = false
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif

    var body: some View {
        Group {
            if approved {
                Label(title, systemImage: "checkmark.seal.fill")
                    .foregroundStyle(ChirpTheme.success.foreground)
            } else {
                Text(title).foregroundStyle(ChirpTheme.ink)
            }
        }
        .font(.title2.bold())
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 22)
        #if os(iOS)
        .padding(.vertical, 14)
        #endif
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
        .background {
            CoastalCover(daylight: .sail, textWidth: 224)
                #if os(iOS)
                .opacity(typeSize.isAccessibilitySize ? 0.25 : 1)
                #endif
        }
    }
}

private struct LoginReviewScroll<Details: View, Actions: View>: View {
    let header: LoginReviewHeader
    let preferredHeight: CGFloat
    @ViewBuilder let details: () -> Details
    @ViewBuilder let actions: () -> Actions
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    #endif

    // In landscape or at accessibility sizes, fixed controls can cover the identity details.
    private var scrollEverything: Bool {
        #if os(iOS)
        heightClass == .compact || typeSize.isAccessibilitySize
        #else
        false
        #endif
    }

    private var footer: some View {
        LoginActions { actions() }
            #if os(macOS)
            .macSheetFooter()
            #else
            .phoneFooter()
            #endif
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if scrollEverything { header }
                details()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #if os(macOS)
                    .padding(.horizontal, 22).padding(.vertical, 16)
                    #else
                    .padding(22)
                    #endif
                    .privacySensitive()
                if scrollEverything { footer }
            }
        }
        #if os(iOS)
        .scrollBounceBehavior(.basedOnSize)
        .presentationDragIndicator(.visible)
        .presentationDetents(typeSize < .xxLarge && !scrollEverything
                             ? [.height(preferredHeight), .large] : [.large])
        #endif
        .safeAreaInset(edge: .top, spacing: 0) {
            if !scrollEverything { header }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !scrollEverything { footer }
        }
    }
}

struct LoginIdentitySummary: View {
    let identity: LoginIdentity
    let recent: SavedSignIn?
    var size: CGFloat = 48
    var showsPendingAccount = false
    var previous: LoginIdentity? = nil

    private var name: String? {
        // Recovery carries no nickname. Reuse the previous local name only
        // for the same account in this server's list of sign-in choices.
        if identity.pending, !identity.registering, !identity.pairing,
           let previous, !previous.pending, previous.pin.account == identity.pin.account {
            return previous.name
        }
        return identity.name ?? saved?.name
    }

    private var saved: SavedSignIn? {
        guard !identity.pending, recent?.pin == identity.pin else { return nil }
        return recent
    }

    @ViewBuilder private var label: some View {
        if let name {
            Text(verbatim: name)
        } else if identity.pairing {
            Text("已配对的设备")
        } else if identity.pending {
            Text("恢复账号")
        } else {
            Text("已保存的身份")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            if let saved {
                SavedLoginPortrait(choice: saved, size: size)
            } else if let name {
                ChirpInitial(name: name, key: identity.pin.account.hexString, size: size)
            } else {
                #if os(iOS)
                GullArtwork(pose: identity.pending ? .mail : .key, size: size)
                #else
                GullArtwork(pose: identity.pairing ? .laptop : identity.pending ? .mail : .identity, size: size)
                #endif
            }
            VStack(alignment: .leading, spacing: 5) {
                label.font(.headline).foregroundStyle(ChirpTheme.ink)
                    .lineLimit(2).multilineTextAlignment(.leading)
                if saved != nil {
                    ChirpStatusPill("上次登录", symbol: "checkmark.circle.fill", tone: ChirpTheme.success)
                }
                #if os(iOS)
                if saved == nil && name == nil && (!identity.pending || showsPendingAccount) {
                    PhoneAccountPrefix(value: String(identity.pin.account.hexString.prefix(12)) + "…")
                        .font(.subheadline.monospaced()).foregroundStyle(ChirpTheme.secondary)
                }
                #else
                if name == nil && saved == nil { MacAccountCode(account: identity.pin.account) }
                #endif
            }
        }
        .accessibilityElement(children: .combine)
        .privacySensitive()
    }
}

/// Keep the chosen credential and the identity it will replace immutable
/// while the user reviews them. Login checks both again after local unlock.
struct LoginConfirmation: View {
    let app: ApplicationSession
    let target: LoginTarget
    let recent: SavedSignIn?
    let paired: PairingAttempt?
    @State private var automatic: Bool
    @Environment(\.dismiss) private var dismiss

    init(app: ApplicationSession, target: LoginTarget, recent: SavedSignIn?, paired: PairingAttempt? = nil) {
        self.app = app
        self.target = target
        self.recent = recent
        self.paired = paired
        let automatic = recent?.pin == target.id ? (recent?.enabled == true && app.automaticLogin) : true
        _automatic = State(initialValue: automatic)
    }

    private var savedMatch: SavedSignIn? {
        guard !target.identity.pending, recent?.pin == target.identity.pin else { return nil }
        return recent
    }

    private var displayName: Text {
        if let name = target.identity.name ?? savedMatch?.name { Text(verbatim: name) }
        else if target.identity.pairing { Text("已配对的设备") }
        else if target.identity.pending { Text("恢复账号") }
        else { Text("已保存的身份") }
    }

    private var reviewsReplacement: Bool {
        target.replacing != nil
    }

    @ViewBuilder private var identitySummary: some View {
        if reviewsReplacement {
            VStack(alignment: .leading, spacing: 10) {
                LoginIdentitySummary(identity: target.identity, recent: recent, size: 54, showsPendingAccount: true)
                Label {
                    Text(verbatim: target.site.authority).textSelection(.enabled)
                } icon: { Image(systemName: "lock.shield.fill") }
                .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            }
        } else {
            VStack(spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    Group {
                        if let savedMatch {
                            SavedLoginPortrait(choice: savedMatch, size: 72)
                        } else if let name = target.identity.name {
                            ChirpInitial(name: name, key: target.id.account.hexString, size: 72)
                        } else {
                            #if os(iOS)
                            GullArtwork(pose: target.identity.pending ? .mail : .key, size: 72)
                            #else
                            GullArtwork(pose: target.identity.pairing ? .laptop : target.identity.pending ? .mail : .identity, size: 72)
                            #endif
                        }
                    }
                    .padding(4)
                    .background(ChirpTheme.accentSubtle, in: .circle)
                    if target.identity.registering {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ChirpTheme.success.foreground)
                            .frame(width: 24, height: 24)
                            .background(ChirpTheme.success.background, in: .circle)
                            .overlay { Circle().stroke(ChirpTheme.raised, lineWidth: 2) }
                    }
                }
                displayName
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .foregroundStyle(ChirpTheme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                #if os(iOS)
                if target.identity.name == nil && savedMatch == nil {
                    PhoneAccountPrefix(value: String(target.id.account.hexString.prefix(12)) + "…", alignment: .center)
                        .font(.subheadline.monospaced()).foregroundStyle(ChirpTheme.secondary)
                }
                #else
                if target.identity.name == nil && savedMatch == nil { MacAccountCode(account: target.id.account) }
                #endif
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.caption2).accessibilityHidden(true)
                    Text(verbatim: target.site.authority).textSelection(.enabled)
                }
                .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 4)
        }
    }

    private var identityDetails: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                if reviewsReplacement {
                    DeviceReference(title: "新设备指纹", value: target.id.fingerprint.hexString)
                }
                if let request = target.identity.request {
                    DeviceReference(title: "申请编号", value: request)
                }
                DeviceReference(title: "账号编号", value: target.id.account.hexString)
                DeviceReference(title: "设备编号", value: target.id.device.hexString)
                if !reviewsReplacement {
                    #if os(macOS)
                    DeviceReference(title: "设备指纹", value: target.id.fingerprint.hexString)
                    #else
                    DeviceReference(title: "完整指纹", value: target.id.fingerprint.hexString)
                    #endif
                }
            }.padding(.top, 10)
        } label: {
            Text(reviewsReplacement ? "核对新设备指纹与编号" : "身份详情")
                #if os(iOS)
                .frame(minHeight: 44)
                #endif
        }
        #if os(macOS)
        .disclosureGroupStyle(MacFormDisclosureStyle())
        #endif
    }

    private var login: some View {
        Button {
            let enabled = automatic
            dismiss()
            app.run { try await app.login(target, paired: paired, automatic: enabled) }
        } label: {
            Label(target.identity.registering ? "激活并登录" : "登录", systemImage: "lock.open.fill")
                #if os(iOS)
                .frame(maxWidth: .infinity)
                #endif
        }
        .controlSize(.large)
        .accessibilityIdentifier("confirm-device-login")
        .disabled(app.busy || app.networkClock.status != .ready)
    }

    var body: some View {
        NavigationStack {
            let approved = target.identity.request != nil
            let header = LoginReviewHeader(title: approved ? "申请已通过" : "确认登录", approved: approved)
            LoginReviewScroll(header: header, preferredHeight: target.replacing == nil ? 538 : 728) {
                VStack(alignment: .leading, spacing: 18) {
                    identitySummary

                    if target.identity.request != nil {
                        NetworkClockNotice(clock: app.networkClock)
                        if target.identity.registering, app.networkClock.status == .ready {
                            Text("请在本机解锁并登录，完成设备验证。")
                                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    if let old = target.replacing {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("登录成功后将替换本机原有身份", systemImage: "exclamationmark.triangle.fill")
                                .font(.headline).foregroundStyle(ChirpTheme.warning.foreground)
                            DeviceReference(title: "原设备指纹", value: old.pin.fingerprint.hexString)
                        }
                        .padding(14)
                        .background(ChirpTheme.warning.background, in: .rect(cornerRadius: 14))
                        if reviewsReplacement { identityDetails }
                    }
                    #if os(iOS)
                    if !target.identity.registering {
                        Text("主动登录会结束该账号在其他设备上的登录和通话。")
                            .font(.callout).foregroundStyle(ChirpTheme.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }
                    #endif
                    Toggle(isOn: $automatic) {
                        Text("下次自动登录")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .font(.body.weight(.medium))
                    .accessibilityIdentifier("auto-sign-in")
                    .padding(.horizontal, 16).padding(.vertical, 13)
                    .background(ChirpTheme.surfaceSubtle, in: .rect(cornerRadius: 14, style: .continuous))
                    if !reviewsReplacement { identityDetails }
                }
            } actions: {
                #if os(macOS)
                if !target.identity.registering {
                    Label("登录会让其他设备退出此账号并结束通话。", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 274, alignment: .leading)
                }
                #endif
                Button(approved ? "稍后登录" : "取消", role: .cancel) { dismiss() }
                    .accessibilityIdentifier("defer-login")
                    .loginAction(.neutral)
                    .keyboardShortcut(.cancelAction)
                #if os(iOS)
                login.chirpPrimaryAction()
                #else
                login.loginAction(.teal)
                #endif
            }
        }
        #if os(macOS)
        .frame(width: 524, height: reviewsReplacement ? 552 : (target.identity.registering ? 450 : 484))
        .withPresentationPreferences()
        #endif
        .chirpSheet()
    }
}

struct PendingRemovalConfirmation: View {
    let review: Enrollment.Removal
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var title: LocalizedStringKey {
        if review.registration == .rejected { return "删除本机申请记录？" }
        if review.target.identity.registering { return "放弃本机注册申请？" }
        return review.target.identity.pairing ? "放弃暂存身份？" : "删除本机暂存身份？"
    }

    private var consequence: LocalizedStringKey {
        if !review.target.identity.registering {
            return review.target.identity.pairing
                ? "本机将删除配对密钥，无法再用这次配对登录。服务器保留设备登记，已登录的设备不受影响。"
                : "删除本机密钥后，无法再用这次申请恢复账号。服务器保留申请和设备记录，已登录的设备不受影响。"
        }
        switch review.registration {
        case .pending:
            return "服务器上的申请无法撤回。删除本机密钥后，即使申请获批，账号也无法激活，两份备份都将失效。"
        case .rejected:
            return "管理员已拒绝这份申请。删除本机记录后，请自行清理这次注册生成的两份备份文件，它们无法用于恢复账号。"
        case nil:
            return "服务器未查到这份申请。将删除本机的申请和设备密钥，已保存的两份文件会保留。"
        case .approved:
            return "请在本机解锁并登录，完成设备验证。"
        }
    }

    private var remove: some View {
        Button(role: .destructive) {
            dismiss()
            confirm()
        } label: {
            #if os(iOS)
            Label(review.registration == .rejected ? "删除本机申请记录" : "删除本机暂存身份", systemImage: "trash")
                .frame(maxWidth: .infinity)
            #else
            Label(review.registration == .rejected ? "删除本机申请记录" : "删除本机暂存身份", systemImage: "trash")
            #endif
        }
        .controlSize(.large)
        .disabled(review.registration == .approved)
    }

    var body: some View {
        NavigationStack {
            LoginReviewScroll(header: LoginReviewHeader(title: title),
                              preferredHeight: review.target.identity.request == nil ? 598 : 722) {
                VStack(alignment: .leading, spacing: 18) {
                    LoginIdentitySummary(identity: review.target.identity, recent: nil, showsPendingAccount: true)
                    Label {
                        Text(verbatim: review.target.site.authority).textSelection(.enabled)
                    } icon: { Image(systemName: "lock.shield.fill") }
                    .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                    Label(consequence, systemImage: "exclamationmark.triangle.fill")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(ChirpTheme.danger.foreground)
                        .padding(14).background(ChirpTheme.danger.background, in: .rect(cornerRadius: 14))
                    #if os(iOS)
                    if let request = review.target.identity.request {
                        PhoneReferenceValue(title: "申请编号", value: request, size: .compact)
                    }
                    PhoneReferenceValue(title: "设备指纹", value: review.id.fingerprint.hexString, size: .compact)
                    #else
                    if let request = review.target.identity.request {
                        DeviceReference(title: "申请编号", value: request)
                    }
                    DeviceReference(title: "设备指纹", value: review.id.fingerprint.hexString)
                    #endif
                }
            } actions: {
                #if os(macOS)
                let title: LocalizedStringKey = review.registration == .rejected ? "保留记录" : "保留暂存身份"
                #else
                let title: LocalizedStringKey = if review.registration == .rejected { "保留记录" }
                    else if review.target.identity.registering { "保留申请" }
                    else { "保留暂存身份" }
                #endif
                Button(title, role: .cancel) { dismiss() }
                    .loginAction(.neutral)
                    .keyboardShortcut(.cancelAction)
                remove.loginAction(.quietDanger)
            }
        }
        #if os(macOS)
        .frame(width: 540, height: review.target.identity.request == nil ? 452 : 560)
        .withPresentationPreferences()
        #endif
        .chirpSheet()
    }
}
