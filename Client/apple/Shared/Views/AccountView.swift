import ChirpMLS
import SwiftUI

private extension View {
    func settingsRowTitle() -> some View {
        font(.body.weight(.medium)).foregroundStyle(ChirpTheme.ink)
    }
}

struct SettingLinkLabel: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let symbol: String
    var colors: ChirpTheme.Swatch = (ChirpTheme.accentSubtle, ChirpTheme.accent)

    var artwork: GullArtwork.Pose?

    var body: some View {
        if let artwork {
            HStack(spacing: 14) {
                SettingsArt(pose: artwork, tint: colors.fill)
                caption
            }
        } else {
            Label { caption } icon: { Image(systemName: symbol) }
            #if os(iOS)
            .labelStyle(PhoneSectionIcon(colors: colors))
            #else
            .chirpSectionIcon()
            #endif
        }
    }

    private var caption: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).settingsRowTitle()
            Text(detail)
                #if os(macOS)
                .font(.callout)
                #else
                .font(.subheadline)
                #endif
                .foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }.padding(.vertical, 4)
    }
}

struct SettingsProjectLink: View {
    enum Page { case repository, privacy }

    let page: Page
    #if os(iOS)
    var showsDetails = false
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif
    private var project: Bool { page == .repository }
    private var destination: URL { project ? ChirpProject.repositoryURL : ChirpProject.privacyURL }

    var body: some View {
        Link(destination: destination) {
            #if os(iOS)
            if showsDetails { accountLabel } else { compactLabel }
            #else
            compactLabel
            #endif
        }
        .buttonStyle(.plain)
        .chirpPlainHover(padding: 6)
        .help(Text(verbatim: destination.absoluteString))
        .messageAccessibilityLabel(project ? "在 GitHub 上查看 Chirp" : "隐私政策与联系方式")
        .accessibilityIdentifier(project ? "project-repository-link" : "privacy-policy-link")
    }

    #if os(iOS)
    @ViewBuilder private var accountLabel: some View {
        if project {
            PhoneAccountRow(title: "项目地址") {
                Image(.gitHubMark).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 23, height: 23)
                    .foregroundStyle(ChirpTheme.ink)
                    .frame(width: 42, height: 42)
                    .background(ChirpTheme.surfaceSubtle, in: .rect(cornerRadius: 13))
            } detail: {
                Text(verbatim: destination.absoluteString)
                    .font(.footnote.weight(.medium)).foregroundStyle(ChirpTheme.link)
            }
        } else {
            PhoneAccountRow(title: "隐私政策与联系方式") {
                SettingsArt(pose: .privacy, tint: ChirpTheme.teal.fill)
            } detail: {
                Text("在 GitHub 查看数据处理说明和反馈渠道")
            }
        }
    }
    #endif

    private var compactLabel: some View {
        HStack(spacing: 12) {
            SettingsArt(pose: project ? .laptop : .privacy,
                        tint: project ? ChirpTheme.hero : ChirpTheme.teal.fill, size: SettingsArt.compactSize)
            Text(project ? "项目地址" : "隐私政策与联系方式")
                .settingsRowTitle()
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 0)
            if project {
                HStack(spacing: 5) {
                    Image(.gitHubMark).resizable().scaledToFit()
                        .frame(width: 15, height: 15).accessibilityHidden(true)
                    #if os(macOS)
                    Text(verbatim: String(destination.path().dropFirst())).fixedSize()
                    #else
                    if !typeSize.isAccessibilitySize {
                        ViewThatFits(in: .horizontal) {
                            Text(verbatim: "GitHub").fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                    #endif
                }
                .font(.callout.weight(.medium))
                .foregroundStyle(ChirpTheme.secondary)
            }
            Image(systemName: "arrow.up.right")
                .font(.callout.weight(.semibold)).foregroundStyle(ChirpTheme.link)
                .accessibilityHidden(true)
        }
        #if os(iOS)
        .frame(minHeight: 48)
        #endif
        .contentShape(.rect)
    }
}

