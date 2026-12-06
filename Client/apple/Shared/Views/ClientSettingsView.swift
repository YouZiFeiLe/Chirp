import SwiftUI

/// The account overview is shared; each platform owns its native navigation.
struct ClientSettingsView: View {
    private static let repositoryURL = URL(string: "https://github.com/YouZiFeiLe/Chirp")!

    @Environment(ApplicationSession.self) private var application
    @ObservedObject var call: CallController
    let memberID: String
    let memberName: String
    let logout: () -> Void
    let showProfileSettings: () -> Void
    let showCacheSettings: () -> Void
    let showLogSettings: () -> Void
    let showIdentitySettings: ((IdentitySettingsPage) -> Void)?
    let showAudioSettings: () -> Void
    @ScaledMetric(relativeTo: .body) private var avatarSize = 60
    @ScaledMetric(relativeTo: .body) private var repositoryMarkSize = 20
    @State private var showsDiagnostics = false

    var body: some View {
        Form {
            Section {
                Button(action: showProfileSettings) {
                    HStack(spacing: 18) {
                        IdentityAvatar(name: memberName, identity: memberID, size: min(avatarSize, 84))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: memberName).font(.system(.title2, design: .rounded, weight: .semibold))
                                .foregroundStyle(ChirpTheme.ink)
                            MessageText("让朋友更容易认出你")
                                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                            MessageLabel("编辑个人资料", systemImage: "pencil")
                                .font(.caption.weight(.medium)).foregroundStyle(ChirpTheme.accent)
                                .padding(.top, 2)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 12).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .messageAccessibilityLabel("编辑个人资料")
                .accessibilityValue(Text(verbatim: memberName))
                .accessibilityIdentifier("profile-settings")
            }
            .listRowBackground(ChirpTheme.surface)

            Section {
                action("声音设置", subtitle: "麦克风、扬声器与音频处理", icon: "slider.horizontal.3", action: showAudioSettings)
                    .accessibilityIdentifier("settings-audio-preset")
                action("通话与登录诊断", subtitle: "查看到期时间、附件连接和本机声音", icon: "waveform.path.ecg") { showsDiagnostics = true }
                    .accessibilityIdentifier("settings-diagnostics")
                action("存储与缓存", subtitle: "管理附件与本机存储空间", icon: "externaldrive", action: showCacheSettings)
                    .accessibilityIdentifier("attachment-cache-settings")
                action("日志管理", subtitle: "记录、导出或清除本机日志", icon: "doc.text", action: showLogSettings)
                    .accessibilityIdentifier("log-settings")
                LanguagePicker(title: "界面语言", settingsRow: true)
            } header: { MessageText("使用偏好") }
            .listRowBackground(ChirpTheme.surface)

            if let showIdentitySettings {
                Section {
                    if application.networkClock.status != .ready { NetworkClockNotice(clock: application.networkClock) }
                    action("个人设备", subtitle: "查看、重命名与管理已授权设备", icon: "laptopcomputer.and.iphone") { showIdentitySettings(.devices) }
                        .accessibilityIdentifier("identity-settings-action")
                    action("黑名单", subtitle: "查看被拉黑的用户与设备指纹", icon: "hand.raised") { showIdentitySettings(.blacklist) }
                        .accessibilityIdentifier("blacklist-settings-action")
                    action("授权新设备", subtitle: "扫描或导入新设备的二维码", icon: "qrcode.viewfinder") {
                        if application.networkClock.isReadyNow() { showIdentitySettings(.authorizeDevice) }
                    }
                    .disabled(application.networkClock.status != .ready)
                    .accessibilityIdentifier("authorize-device-settings-action")
                    action("本机身份与数据", subtitle: "查看账号指纹或清空本地数据", icon: "key.horizontal") { showIdentitySettings(.local) }
                        .accessibilityIdentifier("local-identity-settings-action")
                } header: { MessageText("设备与安全") }
                .listRowBackground(ChirpTheme.surface)
            }

            Section {
                LabeledContent {
                    Text(verbatim: call.clientSession?.connection.apiURL.host ?? "—")
                        .foregroundStyle(ChirpTheme.secondary).textSelection(.enabled)
                } label: { MessageText("服务器") }
                LabeledContent {
                    Text(verbatim: appVersion).monospacedDigit().foregroundStyle(ChirpTheme.secondary)
                } label: { MessageText("版本") }
                Link(destination: Self.repositoryURL) {
                    LabeledContent {
                        HStack(spacing: 6) {
                            Image(.gitHubMark)
                                .resizable().scaledToFit()
                                .frame(width: repositoryMarkSize, height: repositoryMarkSize)
                                .foregroundStyle(Color.primary)
                                .accessibilityHidden(true)
                            Text(verbatim: "Chirp")
                                .font(.system(.body, design: .rounded, weight: .semibold))
                                .foregroundStyle(ChirpTheme.accent)
                        }
                    } label: { MessageText("项目地址").foregroundStyle(Color.primary) }
                    .contentShape(.rect)
                }
                .messageAccessibilityLabel("在 GitHub 上查看 Chirp")
                .accessibilityIdentifier("project-repository-link")
            } header: { MessageText("关于 Chirp") }
            .listRowBackground(ChirpTheme.surface)

            Section {
                Button(role: .destructive, action: logout) {
                    MessageLabel("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.body.weight(.medium)).foregroundStyle(ChirpTheme.danger)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .center).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityIdentifier("logout")
            }
            .listRowBackground(ChirpTheme.surface)

            Section {
                MessageText("Chirp 守护你的每一次通话")
                    .font(.caption).foregroundStyle(ChirpTheme.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
        .formStyle(.grouped).chirpForm()
        .sheet(isPresented: $showsDiagnostics) { ServiceDiagnosticsView(call: call) }
        #if os(iOS)
        .messageNavigationTitle("我的")
        .listSectionSpacing(24).navigationBarTitleDisplayMode(.large)
        #endif
    }

    private func action(_ title: LocalizedMessage, subtitle: LocalizedMessage, icon: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) { SettingsRow(title: title, subtitle: subtitle, systemImage: icon) }
            .buttonStyle(.plain)
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return "\(version) (\(build))"
    }
}

#if os(macOS)
extension FocusedValues {
    @Entry var macSettingsPresented: Binding<Bool>?
}

private let settingsAnimation = Animation.easeInOut(duration: 0.18)

extension View {
    // Blur each column separately. Blurring NavigationSplitView itself removes
    // the title bar inset and shifts the content when settings open.
    func blurredForSettings(_ isPresented: Bool) -> some View {
        animation(settingsAnimation) { view in
            view.blur(radius: isPresented ? 8 : 0)
        }
    }
}

struct MacSettingsOverlay: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .disabled(isPresented)
            .scrollDisabled(isPresented)
            .accessibilityHidden(isPresented)
            .toolbar(removing: isPresented ? .title : nil)
            .toolbarBackgroundVisibility(isPresented ? .hidden : .automatic, for: .windowToolbar)
            .overlay {
                ZStack {
                    if isPresented {
                        Color.black.opacity(colorScheme == .dark ? 0.14 : 0.06)
                            .background { if reduceTransparency { ChirpTheme.canvas } }
                            .contentShape(.rect)
                            .onTapGesture { isPresented = false }
                            .accessibilityHidden(true)
                            .transition(.opacity)

                        MacSettingsView(close: { isPresented = false })
                            .padding(44)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                    }
                }
                .ignoresSafeArea()
                .animation(settingsAnimation, value: isPresented)
            }
            .focusedSceneValue(\.macSettingsPresented, $isPresented)
    }
}

private struct MacSettingsView: View {
    @Environment(ApplicationSession.self) private var application
    @Environment(LoginSession.self) private var login
    let close: () -> Void
    @State private var page: IdentitySettingsPage?
    @State private var activeSheet: Detail?
    #if DEBUG
    @Environment(\.chirpDesignPreview) private var isPreview
    @State private var previewProfile = ProfileEditorSample()
    #endif
    private enum Detail: String, Identifiable {
        case profile, audio, cache, logs
        var id: String { rawValue }
    }

    private var pages: [IdentitySettingsPage] {
        let canShowAuthorization = login.session != nil || previewMemberName != nil || !application.identity.savedScopes.isEmpty
        return canShowAuthorization ? [.devices, .blacklist, .authorizeDevice, .local] : [.devices, .blacklist, .local]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ChirpTheme.Radius.card, style: .continuous)
        VStack(spacing: 0) {
            header
            if login.session != nil { ServiceNotices(call: application.call) }
            if let page {
                IdentitySettingsContent(page: page, onReset: close).id(page)
            } else {
                overview
            }
        }
        .frame(maxWidth: 660, maxHeight: 720)
        .background(ChirpTheme.canvas)
        .clipShape(shape)
        .overlay { shape.strokeBorder(ChirpTheme.border.opacity(0.75), lineWidth: 1).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
        .tint(ChirpTheme.accent)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .messageAccessibilityLabel("设置")
        .accessibilityIdentifier("mac-settings-overlay")
        .logScreen("settings")
        .sheet(item: $activeSheet) { detail in
            switch detail {
            case .profile:
                if login.session != nil { ProfileEditView() }
                #if DEBUG
                if login.session == nil && isPreview { ProfileEditor(sample: $previewProfile) }
                #endif
            case .audio: AudioPresetSettingsView(call: application.call)
            case .cache: AttachmentCacheSettingsView()
            case .logs: LogManagementView()
            }
        }
        .onChange(of: login.session?.credential) { if activeSheet != .logs { activeSheet = nil } }
        .onChange(of: pages) { if let page, !pages.contains(page) { self.page = nil } }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                tab(nil)
                ForEach(pages) { tab($0) }
            }
            .padding(3)
            .background(.quaternary, in: .capsule)
            .fixedSize()

            Picker(selection: $page) {
                MessageText("通用").tag(nil as IdentitySettingsPage?)
                ForEach(pages) { page in MessageText(page.title).tag(page) }
            } label: { MessageText("设置") }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, minHeight: 32)
        .overlay(alignment: .trailing) {
            Button(action: close) {
                MessageLabel("关闭", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .frame(width: 22, height: 22)
            }
            .buttonBorderShape(.circle)
            .keyboardShortcut(.cancelAction)
            .messageHelp("关闭")
            .accessibilityIdentifier("close-mac-settings")
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 8)
    }

    private func tab(_ destination: IdentitySettingsPage?) -> some View {
        let selected = page == destination
        return Button { page = destination } label: {
            MessageText(destination?.title ?? "通用")
                .font(.callout.weight(.medium))
                .foregroundStyle(selected ? ChirpTheme.onAccent : ChirpTheme.ink)
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(selected ? ChirpTheme.accent : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var previewMemberName: String? {
        #if DEBUG
        isPreview ? previewProfile.name : nil
        #else
        nil
        #endif
    }

    private func accountOverview(memberID: String, name: String) -> some View {
        ClientSettingsView(call: application.call, memberID: memberID, memberName: name,
            logout: {
                application.call.leave()
                Task { [login] in await login.logout() }
                close()
            },
            showProfileSettings: { activeSheet = .profile }, showCacheSettings: { activeSheet = .cache },
            showLogSettings: { activeSheet = .logs }, showIdentitySettings: nil, showAudioSettings: { activeSheet = .audio })
    }

    @ViewBuilder private var overview: some View {
        if let member = login.session?.member {
            accountOverview(memberID: member.id, name: login.profiles.displayName(for: member.id, fallback: member.displayName))
        } else if let previewMemberName {
            accountOverview(memberID: "design", name: previewMemberName)
        } else {
            Form {
                Section {
                    LanguagePicker(title: "界面语言")
                    Button { activeSheet = .logs } label: { MessageLabel("日志管理", systemImage: "doc.text") }
                        .accessibilityIdentifier("log-settings")
                }
                Section { MessageText("登录后可管理账号、设备与使用偏好。") }
            }.formStyle(.grouped).chirpForm()
        }
    }
}
#endif
