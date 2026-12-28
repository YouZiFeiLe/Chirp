import SwiftUI

struct ApplicationStatusHeader: View {
    let state: Enrollment.Receipt.State

    private var title: LocalizedStringKey {
        switch state {
        case .pending: "申请已提交"
        case .approved: "申请已通过"
        case .rejected: "申请已被拒绝"
        }
    }

    private var instructions: LocalizedStringKey {
        switch state {
        #if os(macOS)
        case .pending: "点按账号右侧的 ⓘ，与管理员核对申请编号和设备指纹。"
        case .approved: "请在这台 Mac 上解锁账号，完成设备验证。"
        #else
        case .pending:
            "点按账号右侧的 ⓘ，与管理员核对申请编号和完整指纹。"
        case .approved: "请在本机解锁并登录，完成设备验证。"
        #endif
        case .rejected: "请删除本机的申请记录，再重新申请。"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            GullArtwork(pose: state == .approved ? .key : .mail, size: 84)
            Text(title)
                #if os(macOS)
                .font(.system(size: 24, weight: .bold, design: .rounded))
                #else
                .font(.system(.title2, design: .rounded, weight: .bold))
                .multilineTextAlignment(.center)
                #endif
                .foregroundStyle(ChirpTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(instructions)
                .font(.body).foregroundStyle(ChirpTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
    }
}

struct PendingIdentityRow<Info: View>: View {
    let identity: LoginIdentity
    let state: Enrollment.Receipt.State?
    var previous: LoginIdentity? = nil
    @ViewBuilder let info: () -> Info

    private var status: ChirpStatusPill {
        switch state {
        case .pending:
            ChirpStatusPill(identity.registering ? "注册审批中" : "恢复审批中", symbol: "clock", tone: ChirpTheme.warning)
        case .approved:
            ChirpStatusPill(identity.registering ? "注册已通过" : "恢复已通过", symbol: "checkmark.circle.fill", tone: ChirpTheme.success)
        case .rejected:
            ChirpStatusPill(identity.registering ? "注册已拒绝" : "恢复已拒绝", symbol: "xmark.circle.fill", tone: ChirpTheme.danger)
        case nil:
            if identity.pairing {
                ChirpStatusPill("含待登录的暂存身份", tone: ChirpTheme.warning)
            } else {
                ChirpStatusPill(identity.registering ? "注册待查询" : "恢复待查询", symbol: "clock", tone: ChirpTheme.warning)
            }
        }
    }

    var body: some View {
        let identityLabel = LoginIdentitySummary(identity: identity, recent: nil, size: 46, previous: previous)
        #if os(macOS)
        HStack(spacing: 10) {
            identityLabel
            Spacer(minLength: 0)
            status.fixedSize()
            info()
        }
        #else
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                identityLabel.fixedSize()
                Spacer(minLength: 0)
                status.fixedSize()
                info()
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    identityLabel
                    Spacer(minLength: 0)
                    info()
                }
                status
            }
        }
        #endif
    }
}

struct ApplicationProgressSheet: ViewModifier {
    struct Request: Identifiable {
        let id = UUID()
        let target: LoginTarget?
    }

    @Binding var request: Request?
    let app: ApplicationSession
    let check: @MainActor (LoginTarget?) async throws -> ApplicationSession.ApplicationStatus
    @State private var approved: LoginTarget?
    @State private var review: LoginTarget?

    func body(content: Content) -> some View {
        content
            .sheet(item: $request, onDismiss: {
                // Finish closing the progress panel before presenting login confirmation.
                review = approved
                approved = nil
            }) { item in
                ApplicationProgressView(app: app, requested: item.target?.identity, showLogin: { target in
                    approved = target
                    request = nil
                }) {
                    try await check(item.target)
                }
            }
            .sheet(item: $review) { target in
                LoginConfirmation(app: app, target: target, recent: app.savedLogin)
            }
    }
}

/// The cached badge on the underlying account card is never used to decide
/// whether to offer login. Only the result of this lookup can do that.
private struct ApplicationProgressView: View {
    let app: ApplicationSession
    let requested: LoginIdentity?
    let showLogin: (LoginTarget) -> Void
    let check: @MainActor () async throws -> ApplicationSession.ApplicationStatus
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var phase: Phase = .checking
    @State private var receiptIdentity: LoginIdentity?

    private enum Phase {
        case checking, pending, rejected, failed(ClientFailure)
    }