#if os(macOS)
struct MacAboutView: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high).scaledToFit()
                .frame(width: 96, height: 96)
                .accessibilityHidden(true)
            Text("Chirp")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .tracking(-0.8).foregroundStyle(ChirpTheme.ink)
                .padding(.top, 2)
            if let version = ClientVersion() {
                Text("版本 \(version.version) (\(String(version.build)))")
                    .monospacedDigit().foregroundStyle(ChirpTheme.secondary)
                    .textSelection(.enabled).padding(.top, 4)
            }
            VStack(spacing: 10) {
                SettingsProjectLink(page: .repository)
                Divider().overlay(ChirpTheme.separator)
                SettingsProjectLink(page: .privacy)
            }
            .padding(.vertical, 10).padding(.horizontal, 14)
            .macPanel().padding(.horizontal, 22).padding(.top, 22)
        }
        .frame(width: 366)
        .padding(.vertical, 28)
        .background {
            CoastalCover(daylight: .sail, textWidth: 120)
                .frame(height: 156)
                .mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
        }
        .background(ChirpTheme.canvas)
    }
}
#endif

struct SettingsVersionRow: View {
    #if os(macOS)
    private let markSize = SettingsArt.compactSize
    private var markRadius: CGFloat { markSize * 0.28 }
    #else
    private let markSize: CGFloat = 32
    private let markRadius: CGFloat = 9
    #endif

    var body: some View {
        #if os(macOS) && CHIRP_DIRECT_UPDATES
        HStack(spacing: 12) {
            versionInfo
            MacUpdateButton()
        }
        #else
        versionInfo
        #endif
    }

    @ViewBuilder private var versionInfo: some View {
        let version = ClientVersion().map { Text(verbatim: "\($0.version) (\($0.build))") }
        let mark = Image(.chirpBrandMark)
            .resizable().scaledToFit()
            .frame(width: markSize, height: markSize)
            .background(ChirpTheme.markBackground)
            .clipShape(.rect(cornerRadius: markRadius, style: .continuous))
            .frame(width: SettingsArt.compactSize)
            .accessibilityHidden(true)
        let title = Text("关于 Chirp").settingsRowTitle().accessibilityAddTraits(.isHeader)
        let heading = HStack(spacing: 12) { mark; title }
        if let version {
            let value = version.monospacedDigit().textSelection(.enabled)
                .foregroundStyle(ChirpTheme.secondary)
                .accessibilityLabel("Chirp 版本").accessibilityValue(version)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    heading.fixedSize()
                    Spacer(minLength: 0)
                    value.fixedSize()
                }
                #if os(macOS) && CHIRP_DIRECT_UPDATES
                HStack(spacing: 12) {
                    mark
                    VStack(alignment: .leading, spacing: 2) {
                        title
                        value.font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                #else
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    value.font(.subheadline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                #endif
            }
        } else {
            heading
        }
    }
}

struct AboutChirpSection: View {
    var body: some View {
        #if os(macOS)
        Section {
            SettingsVersionRow()
            SettingsProjectLink(page: .repository)
            SettingsProjectLink(page: .privacy)
        }
        #else
        Section {
            PhoneAccountRow(title: "Chirp 版本", showsChevron: false) {
                Image(.chirpBrandMark).resizable().scaledToFit()
                    .frame(width: 42, height: 42)
                    .background(ChirpTheme.markBackground).clipShape(.circle)
            } detail: {
                if let version = ClientVersion() {
                    Text(verbatim: "\(version.version) (\(version.build))")
                        .monospacedDigit().textSelection(.enabled)
                }
            }
            SettingsProjectLink(page: .repository, showsDetails: true)
            SettingsProjectLink(page: .privacy, showsDetails: true)
        } header: {
            Text("关于 Chirp").font(.subheadline.weight(.semibold)).textCase(nil)
                .foregroundStyle(ChirpTheme.secondary)
        }
        #endif
    }
}

#if os(iOS)
private struct PhoneAccountRow<Icon: View, Detail: View>: View {
    let title: LocalizedStringKey
    var destructive = false
    var showsChevron = true
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        HStack(spacing: 14) {
            icon().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium))
                    .foregroundStyle(destructive ? ChirpTheme.danger.foreground : ChirpTheme.ink)
                detail().font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            if showsChevron {
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(ChirpTheme.icon).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 52)
        .contentShape(.rect)
    }
}

