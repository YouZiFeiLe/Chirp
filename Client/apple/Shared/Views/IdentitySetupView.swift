import ChirpMLS
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
private struct PhoneRegistrationSteps: View {
    let current: Int
    let backupVerified: Bool
    @Environment(\.compactLoginForm) private var compactForm
    private let titles: [LocalizedStringKey] = ["填写资料", "保存并校验", "提交申请"]

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(titles.indices, id: \.self) { index in
                let completed = index < current || (index == 1 && backupVerified)
                let active = index == current
                VStack(spacing: 8) {
                    Capsule()
                        .fill(completed ? ChirpTheme.success.foreground : active ? ChirpTheme.accent : ChirpTheme.separator)
                        .frame(height: 4)
                    if !compactForm {
                        HStack(spacing: 4) {
                            if completed {
                                Image(systemName: "checkmark").font(.caption2.bold())
                            }
                            Text(titles[index])
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.footnote.weight(active ? .semibold : .medium))
                        .foregroundStyle(completed ? ChirpTheme.success.foreground : active ? ChirpTheme.accent : ChirpTheme.muted)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .messageAccessibilityLabel("第 \(String(current + 1)) 步，共 3 步")
        .accessibilityValue(Text(titles[current]))
        .accessibilityIdentifier("registration-step")
    }
}
#endif

struct IdentitySetupView: View {
    enum Mode { case register, recover }
    private enum Field { case name, password }

    let app: ApplicationSession
    let api: APIClient
    let mode: Mode
    let checkProgress: () -> Void
    #if os(iOS)
    var showServerDetails: (() -> Void)? = nil
    #endif
    let close: () -> Void
    @State private var name = ""
    @State private var password = ""
    @State private var showRecoveryPassword = false
    #if os(iOS)
    @Environment(\.compactLoginForm) private var compactForm
    #endif
    @State private var importing = false
    @State private var confirmDiscard = false
    @State private var fileIssue: LocalizedStringKey?
    @FocusState private var focus: Field?

    private var nickname: String { NicknameInput.value(name) ?? "" }
    private var validName: Bool { !nickname.isEmpty }
    private var validPassword: Bool { (16...1024).contains(password.utf8.count) }
    private var helpFont: Font {
        #if os(macOS)
        .callout
        #else
        .footnote
        #endif
    }

    private var stepTitle: LocalizedStringKey {
        if app.draft?.needsNicknameCorrection == true { return "重新填写昵称" }
        if let draft = app.draft {
            if app.replacingFingerprint != nil { return "核对要替换的身份" }
            if draft.awaitingReceipt { return "确认申请结果" }
            if draft.staged { return "补交申请" }
            if draft.checked && mode == .recover { return "核对恢复信息" }
            if draft.checked { return "提交申请" }
            return "保存离线备份"
        }
        return mode == .register ? "注册新账号" : "恢复账号"
    }

    private var registrationStep: Int {
        guard let draft = app.draft else { return app.savingRegistrationBackup ? 1 : 0 }
        if draft.needsNicknameCorrection { return 0 }
        return draft.checked ? 2 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            #if os(iOS)
            HStack(spacing: 12) {
                if let showServerDetails {
                    PhoneVerifiedSite(authority: api.site.authority, showDetails: showServerDetails)
                }
                Spacer(minLength: 0)
                cancel.fixedSize(horizontal: true, vertical: false)
            }
            if mode == .register {
                PhoneRegistrationSteps(current: registrationStep, backupVerified: app.draft?.checked == true)
                    .padding(.bottom, compactForm ? 0 : 6)
            }
            #else
            if mode == .register {
                let step = registrationStep
                let steps: [LocalizedStringKey] = ["填写资料", "保存并校验", "提交申请"]
                HStack(spacing: 8) {
                    ForEach(steps.indices, id: \.self) { index in
                        if index != 0 {
                            Rectangle().fill(index <= step ? ChirpTheme.success.border : ChirpTheme.separator)
                                .frame(minWidth: 12, maxWidth: .infinity).frame(height: 1)
                        }
                        Group {
                            if index < step || (index == 1 && app.draft?.checked == true) { Image(systemName: "checkmark") }
                            else { Text(verbatim: String(index + 1)).monospacedDigit() }
                        }
                        .foregroundStyle(index <= step ? ChirpTheme.teal.ink : ChirpTheme.secondary)
                        .frame(minWidth: 22, minHeight: 22)
                        .background(index <= step ? ChirpTheme.teal.fill : ChirpTheme.disabledBackground, in: .circle)
                        .overlay {
                            if index == step { Circle().strokeBorder(ChirpTheme.success.border) }
                        }
                        Text(steps[index]).fixedSize()
                            .foregroundStyle(index == step ? ChirpTheme.ink : ChirpTheme.secondary)
                    }
                }
                .font(.callout.weight(.semibold))
                .accessibilityElement(children: .ignore)
                .messageAccessibilityLabel("第 \(String(step + 1)) 步，共 3 步")
                .accessibilityValue(Text(steps[step]))
                .accessibilityIdentifier("registration-step")
            }
            #endif
            Text(stepTitle)
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(ChirpTheme.ink)
                .accessibilityAddTraits(.isHeader)
            if let draft = app.draft {
                if draft.needsNicknameCorrection {
                    nicknameCorrection(draft)
                } else if draft.checked {
                    if let replacing = app.replacingFingerprint {
                        replacement(draft, old: replacing)
                    } else if draft.staged {
                        originalRequest(draft)
                    } else {
                        submission(draft)
                    }
                } else {
                    #if os(macOS)
                    cancel.frame(maxWidth: .infinity, alignment: .trailing)
                    #else
                    ProgressView().frame(maxWidth: .infinity)
                    #endif
                }
            } else {
                credentials
            }
            if let fileIssue {
                Label(fileIssue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(ChirpTheme.danger.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .chirpConfirmation("退出本次申请？", isPresented: $confirmDiscard) {
            Button("退出本次申请", role: .destructive) {
                app.draft = nil
                close()
            }
            Button("继续申请", role: .cancel) {}
        } message: {
            if app.draft?.staged == true {
                Text("本机已保留申请。稍后可点“查看进度”查询结果或继续提交。")
            } else if app.draft?.saved != nil {
                Text("退出后需重新注册。两个备份文件会保留，但无法用于恢复新账号。")
            } else {
                Text("退出后需要重新开始。")
            }
        }
        .controlSize(.large)
        #if os(macOS)
        .onAppear {
            if app.draft == nil { focus = mode == .register ? .name : .password }
        }
        #endif
        .onChange(of: password) { fileIssue = nil }
        .fileImporter(isPresented: $importing, allowedContentTypes: mode == .register ? [.folder] : [.data]) { result in
            guard app.api === api, app.draft == nil else { return }
            fileIssue = nil
            do {
                let url = try result.get()
                if mode == .register { app.saveRegistrationBackup(name: nickname, in: url) }
                else { recover(url) }
            } catch {
                if (error as? CocoaError)?.code != .userCancelled { app.failure = .capture(error) }
            }
        }
    }

    private var cancel: some View {
        Button(role: .cancel) {
            if app.draft == nil { close() }
            else { confirmDiscard = true }
        } label: {
            Text("取消")
                #if os(iOS)
                .font(.body.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
                #endif
        }
        #if os(iOS)
        .buttonStyle(.plain)
        .foregroundStyle(ChirpTheme.link)
        #else
        .loginAction(.neutral)
        #endif
        .accessibilityIdentifier("cancel-account-setup")
    }

    @ViewBuilder private func stepActions<Primary: View>(destructive: Bool = false,
                                                        @ViewBuilder primary: () -> Primary) -> some View {
        #if os(iOS)
        primary().chirpPrimaryAction(destructive: destructive).padding(.top, 6)
        #else
        LoginActions {
            cancel
            primary().macAction(destructive ? .danger : .primary)
        }
        #endif
    }

    private var backupHint: some View {
        Label("恢复文件（.chirpkey）和明文密码（.txt）会一起保存。请选择私密文件夹。", systemImage: "key")
            #if os(iOS)
            .font(.subheadline).lineSpacing(2)
            #else
            .font(helpFont)
            #endif
            .foregroundStyle(ChirpTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var credentials: some View {
        if mode == .register {
            let savingBackup = app.savingRegistrationBackup
            #if os(iOS)
            if !compactForm {
                Text("取个朋友能认出的昵称，其他成员会看到它。")
                    .foregroundStyle(ChirpTheme.secondary).padding(.top, -8)
            }
            VStack(alignment: .leading, spacing: compactForm ? 10 : 16) {
                nicknameField
                backupHint
            }
            .padding(.horizontal, 18)
            .padding(.vertical, compactForm ? 12 : 18)
            .loginPanel().padding(.top, compactForm ? 0 : 4)
            #else
            Text("取个朋友能认出的昵称。这个空间的其他成员也会看到它。")
                .foregroundStyle(ChirpTheme.secondary).padding(.top, -8)
            nicknameField
            backupHint
            #endif
            stepActions {
                Button {
                    focus = nil
                    importing = true
                } label: {
                    Label(savingBackup ? "正在保存并校验…" : "选择文件夹并保存",
                          systemImage: savingBackup ? "hourglass" : "folder")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("choose-backup-folder")
                .disabled(!validName || savingBackup)
            }
            #if os(iOS)
            if validName && focus != .name && !savingBackup {
                Text("在“文件”中点“浏览”，选好文件夹后点“打开”。")
                    .font(.footnote).foregroundStyle(ChirpTheme.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 8)
            }
            #endif
        } else {
            #if os(iOS)
            Text("如果原设备还能登录，建议用它授权本机。")
                .font(compactForm ? .subheadline : .body)
                .foregroundStyle(ChirpTheme.secondary).padding(.top, -8)
            VStack(alignment: .leading, spacing: 16) {
                passwordField
                let hint: LocalizedStringKey = if password.isEmpty {
                    "恢复密码至少 16 字节。填好后，选择同一份备份中的 .chirpkey 文件。"
                } else if !validPassword {
                    "填好后，再选配套的 .chirpkey 文件。"
                } else {
                    "请选择与这份密码配套的 .chirpkey 文件。"
                }
                Label(hint, systemImage: "doc.text")
                    .font(.subheadline).lineSpacing(2)
                    .foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18).loginPanel().padding(.top, 4)
            #else
            Text("如果原设备还能登录，建议用它授权本机。")
                .foregroundStyle(ChirpTheme.secondary).padding(.top, -8)
            passwordField
            Label(validPassword ? "请选择与这份密码配套的 .chirpkey 文件。" : "填好后，再选配套的 .chirpkey 文件。",
                  systemImage: "doc.text")
                .font(helpFont).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
            stepActions {
                Button {
                    showRecoveryPassword = false
                    importing = true
                } label: {
                    Label("选择恢复文件", systemImage: "folder").frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("import-recovery-file")
                .disabled(!validPassword)
            }
        }
    }

    private func recover(_ url: URL) {
        let pass = Data(password.utf8)
        password = ""
        app.run {
            let file: Data
            do { file = try RecoveryFile.read(url) }
            catch {
                fileIssue = "无法读取文件，请选择保存的 .chirpkey 文件。"
                return
            }
            do {
                let draft = try await Enrollment.recover(api.native, file: file, password: pass)
                try Task.checkCancellation()
                guard app.api === api, app.draft == nil else { return }
                app.draft = draft
            } catch {
                try Task.checkCancellation()
                fileIssue = "无法校验恢复文件。请检查文件、恢复密码和所连接的服务器。"
            }
        }
    }

    private var nicknameField: some View {
        VStack(alignment: .leading, spacing: 6) {
            #if os(iOS)
            HStack {
                Text("昵称").font(.subheadline.weight(.medium))
                if compactForm {
                    Spacer(minLength: 8)
                    Text("其他成员可见").font(.footnote).foregroundStyle(ChirpTheme.secondary)
                }
            }
            #else
            Text("昵称").font(.subheadline.weight(.medium))
            #endif
            let placeholder = Text("例如，小海鸥")
            TextField("昵称", text: $name, prompt: placeholder.foregroundColor(ChirpTheme.muted))
                .focused($focus, equals: .name)
                .submitLabel(.done)
                .onSubmit { focus = nil }
                .accessibilityLabel("昵称")
                .accessibilityIdentifier("register-name")
                .chirpInput(isFocused: focus == .name, invalid: !name.isEmpty && !validName) { focus = .name }
            if !name.isEmpty && !validName {
                Text(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? "昵称不能全是空格。" : "请输入 1 至 80 个字符的单行昵称。")
                    .font(helpFont).foregroundStyle(ChirpTheme.danger.foreground)
            }
        }
    }

    @ViewBuilder private func nicknameCorrection(_ draft: Enrollment) -> some View {
        Text("原昵称不可用，请换一个。恢复文件仍有效。")
            .foregroundStyle(ChirpTheme.secondary)
        nicknameField
            .onAppear {
                name = draft.name ?? ""
                focus = .name
            }
        stepActions {
            Button {
                do {
                    try app.draft?.correctNickname(name)
                    focus = nil
                    app.failure = nil
                } catch { app.failure = .capture(error) }
            } label: {
                Label("确认昵称", systemImage: "checkmark")
            }
            .accessibilityIdentifier("confirm-registration-name")
            .disabled(!validName || nickname == draft.name)
        }
    }

    private var passwordField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("恢复密码").font(.subheadline.weight(.medium))
            #if os(iOS)
            PhonePasswordInput(title: "恢复密码", hint: "输入 .txt 中的恢复密码", identifier: "recovery-password",
                               text: $password, revealed: $showRecoveryPassword, focus: $focus, field: .password,
                               invalid: !password.isEmpty && !validPassword, keyboard: .asciiCapable,
                               show: "显示恢复密码", hide: "隐藏恢复密码")
                .submitLabel(.done)
                .onSubmit { focus = nil }
            #else
            MacPasswordInput(title: "恢复密码", hint: "输入 .txt 中的恢复密码",
                             text: $password, revealed: $showRecoveryPassword,
                             suggestsPasswords: true, show: "显示恢复密码", hide: "隐藏恢复密码")
                .focused($focus, equals: .password)
                .onSubmit { focus = nil }
                .accessibilityIdentifier("recovery-password")
                .chirpInput(isFocused: focus == .password, invalid: !password.isEmpty && !validPassword) { focus = .password }
            #endif
            if password.utf8.count > 1024 {
                Text("密码过长，请缩短至 1024 字节以内。").font(helpFont).foregroundStyle(ChirpTheme.danger.foreground)
            } else if !password.isEmpty && !validPassword {
                Text("密码不足 16 字节，请核对 .txt 中的恢复密码。")
                    .font(helpFont).foregroundStyle(ChirpTheme.danger.foreground)
            }
        }
    }

    private func backupFiles(_ saved: RecoveryFile.Saved) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(iOS)
            // A Files provider's root URL can have an internal name that people never see in the picker.
            let status: LocalizedStringKey = "两份文件已保存并校验"
            #else
            let status: LocalizedStringKey = "已保存到「\(saved.folder)」并通过校验"
            #endif
            Label(status, systemImage: "checkmark.shield.fill")
                .font(.headline).foregroundStyle(ChirpTheme.success.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
            VStack(spacing: 0) {
                backupItem("恢复文件（.chirpkey）", filename: saved.key)
                Divider()
                    #if os(iOS)
                    .padding(.leading, 64).padding(.trailing, 12)
                    #else
                    .padding(.horizontal, 12)
                    #endif
                backupItem("明文恢复密码（.txt）", filename: saved.password, secret: true)
            }
            .loginPanel()
        }
    }

    private func backupItem(_ title: LocalizedStringKey, filename: String, secret: Bool = false) -> some View {
        HStack(spacing: 12) {
            SettingsArt(pose: secret ? .journal : .key,
                        tint: secret ? ChirpTheme.sand.fill : ChirpTheme.violet.fill, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(ChirpTheme.ink)
                Text(verbatim: filename)
                    .font(helpFont).foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    @ViewBuilder private func submission(_ draft: Enrollment) -> some View {
        if let saved = draft.saved {
            backupFiles(saved)
            Label("建议将密码文件移到别处保管。登录后无法重新导出原备份。", systemImage: "exclamationmark.triangle")
                #if os(macOS)
                .font(.body).lineSpacing(3)
                #else
                .font(.subheadline).lineSpacing(2)
                #endif
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12).chirpNotice(ChirpTheme.warning, radius: 14)
        } else {
            let verified = Label("恢复文件已校验", systemImage: "checkmark.shield.fill")
                .font(.headline).foregroundStyle(ChirpTheme.success.foreground)
            #if os(iOS)
            VStack(alignment: .leading, spacing: 10) {
                verified
                PhoneReferenceValue(title: "账号编号", value: draft.device.bundle.account.hexString)
            }
            .padding(16).loginPanel()
            #else
            verified
            DisclosureGroup {
                MacReferenceValue(title: "账号编号", value: draft.device.bundle.account.hexString, showsHeading: false)
                    .padding(.top, 8)
            } label: {
                HStack {
                    Text("账号编号")
                    Spacer()
                    MacAccountCode(account: draft.device.bundle.account, showsTitle: false)
                }
            }
            .disclosureGroupStyle(MacFormDisclosureStyle())
            .padding(14).macPanel()
            #endif
        }
        if let name = draft.name {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("昵称")
                    .foregroundStyle(ChirpTheme.secondary)
                    .fixedSize()
                Text(verbatim: name)
                    .fontWeight(.medium)
                    .foregroundStyle(ChirpTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("registration-name-summary")
        }
        if draft.awaitingReceipt {
            Text("申请结果尚未确认。请查询原申请，只有服务器确认未收到时才需要补交。")
                .foregroundStyle(ChirpTheme.secondary)
        } else {
            #if os(iOS)
            Text("提交后与管理员核对申请编号和设备指纹。").foregroundStyle(ChirpTheme.secondary)
            #else
            Text("提交后，请联系管理员核对申请编号和设备指纹。").foregroundStyle(ChirpTheme.secondary)
            #endif
        }
        submitButton(draft)
    }

    @ViewBuilder private func originalRequest(_ draft: Enrollment) -> some View {
        if draft.awaitingReceipt {
            Label("申请结果尚未确认。请查询原申请，只有服务器确认未收到时才需要补交。", systemImage: "clock")
                #if os(macOS)
                .font(.body).lineSpacing(3)
                #else
                .font(.subheadline).lineSpacing(3)
                #endif
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14).chirpNotice(ChirpTheme.warning, radius: 14)
        } else {
            Text("申请尚未完成。补交会沿用原申请编号和设备身份。")
                .lineSpacing(3).foregroundStyle(ChirpTheme.secondary)
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if let name = draft.name {
                    Text(verbatim: name).font(.headline).privacySensitive()
                    Spacer(minLength: 6)
                    ChirpStatusPill("注册申请")
                } else {
                    ChirpStatusPill("恢复申请")
                }
            }
            Divider()
            #if os(iOS)
            if let request = draft.device.pendingRequest {
                PhoneReferenceValue(title: "原申请编号", value: request, size: .compact)
            }
            PhoneRequestFingerprint(api: api, device: draft.device, title: "设备指纹")
            #else
            DisclosureGroup("核对申请编号和设备指纹") {
                VStack(spacing: 12) {
                    if let request = draft.device.pendingRequest {
                        MacReferenceValue(title: "原申请编号", value: request, groupBase64URL: true)
                    }
                    PhoneRequestFingerprint(api: api, device: draft.device, title: "设备指纹")
                }.padding(.top, 8)
            }
            .disclosureGroupStyle(MacFormDisclosureStyle())
            #endif
        }
        .padding(16).loginPanel()
        if let saved = draft.saved {
            DisclosureGroup("已保存的备份") {
                backupFiles(saved)
            }
        }
        submitButton(draft)
    }

    @ViewBuilder private func replacement(_ draft: Enrollment, old: Data) -> some View {
        Label("继续会覆盖本机暂存的密钥，服务器登记不会自动撤销。要保留原身份，请取消并先登录。", systemImage: "exclamationmark.triangle.fill")
            #if os(macOS)
            .font(.body).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            #else
            .font(.subheadline).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).chirpNotice(ChirpTheme.danger, radius: 14)
        VStack(alignment: .leading, spacing: 10) {
            #if os(iOS)
            PhoneReferenceValue(title: "原暂存设备指纹", value: old.hexString, size: .compact)
            #else
            MacReferenceValue(title: "原暂存设备指纹", value: old.hexString, compact: true)
            #endif
            Divider()
            PhoneRequestFingerprint(api: api, device: draft.device, title: "新设备指纹")
        }
        .padding(16).loginPanel()
        DisclosureGroup("核对账号编号") {
            #if os(iOS)
            PhoneReferenceValue(title: "账号编号", value: draft.device.bundle.account.hexString)
            #else
            MacReferenceValue(title: "账号编号", value: draft.device.bundle.account.hexString, showsHeading: false)
            #endif
        }
        #if os(macOS)
        .disclosureGroupStyle(MacFormDisclosureStyle())
        #endif
        .padding(.horizontal, 4)
        #if os(macOS)
        Text("提交后与管理员核对申请编号和设备指纹。")
            .font(.callout).foregroundStyle(ChirpTheme.secondary)
        #endif
        submitButton(draft)
    }

    private func submitButton(_ draft: Enrollment) -> some View {
        let replacing = app.replacingFingerprint
        return TimelineView(.periodic(from: .now, by: 1)) { _ in
            let remaining = draft.reminder()
            let action: LocalizedMessage = if draft.awaitingReceipt { "查看进度" }
                else if replacing != nil { "替换暂存身份并提交申请" }
                else if draft.staged { "补交申请" }
                else if draft.name == nil { "提交恢复申请" }
                else { "提交注册申请" }
            #if os(macOS)
            let countdown: LocalizedMessage = "\(remaining) 秒后可提交"
            #else
            let countdown: LocalizedMessage = "提交注册申请（\(remaining) 秒）"
            #endif
            let waiting = !draft.staged && remaining > 0
            stepActions(destructive: replacing != nil) {
                Button {
                    if draft.awaitingReceipt { checkProgress(); return }
                    app.run {
                        defer { if app.draft == nil { close() } }
                        try await app.submit(replacing: replacing)
                    }
                } label: {
                    let ready = MessageLabel(action, systemImage: draft.awaitingReceipt ? "doc.text.magnifyingglass" : "paperplane")
                    let timer = MessageLabel(countdown, systemImage: "clock")
                    ZStack {
                        // Measure both labels so the buttons stay put when the timer expires.
                        if draft.saved != nil && !draft.staged {
                            (waiting ? ready : timer).hidden()
                        }
                        waiting ? timer : ready
                    }
                    .monospacedDigit()
                }
                .accessibilityIdentifier("submit-application")
                .disabled(remaining > 0)
            }
        }
    }
}

/// Resolve the public fingerprint when the device changes, independently of
/// the one-second countdown. Do not show the previous device's value.
private struct PhoneRequestFingerprint: View {
    let api: APIClient
    let device: LocalDevice
    let title: LocalizedStringKey
    @State private var fingerprint: String?

    var body: some View {
        Group {
            if let fingerprint {
                #if os(iOS)
                PhoneReferenceValue(title: title, value: fingerprint, size: .compact)
                #else
                MacReferenceValue(title: title, value: fingerprint, compact: true)
                #endif
            } else {
                Label("无法读取设备指纹", systemImage: "exclamationmark.triangle")
                    .font(.subheadline).foregroundStyle(ChirpTheme.warning.foreground)
            }
        }
        .onChange(of: device.bundle, initial: true) { _, bundle in
            fingerprint = try? api.native.verify(bundle).fingerprint.hexString
        }
    }
}

struct PendingIdentityWarning: View {
    let fingerprint: Data
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(macOS)
            Label("继续会覆盖本机暂存的密钥，服务器登记不会自动撤销。要保留原身份，请取消并先登录。",
                  systemImage: "exclamationmark.triangle.fill")
                .fixedSize(horizontal: false, vertical: true)
            MacReferenceValue(title: "将被替换的设备指纹", value: fingerprint.hexString, compact: true)
            #else
            Label("本机暂存的密钥将被覆盖，服务器登记不会撤销。要保留原身份，请取消并先登录。",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            PhoneReferenceValue(title: "将被替换的设备指纹", value: fingerprint.hexString, size: .compact)
            #endif
        }
        .padding(16)
        .chirpNotice(ChirpTheme.danger, radius: 16)
    }
}