    var body: some View {
        Group {
            #if os(macOS)
            phaseContent.frame(width: 414, height: 304)
            #else
            ScrollView { phaseContent }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
                .presentationDetents([.height(340), .large])
                .presentationDragIndicator(.visible)
            #endif
        }
        .interactiveDismissDisabled(app.busy)
        .withPresentationPreferences()
        .chirpSheet()
        .task { refresh() }
    }

    private var phaseContent: some View {
        VStack(spacing: 0) {
            switch phase {
            case .checking:
                notice("正在查询申请进度…", tone: ChirpTheme.info) {
                    ProgressView().controlSize(.regular)
                }
            case .pending:
                let hint = Text("审批通过后即可登录。\n你可以先关闭，稍后再查看进度。")
                notice("申请正在审批中", tone: ChirpTheme.warning,
                       message: hint) {
                    Image(systemName: "clock")
                }
            case .rejected:
                let reason = Text("关闭后，删除本机申请记录，\n即可重新申请。")
                notice("申请已被拒绝", tone: ChirpTheme.danger, message: reason, preferClose: true) {
                    Image(systemName: "xmark")
                }
            case .failed(let error):
                let detail = error.code == ClientErrorCode.denied.rawValue
                    ? Text("服务器拒绝了这次查询，请联系管理员核对访问权限。")
                    : Text(verbatim: error.localized(in: locale))
                notice("未能查询申请进度", tone: ChirpTheme.danger,
                       message: detail, retry: true,
                       preferClose: error.code == ClientErrorCode.denied.rawValue) {
                    Image(systemName: "exclamationmark.triangle")
                }
            }
        }
    }

    @ViewBuilder private var requestSummary: some View {
        let identity = receiptIdentity ?? requested
        if let id = identity?.request ?? app.draft?.device.pendingRequest {
            HStack(spacing: 6) {
                Group {
                    if let name = identity?.name ?? (identity == nil ? app.draft?.name : nil) {
                        Text(verbatim: name)
                    } else {
                        Text("恢复账号")
                    }
                }
                .fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                Text("·").accessibilityHidden(true)
                Text("申请编号")
                Text(verbatim: String(id.prefix(10)) + "…").monospaced()
            }
            .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            .accessibilityElement(children: .combine)
            .privacySensitive()
        }
    }

    private func notice(_ title: LocalizedMessage, tone: ChirpTheme.Status, message: Text? = nil,
                        retry: Bool = false, preferClose: Bool = false, @ViewBuilder symbol: () -> some View) -> some View {
        VStack(spacing: 18) {
            symbol()
                #if os(iOS)
                .font(.system(size: 26, weight: .medium, design: .rounded))
                .frame(width: 52, height: 52)
                #else
                .font(.system(size: 30, weight: .medium, design: .rounded))
                .frame(width: 64, height: 64)
                #endif
                .foregroundStyle(tone.foreground)
                .background(tone.background, in: .circle)
                .padding(5)
                .overlay { Circle().strokeBorder(tone.border.opacity(0.2)) }
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                MessageText(title)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .foregroundStyle(ChirpTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("application-progress-title")
                requestSummary
                if let message {
                    Group {
                        #if os(macOS)
                        ViewThatFits(in: .vertical) {
                            message.fixedSize(horizontal: false, vertical: true)
                            ScrollView { message }
                        }
                        #else
                        message.fixedSize(horizontal: false, vertical: true)
                        #endif
                    }
                    .font(.body).foregroundStyle(ChirpTheme.secondary).lineSpacing(3)
                }
            }
            .multilineTextAlignment(.center)
            .onAppear { AccessibilityNotification.Announcement(title.localized(in: locale)).post() }
            if message != nil {
                LoginActions(centered: true) {
                    Button("关闭", role: .cancel) { dismiss() }
                        .loginAction(preferClose ? .primary : .neutral)
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("close-application-progress")
                    if retry {
                        Button("重试", systemImage: "arrow.clockwise", action: refresh)
                            .loginAction(preferClose ? .neutral : .primary)
                            #if os(macOS)
                            .keyboardShortcut(preferClose ? nil : .defaultAction)
                            #else
                            .keyboardShortcut(.defaultAction)
                            #endif
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(28)
    }

    private func refresh() {
        guard !app.busy else { return }
        phase = .checking
        app.run {
            do {
                let result = try await check()
                receiptIdentity = result.target.identity
                switch result.state {
                case .pending: phase = .pending
                case .approved: showLogin(result.target)
                case .rejected: phase = .rejected
                }
            } catch let failure as ClientFailure where failure == ClientFailure(.applicationNotReceived) {
                // checkApplication has restored the original draft for resubmission.
                dismiss()
                throw failure
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(.capture(error))
            }
        }
    }
}