struct PhoneSettingsTool: View {
    let title: LocalizedStringKey
    let pose: GullArtwork.Pose
    let tint: Color
    var tile = false

    var body: some View {
        if tile {
            VStack(spacing: 7) {
                SettingsArt(pose: pose, tint: tint, size: 44)
                Text(title).font(.subheadline.weight(.semibold))
                    .foregroundStyle(ChirpTheme.ink)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 5).padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .phonePanel(radius: 18)
            .contentShape(.rect)
        } else {
            HStack(spacing: 12) {
                SettingsArt(pose: pose, tint: tint, size: 38)
                Text(title).settingsRowTitle()
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(ChirpTheme.icon).accessibilityHidden(true)
            }
            .frame(minHeight: 62)
            .contentShape(.rect)
        }
    }
}
#endif

struct LicenseButton: View {
    #if os(iOS)
    var tile = false
    #endif
    @State private var showingLicenses = false

    var body: some View {
        Button { showingLicenses = true } label: {
            #if os(macOS)
            Label("许可声明", systemImage: "checkmark.seal")
            #else
            PhoneSettingsTool(title: "许可声明", pose: .license, tint: ChirpTheme.danger.background, tile: tile)
            #endif
        }
        .accessibilityIdentifier("about-licenses")
        .sheet(isPresented: $showingLicenses) {
            LicenseView()
                #if os(macOS)
                .withPresentationPreferences()
                #endif
                .chirpSheet()
        }
    }
}

struct SettingsArt: View {
    static let compactSize: CGFloat = 38
    let pose: GullArtwork.Pose
    let tint: Color
    #if os(macOS)
    static let regularSize: CGFloat = 48
    #else
    static let regularSize: CGFloat = 42
    #endif
    var size = regularSize

