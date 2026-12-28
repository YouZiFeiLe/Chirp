import SwiftUI

/// Freeze the target when the sheet opens. Changes to the live selection
/// must never redirect a confirmation to a different account or tunnel.
struct AccountDeletionTarget: Identifiable {
    let id = UUID()
    let name: String
    let own: TrustedDevice
    let api: APIClient
}

struct AccountDeletionSheet: View {
    let name: String
    let server: String
    let account: String
    var inCall = false
    let submit: @MainActor () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var acknowledged = false
    @State private var submitting = false
    @State private var failure: ClientFailure?
    #if os(macOS)
    @State private var showingAccountID = false
    #endif

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            ScrollView { review(compact: true) }
                .scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: 8) {
                failureMessage
                acknowledgement
            }
            .padding(.horizontal, 20).padding(.bottom, 12)
            HStack(spacing: 12) {
                if submitting { ProgressView().controlSize(.small) }
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(submitting)
                confirmButton
            }
            .macSheetFooter()
        }
        .foregroundStyle(ChirpTheme.ink)
        .frame(width: 470)
        .frame(maxHeight: 560)
        .fixedSize(horizontal: false, vertical: true)
        .macFittedSheet()
        .interactiveDismissDisabled(submitting)
        #else
        NavigationStack {
            GeometryReader { viewport in
                ScrollView {
                    VStack(spacing: 0) {
                        review(compact: inCall && viewport.size.height < 700)
                        // Longer translations should scroll the consent and
                        // destructive action together, after all consequences.
                        Spacer(minLength: 10)
                        VStack(spacing: 16) {
                            acknowledgement
                            failureMessage
                            confirmButton
                        }
                        .padding(.horizontal, 22).padding(.bottom, 14)
                    }
                    .frame(minHeight: viewport.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .foregroundStyle(ChirpTheme.ink)
            .navigationTitle("删除这个账号？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                        .disabled(submitting)
                        .accessibilityIdentifier("cancel-delete-account")
                }
                if submitting {
                    ToolbarItem(placement: .confirmationAction) { ProgressView() }
                }
            }
        }
        .interactiveDismissDisabled(submitting)
        #endif
    }

    private var acknowledgement: some View {
        #if os(macOS)
        let explanation: LocalizedStringKey = "我明白，即使有备份也无法恢复这个账号。"
        #else
        let explanation: LocalizedStringKey = "我明白，备份也无法恢复账号。"
        #endif
        return Toggle(explanation, isOn: $acknowledged)
            #if os(macOS)
            .toggleStyle(MacAcknowledgementStyle())
            #else
            .font(.callout.weight(.medium))
            .frame(minHeight: 48)
            .tint(ChirpTheme.danger.foreground)
            #endif
            .disabled(submitting)
            .accessibilityIdentifier("acknowledge-delete-account")
    }

    private var confirmButton: some View {
        Button("永久删除账号", role: .destructive, action: confirm)
            .chirpPrimaryAction(destructive: true)
            .disabled(!acknowledged || submitting)
            .accessibilityIdentifier("confirm-delete-account")
    }

    @ViewBuilder private var failureMessage: some View {
        if let failure {
            Text(verbatim: failure.localized(in: locale))
                .foregroundStyle(ChirpTheme.danger.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func review(compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 16) {
            HStack(spacing: 16) {
                GullArtwork(pose: .deleteAccount, size: compact ? 68 : 80)
                VStack(alignment: .leading, spacing: 4) {
                    #if os(macOS)
                    Text("删除这个账号？")
                        .font(.system(size: 23, weight: .bold, design: .rounded))
                        .accessibilityAddTraits(.isHeader)
                    #endif
                    Text(verbatim: name).font(.headline).lineLimit(2).truncationMode(.middle)
                    Text(verbatim: server).font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    #if os(macOS)
                    Button { showingAccountID.toggle() } label: {
                        HStack(spacing: 6) {
                            Text("账号编号")
                            Text(verbatim: String(account.prefix(6)) + "…" + String(account.suffix(6)))
                                .font(.callout.monospaced())
                            Image(systemName: showingAccountID ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold)).accessibilityHidden(true)
                        }
                        .frame(minHeight: 24)
                    }
                    .buttonStyle(.link)
                    .accessibilityValue(showingAccountID ? Text("已展开") : Text("已收起"))
                    .help("查看和复制账号编号")
                    #endif
                }.privacySensitive()
            }
            #if os(iOS)
            PhoneReferenceValue(title: "账号编号", value: account)
            #else
            if showingAccountID {
                MacReferenceValue(title: "完整账号编号", value: account, compact: true)
                    .privacySensitive()
            }
            #endif
            Text("站点会删除你的账号、头像、设备登记、申请记录、同步数据和上传的附件。所有设备都会退出，其他站点的账号不受影响。")
                .fixedSize(horizontal: false, vertical: true)
            if inCall {
                #if os(iOS)
                Label("删除将结束通话并清空聊天。请先另存需要的文件。", systemImage: "phone.down.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(ChirpTheme.warning.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                #else
                Label("删除账号将结束当前通话并清空本次聊天记录。请先另存需要的文件。", systemImage: "phone.down.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.warning.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                #endif
            }
            Text("为防止旧身份被重新使用，站点会保留账号编号、设备编号和公钥的摘要。")
                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                GullArtwork(pose: .backup, size: 54)
                VStack(alignment: .leading, spacing: 4) {
                    Text("删除账号成功后再清理备份").font(.headline)
                    Text("请自行删除 .chirpkey、密码文件及云盘副本。已另存的文件和他人持有的副本会保留。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ChirpTheme.warning.background, in: RoundedRectangle(cornerRadius: 14))
        }
        .lineSpacing(2)
        #if os(iOS)
        .padding(.horizontal, 22).padding(.vertical, compact ? 6 : 12)
        #else
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
        #endif
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func confirm() {
        guard acknowledged, !submitting else { return }
        failure = nil
        submitting = true
        Task {
            defer { submitting = false }
            do {
                try await submit()
                dismiss()
            } catch {
                acknowledged = false
                failure = .capture(error)
            }
        }
    }
}

extension View {
    func accountDeletionFeedback(_ app: ApplicationSession) -> some View {
        let shown = Binding(get: { app.accountDeletionNotice != nil }, set: {
            if !$0 { app.accountDeletionNotice = nil }
        })
        let title: LocalizedStringKey = app.accountDeletionNotice == .uncertain ? "无法确认删除结果" : "账号已删除"
        return alert(title, isPresented: shown, presenting: app.accountDeletionNotice) { _ in
            Button("好", role: .cancel) {}
        } message: { notice in
            switch notice {
            case .deleted:
                Text("这个站点的账号和本机身份已删除。请手动删除 .chirpkey、密码文件及云盘副本。")
            case .localCleanupIncomplete:
                Text("站点账号已删除，但本机清理未完成。请检查本机数据，并手动删除 .chirpkey、密码文件及云盘副本。")
            case .uncertain:
                Text("连接中断或回执异常。本机身份和备份已保留。请先向站点管理员核对账号状态。")
            }
        }
    }
}

#if os(iOS)
#Preview("Delete account") {
    AccountDeletionSheet(name: "Robin", server: "https://friends.example",
                         account: String(repeating: "cab3", count: 16), inCall: true) {
        throw ClientFailure(.lastAdministrator)
    }
}
#endif