    var body: some View {
        GullArtwork(pose: pose, size: size)
            .offset(y: pose == .language || pose == .palette ? -size * 0.045 : 0)
            .background {
                RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                    .fill(LinearGradient(colors: [tint, tint.opacity(0.42)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .accessibilityHidden(true)
    }
}

struct SettingsLabel: LabelStyle {
    let pose: GullArtwork.Pose
    let tint: Color
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: compact ? 12 : 14) {
            SettingsArt(pose: pose, tint: tint, size: compact ? SettingsArt.compactSize : SettingsArt.regularSize)
            configuration.title.settingsRowTitle()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

#if os(macOS)
@MainActor @ViewBuilder var macAppearanceRows: some View {
    LanguagePicker(title: "显示语言")
        .labelStyle(SettingsLabel(pose: .language, tint: ChirpTheme.hero, compact: true))
        .controlSize(.large)
    AppearancePicker()
        .labelStyle(SettingsLabel(pose: .palette, tint: ChirpTheme.violet.fill, compact: true))
        .controlSize(.large)
}

struct MacSettingsTools: View {
    var signedIn = false
    @State private var showingLogs = false

    var body: some View {
        HStack(spacing: 12) { entries }
        .chirpSectionIcon()
        .buttonStyle(MacNavigationRowStyle())
        .sheet(isPresented: $showingLogs) {
            LogManagementView()
                .safeAreaInset(edge: .top, spacing: 0) {
                    MacPageHeading(title: "日志管理", symbol: "doc.text")
                        .padding(.horizontal, 22).padding(.top, 16)
                        .background(ChirpTheme.canvas)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Button("完成") { showingLogs = false }
                        .macAction(.primary).keyboardShortcut(.defaultAction).macSheetFooter()
                }
                .frame(width: 564)
                .frame(maxHeight: 485)
                .fixedSize(horizontal: false, vertical: true)
                .presentationSizing(.fitted)
                .withPresentationPreferences()
                .chirpSheet()
        }
    }

    @ViewBuilder private var entries: some View {
        if signedIn {
            NavigationLink { AttachmentCacheSettingsView() } label: {
                Label("附件缓存", systemImage: "internaldrive")
                    .labelStyle(SettingsLabel(pose: .folder, tint: ChirpTheme.warning.background))
            }
            .padding(4).macPanel()
            NavigationLink { LogManagementView() } label: {
                logs.labelStyle(SettingsLabel(pose: .journal, tint: ChirpTheme.hero))
            }
            .padding(4).macPanel()
        } else {
            Button { showingLogs = true } label: {
                logs.labelStyle(SettingsLabel(pose: .journal, tint: ChirpTheme.hero, compact: true))
            }
            .accessibilityIdentifier("login-logs")
            .padding(4).macPanel()
        }
        LicenseButton()
            .labelStyle(SettingsLabel(pose: .license, tint: ChirpTheme.danger.background, compact: !signedIn))
            .padding(4).macPanel()
    }

    private var logs: some View {
        Label("日志管理", systemImage: "list.bullet.rectangle")
    }
}
#endif

#if os(iOS)
private struct PhoneIdentityDetails: View {
    let app: ApplicationSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ChirpForm {
                Section {
                    if let account = app.device?.bundle.account {
                        PhoneReferenceValue(title: "账号编号", value: account.hexString)
                    }
                    if let device = app.ownDevice {
                        PhoneReferenceValue(title: "设备编号", value: device.id.hexString)
                        PhoneReferenceValue(title: "设备指纹", value: device.fingerprint.hexString)
                    }
                } header: {
                    Text("本机身份").foregroundStyle(ChirpTheme.teal.ink)
                }
                if let site = app.api?.site {
                    Section {
                        PhoneReferenceValue(title: "服务器地址", value: site.origin)
                        PhoneReferenceValue(title: "服务器编号", value: site.sid.base64URL, groupBase64URL: true)
                        PhoneReferenceValue(title: "服务器根指纹", value: site.pin.base64URL, groupBase64URL: true)
                    } header: {
                        Text("服务器").foregroundStyle(ChirpTheme.accent)
                    }
                }
            }
            .privacySensitive()
            .navigationTitle("本机身份与服务器信息")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}

#endif

struct AccountView: View {
    let app: ApplicationSession
    let audio: CallAudioController
    @Environment(\.scenePhase) private var phase
    @State private var editingProfile = false
    @State private var authorizingDevice = false
    @State private var showCallSettings = false
    @State private var showMicrophoneTest = false
    @State private var confirmLogout = false
    @State private var deletion: AccountDeletionTarget?
    #if os(iOS)
    private enum Tool: Hashable { case cache, logs }
    @State private var tool: Tool?
    @State private var showingIdentity = false
    #endif

    var body: some View {
        NavigationStack {
            ChirpForm {
                Section {
                    #if os(macOS)
                    macProfile.containerValue(\.macFormRole, .plain)
                    #else
                    heroProfileCard
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    #endif
                }
                if let attempt = app.pairingAttempt {
                    Section {
                        #if os(macOS)
                        MacReferenceValue(title: "最近配对的设备编号", value: attempt.device.hexString)
                        #else
                        PhoneReferenceValue(title: "最近配对的设备编号", value: attempt.device.hexString)
                        #endif
                        Text("请与「个人设备」中的本机编号核对。若不同，请退出登录并重新连接，在登录页检查这次配对。")
                            .foregroundStyle(ChirpTheme.warning.foreground)
                    }
                }
                preferences
                if app.device != nil {
                    Section {
                        automaticLogin
                        if let api = app.api, let own = app.device {
                            OwnDevicesView(app: app, api: api, own: own, pairingActive: app.pairing != nil)
                        }
                        #if os(iOS)
                        Button { showingIdentity = true } label: {
                            PhoneAccountRow(title: "本机身份与服务器信息") {
                                SettingsArt(pose: .identity, tint: ChirpTheme.teal.fill)
                            } detail: {
                                Text("查看和复制编号、指纹与服务器地址")
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("account-identity")
                        #else
                        if let id = app.device?.bundle.account {
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 14) {
                                    Label("本机身份", systemImage: "laptopcomputer")
                                        .font(.headline).foregroundStyle(ChirpTheme.teal.ink)
                                    MacReferenceValue(title: "账号编号", value: id.hexString, compact: true)
                                    if let own = app.ownDevice {
                                        MacReferenceValue(title: "设备编号", value: own.id.hexString, compact: true)
                                        MacReferenceValue(title: "设备指纹", value: own.fingerprint.hexString, compact: true)
                                    }
                                    if let site = app.api?.site {
                                        Divider().padding(.vertical, 2)
                                        Label("服务器信息", systemImage: "server.rack")
                                            .font(.headline).foregroundStyle(ChirpTheme.teal.ink)
                                        MacReferenceValue(title: "服务器地址", value: site.origin, compact: true)
                                        MacReferenceValue(title: "服务器编号", value: site.sid.hexString, compact: true)
                                        MacReferenceValue(title: "服务器根指纹", value: site.pin.base64URL,
                                                          groupBase64URL: true, compact: true)
                                    }
                                }
                                .padding(.vertical, 6)
                                .privacySensitive()
                            } label: {
                                SettingLinkLabel(title: "本机身份与服务器信息", detail: "查看和复制编号、指纹与服务器地址",
                                                 symbol: "person.text.rectangle", colors: ChirpTheme.teal, artwork: .identity)
                            }
                            .accessibilityIdentifier("account-identity")
                        }
                        #endif
                    } header: {
                        settingsHeading("设备与安全", tint: ChirpTheme.teal.ink)
                    }
                }
                Section {
                    #if os(macOS)
                    MacSettingsTools(signedIn: true).containerValue(\.macFormRole, .plain)
                    #else
                    PhoneGridLayout(columns: .singleRow) { storageTools }
                        .buttonStyle(ChirpInteractiveCardStyle(radius: 18))
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    #endif
                } header: {
                    settingsHeading("存储与诊断", tint: ChirpTheme.violet.ink)
                }
                AboutChirpSection()
                Section {
                    signOut
                    deleteAccount
                }
            }
            .sheet(item: $deletion) { target in
                AccountDeletionSheet(name: target.name, server: target.api.site.origin,
                                     account: target.own.account.hexString, inCall: app.call != nil) {
                    try await app.deleteAccount(target.own, on: target.api)
                }
                .withPresentationPreferences()
                .chirpSheet()
            }
            #if os(macOS)
            .messageNavigationTitle("账号设置")
            #else
            .navigationTitle("我的")
            // After a pop, the hidden bar can still reserve a large title during overscroll.
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top, spacing: 0) {
                PhoneTabHeading("我的账号")
                    .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 2)
                    .background(ChirpTheme.canvas)
            }
            .contentMargins(.bottom, 28, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .all)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingIdentity) {
                PhoneIdentityDetails(app: app).chirpSheet()
            }
            .navigationDestination(item: $tool) { selection in
                Group {
                    switch selection {
                    case .cache: AttachmentCacheSettingsView()
                    case .logs: LogManagementView()
                    }
                }
                .toolbar(app.call == nil && app.pairing == nil ? .hidden : .automatic, for: .tabBar)
            }
            #endif
            .navigationDestination(isPresented: $authorizingDevice) { authorizeDevice }
            .sheet(isPresented: $editingProfile) {
                ProfileEditView(app: app)
                    #if os(macOS)
                    .withPresentationPreferences()
                    #endif
                    .chirpSheet()
            }
            .sheet(isPresented: $showMicrophoneTest) { MicrophoneTestView(audio: audio).chirpSheet() }
            .sheet(isPresented: $showCallSettings) {
                if let call = app.call { AudioPresetSettingsView(call: call).chirpSheet() }
            }
            .onChange(of: app.call == nil) { _, ended in
                if ended { showCallSettings = false }
                else { showMicrophoneTest = false }
            }
        }
    }

    private var signOut: some View {
        accountAction("退出登录", symbol: "rectangle.portrait.and.arrow.right", pose: .signOut, message: logoutMessage) {
            confirmLogout = true
        }
        .disabled(app.busy)
        .accessibilityIdentifier("sign-out")
        #if os(macOS)
        .sheet(isPresented: $confirmLogout) {
            MacDecisionSheet(title: "退出登录", symbol: "rectangle.portrait.and.arrow.right",
                             tone: app.call == nil ? ChirpTheme.info : ChirpTheme.warning) {
                HStack(spacing: 12) {
                    ProfileAvatar(name: app.name, account: app.device?.bundle.account, size: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: app.name).font(.headline).lineLimit(2)
                        if let server = app.api?.site.authority {
                            Text(verbatim: server).foregroundStyle(ChirpTheme.secondary).lineLimit(2)
                        }
                    }
                }.privacySensitive()
                if app.call != nil {
                    Label("退出将结束当前通话并清空本次聊天记录。", systemImage: "phone.down.fill")
                        .font(.body.weight(.medium)).foregroundStyle(ChirpTheme.warning.foreground)
                }
                Text("账号会保留在此 Mac 上，下次需手动登录。").lineSpacing(3)
            } action: {
                Button("退出登录", role: .destructive) {
                    confirmLogout = false
                    app.run { await app.logout() }
                }
                .macAction(.danger).disabled(app.busy)
            }
        }
        #else
        .chirpConfirmation("退出登录", isPresented: $confirmLogout) {
            Button("退出登录", role: .destructive) { app.run { await app.logout() } }
            Button("取消", role: .cancel) {}
        } message: { logoutMessage }
        #endif
    }

    @ViewBuilder private var deleteAccount: some View {
        if let api = app.api, let own = app.ownDevice {
            accountAction("删除账号", symbol: "trash", pose: .deleteAccount,
                          message: Text("永久删除本站账号及关联数据，所有设备都会退出。")) {
                deletion = AccountDeletionTarget(name: app.name, own: own, api: api)
            }
            .accessibilityIdentifier("delete-account")
            .disabled(app.busy || app.pairing != nil)
        }
    }

    private func accountAction(_ title: LocalizedStringKey, symbol: String, pose: GullArtwork.Pose,
                               message: Text, action: @escaping () -> Void) -> some View {
        let deleting = pose == .deleteAccount
        let tint = deleting ? ChirpTheme.danger.background : ChirpTheme.hero
        #if os(iOS)
        return Button(role: .destructive, action: action) {
            PhoneAccountRow(title: title, destructive: deleting) {
                SettingsArt(pose: pose, tint: tint)
            } detail: {
                if deleting {
                    Text("永久删除本站账号，所有设备将失去访问权限")
                } else if app.call != nil {
                    message
                } else {
                    Text("退出当前登录，本机账号会保留")
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityHint(message)
        #else
        return HStack(spacing: 14) {
            SettingsArt(pose: pose, tint: tint, size: 44)
            message.font(.callout).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(role: .destructive, action: action) {
                Label(title, systemImage: symbol)
                    .labelStyle(.titleAndIcon).frame(minWidth: 112)
            }
            .macAction(deleting ? .quietDanger : .neutral, compact: true)
            .fixedSize()
        }
        #endif
    }

    private var logoutMessage: Text {
        app.call != nil ? Text("退出将结束当前通话并清空本次聊天记录。") : Text("退出后，本机保留账号身份，并关闭下次自动登录。")
    }

    private var automaticLogin: some View {
        Toggle(isOn: Binding(get: { app.automaticLogin }, set: { enabled in
            app.run { try await app.setAutomaticLogin(enabled) }
        })) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("下次自动登录")
                    Text("账号已在其他设备登录时跳过")
                        #if os(macOS)
                        .font(.callout)
                        #else
                        .font(.footnote)
                        #endif
                        .foregroundStyle(ChirpTheme.secondary)
                }
            } icon: {
                Image(systemName: "lock.open")
            }
            .labelStyle(SettingsLabel(pose: .key, tint: ChirpTheme.warning.background))
        }
        .disabled(app.busy)
        .accessibilityLabel("下次自动登录")
        .accessibilityHint("账号已在其他设备登录时跳过")
        .accessibilityIdentifier("setting-auto-login")
    }

    private func settingsHeading(_ title: LocalizedStringKey, tint: Color) -> some View {
        Text(title)
            #if os(macOS)
            .font(.system(size: 15, weight: .semibold)).padding(.leading, 4)
            #else
            .font(.subheadline.weight(.semibold)).textCase(nil)
            #endif
            .foregroundStyle(tint)
    }

    private var preferences: some View {
        Section {
            #if os(macOS)
            HStack(spacing: 22) {
                language.frame(minWidth: 250, maxWidth: .infinity)
                Rectangle().fill(ChirpTheme.separator).frame(width: 1, height: 32)
                appearance.frame(minWidth: 250, maxWidth: .infinity)
            }
            .controlSize(.large)
            #else
            LanguagePicker(title: "显示语言")
            AppearancePicker()
            #endif
            Button {
                if app.call != nil { showCallSettings = true }
                else { showMicrophoneTest = true }
            } label: {
                #if os(macOS)
                SettingLinkLabel(title: "声音与麦克风",
                                 detail: app.call != nil ? "切换设备、调节音量与降噪" : "选择设备和预设，在本机试听麦克风",
                                 symbol: "speaker.wave.2", colors: ChirpTheme.teal, artwork: .microphone)
                #else
                HStack {
                    SettingLinkLabel(title: app.call != nil ? "声音设置" : "入房前声音设置",
                                     detail: app.call != nil ? "切换播放设备、调整语音激活和降噪" : "选择声音预设，试听麦克风",
                                     symbol: "mic", colors: ChirpTheme.teal, artwork: .microphone)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                        .foregroundStyle(ChirpTheme.icon).accessibilityHidden(true)
                }
                .contentShape(.rect)
                #endif
            }
            .chirpNavigationRow()
            .disabled(app.call == nil && app.busy)
            .accessibilityIdentifier("open-call-settings")
        } header: {
            settingsHeading("应用设置", tint: ChirpTheme.accent)
        }
    }

    #if os(macOS)
    private var language: some View {
        LanguagePicker(title: "显示语言")
            .labelStyle(SettingsLabel(pose: .language, tint: ChirpTheme.hero))
    }

    private var appearance: some View {
        AppearancePicker()
            .labelStyle(SettingsLabel(pose: .palette, tint: ChirpTheme.violet.fill))
    }
    #endif

    private var portrait: some View {
        Button { editingProfile = true } label: {
            ProfileAvatar(name: app.name, account: app.device?.bundle.account, size: 72)
                .padding(3).background(ChirpTheme.surface, in: .circle)
                .shadow(color: ChirpTheme.shadow, radius: 5, y: 2)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help("编辑个人资料")
        .accessibilityHidden(true)
    }

    private var profileIdentity: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(verbatim: app.name)
                    #if os(macOS)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    #else
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    #endif
                    .foregroundStyle(ChirpTheme.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if app.isAdmin {
                    ChirpStatusPill("管理员", symbol: "checkmark.shield.fill", tone: ChirpTheme.info)
                        .fixedSize()
                }
            }
            if let server = app.api?.site.authority {
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").imageScale(.small).accessibilityHidden(true)
                    Text(verbatim: server).lineLimit(1).truncationMode(.middle)
                }
                #if os(iOS)
                .font(.subheadline)
                .minimumScaleFactor(0.88)
                #endif
                .foregroundStyle(ChirpTheme.secondary)
            }
        }
    }

    @ViewBuilder private var profileActions: some View {
        Button { editingProfile = true } label: {
            Label("编辑个人资料", systemImage: "pencil")
        }
        #if os(macOS)
        .macAction(.primary, compact: true)
        #else
        .phoneAction(.primary, expand: true)
        #endif
        .accessibilityIdentifier("edit-profile")

        Button { authorizingDevice = true } label: {
            Label("授权新设备", systemImage: "qrcode.viewfinder")
        }
        #if os(macOS)
        .macAction(.neutral, compact: true)
        #else
        .phoneAction(.neutral, expand: true, outlined: true)
        #endif
        .accessibilityIdentifier("authorize-new-device")
    }

    #if os(macOS)
    private var macProfile: some View {
        HStack(spacing: 18) {
            portrait
            VStack(alignment: .leading, spacing: 10) {
                profileIdentity
                HStack(spacing: 10) { profileActions }.fixedSize()
            }
            .frame(maxWidth: 342, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.vertical, 18)
        .background { CoastalCover(daylight: .sail, textWidth: 440) }
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .privacySensitive()
    }
    #else
    @ViewBuilder private var storageTools: some View {
        Button { tool = .cache } label: {
            PhoneSettingsTool(title: "附件缓存", pose: .folder, tint: ChirpTheme.warning.background, tile: true)
        }
        .accessibilityHint("查看占用空间，清理临时文件")
        .accessibilityIdentifier("account-cache")

        Button { tool = .logs } label: {
            PhoneSettingsTool(title: "日志管理", pose: .journal, tint: ChirpTheme.hero, tile: true)
        }
        .accessibilityHint("管理本机记录，导出排查问题所需的日志")
        .accessibilityIdentifier("account-logs")

        LicenseButton(tile: true)
    }

    private var heroProfileCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                portrait
                // Leave the sail clear of long names and addresses.
                profileIdentity.frame(maxWidth: 172, alignment: .leading)
                    .padding(.trailing, 60)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background { CoastalCover(daylight: .sail, textWidth: 222) }
            PhoneActionRowLayout { profileActions }
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 16).padding(.vertical, 14)
        }
        .background(ChirpTheme.surface)
        .clipShape(.rect(cornerRadius: 20))
        .shadow(color: ChirpTheme.shadow.opacity(0.5), radius: 10, y: 4)
        .privacySensitive()
    }
    #endif

    private var authorizationCodeInput: some View {
        CodeInput(purpose: .verification) { code in
            app.run {
                guard let api = app.api, let own = app.device else { throw MLSError.rejected }
                try await app.begin(DevicePairingSession.scanDevice(api, own: own, code: code))
            }
        }
        .disabled(app.busy || app.networkClock.status != .ready)
        .frame(maxWidth: .infinity)
    }

    private func authorizeStep(_ title: LocalizedStringKey, _ instruction: LocalizedStringKey, index: Int) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text(verbatim: String(index))
                .font(.system(.headline, design: .rounded, weight: .bold))
                .foregroundStyle(ChirpTheme.accent)
                .frame(width: 32, height: 32)
                .background(ChirpTheme.accentSubtle, in: .circle)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).foregroundStyle(ChirpTheme.ink)
                Text(instruction)
                    .font(.subheadline).lineSpacing(2).foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var authorizeDevice: some View {
        Group {
            #if os(iOS)
            ScrollView {
                VStack(spacing: 22) {
                    PhoneCoastalHeading(scene: .sail) {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("只授权你自己的设备。", systemImage: "lock.shield.fill")
                                .font(.headline)
                            if let site = app.api?.site {
                                Text(verbatim: site.authority)
                                    .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                                    .privacySensitive()
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        authorizeStep("连接服务器", "在新设备上连接同一服务器，选择「由已有设备授权本机」。", index: 1)
                        Divider().padding(.leading, 46)
                        authorizeStep("扫描二维码", "用本机扫描新设备上的二维码。", index: 2)
                        Divider().padding(.leading, 46)
                        authorizeStep("核对三组安全码", "对照两块屏幕，三组数字都相同才确认。", index: 3)
                    }
                    .padding(18).phonePanel()
                    NetworkClockNotice(clock: app.networkClock)
                    authorizationCodeInput
                    if app.busy { ProgressView() }
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(ChirpTheme.canvas)
            #else
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MacPageHeading(title: "授权新设备", symbol: "qrcode.viewfinder")
                    VStack(alignment: .leading, spacing: 16) {
                        authorizeStep("连接服务器", "在新设备上连接同一服务器，选择「由已有设备授权本机」。", index: 1)
                        if let site = app.api?.site {
                            Label {
                                Text(verbatim: site.authority).textSelection(.enabled)
                            } icon: { Image(systemName: "lock.fill") }
                            .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                            .padding(.leading, 46).padding(.top, -8)
                            .privacySensitive()
                        }
                        Divider().padding(.leading, 46)
                        authorizeStep("扫描二维码", "用这台 Mac 扫描新设备上的二维码。", index: 2)
                        Divider().padding(.leading, 46)
                        authorizeStep("核对三组安全码", "对照两块屏幕，三组数字都相同才确认。", index: 3)
                    }
                    .padding(22).macPanel()
                    Label("只授权你自己的设备。", systemImage: "lock.shield")
                        .font(.headline).foregroundStyle(ChirpTheme.warning.foreground)
                    NetworkClockNotice(clock: app.networkClock)
                    authorizationCodeInput
                    if app.busy { ProgressView().frame(maxWidth: .infinity) }
                }
                .frame(maxWidth: 488)
                .padding(32)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .background(ChirpTheme.canvas)
            #endif
        }
        .navigationTitle("授权新设备")
        .task(id: phase) {
            if phase == .active { await app.networkClock.monitor() }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
