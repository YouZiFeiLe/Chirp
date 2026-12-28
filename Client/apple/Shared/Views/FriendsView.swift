import SwiftUI

#if os(macOS)
typealias DeviceReference = MacReferenceValue
#else
typealias DeviceReference = PhoneReferenceValue
#endif

struct DeviceReferences: View {
    let peer: TrustedDevice
    enum Layout { case full, friend, blocked }
    var layout: Layout = .full

    @ViewBuilder private var identifiers: some View {
        DeviceReference(title: "账号编号", value: peer.account.hexString)
        DeviceReference(title: "设备编号", value: peer.id.hexString)
    }

    private var fingerprint: some View {
        DeviceReference(title: "设备指纹", value: peer.fingerprint.hexString)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(iOS)
            switch layout {
            case .full:
                identifiers
                fingerprint
            case .friend:
                fingerprint
                identifiers
            case .blocked:
                fingerprint
                DisclosureGroup("账号与设备编号") { identifiers }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            #else
            if layout == .full {
                identifiers
                fingerprint
            } else {
                fingerprint
                DisclosureGroup("账号与设备编号") { identifiers }
                    .disclosureGroupStyle(MacInnerDisclosureStyle())
            }
            #endif
        }
        .privacySensitive()
    }
}

struct FriendsView: View {
    let app: ApplicationSession
    let browseRooms: () -> Void
    @State private var blacklist = false
    @State private var managingSeen = false
    @State private var showingStorage = false

    private func manageDevices() {
        if app.cleanupCandidates.isEmpty { showingStorage = true }
        else { managingSeen = true }
    }

    private var accounts: [[FriendDevice]] {
        Dictionary(grouping: app.trust.devices, by: \.device.account).values.sorted { a, b in
            let order = a[0].label.localizedStandardCompare(b[0].label)
            return order == .orderedSame ? a[0].id.lexicographicallyPrecedes(b[0].id) : order == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack {
            directory
                #if os(macOS)
                .messageNavigationTitle("好友")
                .toolbar {
                    if !blacklist {
                        ToolbarItem(placement: .primaryAction) {
                            Button("管理未核验设备", systemImage: "externaldrive", action: manageDevices)
                                .labelStyle(.titleAndIcon)
                                .help("管理未核验设备")
                                .accessibilityIdentifier("manage-unverified-devices")
                        }
                    }
                }
                #else
                .navigationTitle("好友")
                .toolbar(.hidden, for: .navigationBar)
                #endif
                #if os(macOS)
                .alert("没有需要清理的设备", isPresented: $showingStorage) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text("只会列出未在使用且从未核验过的设备。已核验的好友不受影响。")
                }
                #else
                .alert("个人信任库", isPresented: $showingStorage) {
                    Button("好", role: .cancel) {}
                } message: {
                    let used = app.book.encoded.count
                    Text("已用 \(used) 字节，共 \(TrustBook.limit) 字节。\n当前没有可清理的数据。")
                }
                #endif
                .navigationDestination(isPresented: $managingSeen) {
                    ManageSeenDevices(app: app)
                }
                .navigationDestination(for: Data.self) { fingerprint in
                    FriendDeviceDetails(app: app, fingerprint: fingerprint)
                }
                .privacySensitive()
        }
        #if os(iOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if app.busy && app.pairing == nil { ChirpProgressNotice() }
        }
        #endif
    }

    private var denied: [TrustedDevice] {
        app.blacklisted.sorted { $0.id.lexicographicallyPrecedes($1.id) }
    }

    private var directory: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            PhoneTabHeading("好友") {
                if !blacklist && !app.trust.devices.isEmpty {
                    PhoneManageDevicesButton(action: manageDevices)
                }
            }
            .padding(.horizontal, 20).padding(.top, 12)
            #endif
            FriendCategories(blacklist: $blacklist)
                #if os(macOS)
                .padding(.horizontal, 22).padding(.vertical, 16)
                #else
                .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 4)
                #endif
            if blacklist ? app.blacklisted.isEmpty : app.trust.devices.isEmpty {
                FriendsEmptyState(blacklist: blacklist, inRoom: app.call != nil,
                                  browseRooms: browseRooms, manageDevices: manageDevices)
            } else {
                ChirpForm {
                    if blacklist { blocked } else { friends }
                }
                .id(blacklist)
            }
        }
        .foregroundStyle(ChirpTheme.ink)
        .background(ChirpTheme.canvas.ignoresSafeArea())
    }

    private var friends: some View {
        let groups = accounts
        return Section {
            ForEach(groups, id: \.first?.device.account) { devices in
                FriendAccountCard(app: app, peer: devices[0], devices: devices)
            }
        } header: {
            #if os(macOS)
            VStack(alignment: .leading, spacing: 5) {
                MessageText("\(groups.count) 位好友 · \(app.trust.devices.count) 台设备")
                Text("好友换用新设备时，需要单独核验。")
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
            }
            #else
            PhonePageSummary(title: "\(groups.count) 位好友 · \(app.trust.devices.count) 台设备",
                             detail: "备注按账号保存。新设备需单独核验。", pose: .friends)
            #endif
        } footer: {
        }
    }

    private func blockedName(_ device: TrustedDevice) -> some View {
        let name = app.profileName(device.account) ?? String(device.account.hexString.prefix(16))
        return Text(verbatim: name).font(.headline)
    }

    @ViewBuilder private func blockedReasons(_ device: TrustedDevice) -> some View {
        if app.isBanned(device) {
            ChirpStatusPill("账号已封禁", tone: ChirpTheme.danger).fixedSize()
        }
        if app.isRevoked(device) {
            ChirpStatusPill("设备已撤销", tone: ChirpTheme.danger).fixedSize()
        }
    }

    private var blocked: some View {
        Section {
            ForEach(denied) { device in
                DisclosureGroup {
                    DeviceReferences(peer: device, layout: .blocked).padding(.vertical, 8)
                } label: {
                    HStack(spacing: 12) {
                        ProfileAvatar(name: app.profileName(device.account) ?? String(device.account.hexString.prefix(2)),
                                      account: device.account, size: 44)
                        VStack(alignment: .leading, spacing: 6) {
                            #if os(macOS)
                            HStack(spacing: 8) {
                                blockedName(device).lineLimit(2)
                                blockedReasons(device).fixedSize()
                            }
                            #else
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    blockedName(device).fixedSize()
                                    Spacer(minLength: 0)
                                    blockedReasons(device)
                                }
                                VStack(alignment: .leading, spacing: 6) {
                                    blockedName(device).fixedSize(horizontal: false, vertical: true)
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 6) { blockedReasons(device) }
                                        VStack(alignment: .leading, spacing: 4) { blockedReasons(device) }
                                    }
                                }
                            }
                            #endif
                            MessageText("设备编号 \(String(device.id.hexString.prefix(16)))")
                                .font(.caption.monospaced())
                                .foregroundStyle(ChirpTheme.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            #if os(iOS)
            PhonePageSummary(title: "\(app.blacklisted.count) 台设备",
                                detail: "由服务器提供，仅供查看。移除信任或核验失败不会将设备加入黑名单。", pose: .privacy)
            #else
            VStack(alignment: .leading, spacing: 5) {
                MessageText("\(app.blacklisted.count) 台设备")
                Text("由服务器提供，仅供查看。移除信任或核验失败不会将设备加入黑名单。")
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
            }
            #endif
        } footer: {
        }
    }
}

struct FriendCategories: View {
    @Binding var blacklist: Bool

    var body: some View {
        ChirpCategoryPicker(selection: $blacklist, options: [
            .init(id: false, title: "已核验设备", icon: "person.2", identifier: "friends-verified"),
            .init(id: true, title: "黑名单", icon: "shield.slash", identifier: "friends-blocked")
        ])
        #if os(macOS)
        .frame(maxWidth: 336)
        #else
        .frame(maxWidth: 440)
        #endif
        .accessibilityLabel("好友列表")
    }
}

#if os(iOS)
struct PhoneManageDevicesButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text("管理未核验设备")
                Image(systemName: "chevron.forward").imageScale(.small).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ChirpTheme.link)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("manage-unverified-devices")
    }
}
#endif

struct FriendsEmptyState: View {
    let blacklist: Bool
    let inRoom: Bool
    let browseRooms: () -> Void
    let manageDevices: () -> Void

    var body: some View {
        ScrollView {
            content.padding(24).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var content: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            GullArtwork(pose: blacklist ? .privacy : .friends, size: 148)
            #else
            GullArtwork(pose: .friends, size: 148)
                .overlay(alignment: .bottomTrailing) {
                    if blacklist {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(ChirpTheme.success.foreground)
                            .frame(width: 48, height: 48)
                            .background(ChirpTheme.success.background, in: .circle)
                            .padding(4).background(ChirpTheme.canvas, in: .circle)
                            .accessibilityHidden(true)
                    }
                }
            #endif
            Text(blacklist ? "黑名单为空" : "还没有核验过的好友")
                #if os(macOS)
                .font(.system(.title, design: .rounded, weight: .semibold))
                #else
                .font(.system(.title2, design: .rounded, weight: .bold))
                #endif
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("friends-empty-title")
                .padding(.top, 14)
            Group {
                if blacklist {
                    Text("服务器没有列出被封禁或撤销的设备。")
                } else {
                    Text("和好友加入同一房间，打开对方的「成员详情」，选择「发起核验」。")
                }
            }
            #if os(macOS)
            .font(.body)
            #else
            .font(.callout)
            #endif
            .lineSpacing(4)
            .foregroundStyle(ChirpTheme.secondary)
            .frame(maxWidth: 330)
            .padding(.top, 9)
            if !blacklist {
                Button(action: browseRooms) {
                    Label(inRoom ? "返回房间" : "查看房间", systemImage: "waveform")
                }
                #if os(macOS)
                .chirpPrimaryAction()
                #else
                .phoneAction(.primary)
                #endif
                .accessibilityIdentifier("friends-browse-rooms")
                .padding(.top, 22)
                #if os(iOS)
                PhoneManageDevicesButton(action: manageDevices)
                    .padding(.top, 6)
                #endif
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct FriendAccountCard: View {
    let app: ApplicationSession
    let peer: FriendDevice
    let devices: [FriendDevice]
    @State private var editing: FriendDevice?
    @State private var draft = ""
    #if os(iOS)
    @State private var noteHeight: CGFloat = 212
    #endif

    var body: some View {
        DisclosureGroup {
            #if os(iOS)
            // In Form each NavigationLink needs its own row. Wrapping multiple
            // links in a single VStack causes one tap to open every device.
            note
            ForEach(devices) { device in
                NavigationLink(value: device.device.fingerprint) {
                    DeviceSummary(app: app, friend: device).padding(.vertical, 3)
                }
                .accessibilityHint("查看设备和指纹")
            }
            Text("平台由设备上报，以最近一次核验的记录为准。")
                .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #else
            VStack(alignment: .leading, spacing: 12) {
                note
                ForEach(devices) { device in
                    Divider()
                    NavigationLink(value: device.device.fingerprint) {
                        HStack(spacing: 12) {
                            DeviceSummary(app: app, friend: device)
                            Spacer(minLength: 0)
                            Text("查看设备和指纹").font(.callout)
                                .foregroundStyle(ChirpTheme.accent)
                        }
                        .contentShape(.rect)
                    }
                    .chirpNavigationRow()
                }
                Text("平台由设备上报，以最近一次核验的记录为准。")
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
            }
            .padding(.vertical, 8)
            #endif
        } label: {
            HStack(spacing: 12) {
                ProfileAvatar(name: peer.label, account: peer.device.account, size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: peer.label).font(.headline).lineLimit(2)
                    if let siteName = app.profileName(peer.device.account), siteName != peer.label {
                        Group {
                            MessageText("服务器昵称 \(siteName)")
                        }
                        .font(.footnote)
                        .foregroundStyle(ChirpTheme.secondary)
                        .lineLimit(1)
                    }
                }
                #if os(macOS)
                if editing == peer {
                    MacAccountCode(account: peer.device.account).fixedSize()
                }
                #endif
                Spacer(minLength: 0)
                let count = devices.count { !app.authorizationCurrent || app.revoked.contains($0.id) }
                if count > 0 {
                    ChirpStatusPill(message: "\(count) 台授权不可用", tone: ChirpTheme.warning).fixedSize()
                } else {
                    ChirpStatusPill(message: "\(devices.count) 台设备", tone: ChirpTheme.success).fixedSize()
                }
            }
            .padding(.vertical, 4)
        }
        .onChange(of: peer) { editing = nil }
    }

    private var editButton: some View {
        #if os(macOS)
        Button("编辑私人备注", systemImage: "pencil") {
            draft = peer.label
            editing = peer
        }
        #else
        Button {
            draft = peer.label
            editing = peer
        } label: { Label("编辑备注", systemImage: "pencil") }
        #endif
    }

    private func save(_ original: FriendDevice) {
        guard !app.busy, editing == original, peer == original,
              let label = FriendDevice.normalizedLabel(draft), label != original.label else { return }
        app.run {
            try await app.rename(original, to: label)
            editing = nil
        }
    }

    @ViewBuilder private var note: some View {
        #if os(iOS)
        editButton.labelStyle(.titleAndIcon).phoneAction().adaptiveActionRow {
            PhoneAccountPrefix(value: String(peer.device.account.hexString.prefix(12)))
                .font(.caption.monospaced()).foregroundStyle(ChirpTheme.secondary)
        }
        .sheet(item: $editing) { original in
            noteEditor(original)
        }
        #else
        if editing == peer {
            VStack(alignment: .leading, spacing: 10) {
                FriendLabelField(text: $draft, focusOnAppear: true)
                    .onSubmit { save(peer) }
                let label = FriendDevice.normalizedLabel(draft)
                HStack(spacing: 10) {
                    Spacer()
                    Button("取消", role: .cancel) { editing = nil }
                        .macAction(.neutral).keyboardShortcut(.cancelAction)
                    Button("保存私人备注") { save(peer) }
                        .macAction(.primary)
                        .disabled(label == nil || label == peer.label)
                }
            }
            .disabled(app.busy)
        } else {
            HStack {
                MacAccountCode(account: peer.device.account)
                Spacer()
                editButton.labelStyle(.titleAndIcon).macAction(.secondary, compact: true)
            }
        }
        #endif
    }

    #if os(iOS)
    // The tab heading, segmented control and keyboard leave little space for
    // an inline form. Keep both actions in reach while the keyboard is open.
    private func noteEditor(_ original: FriendDevice) -> some View {
        let label = FriendDevice.normalizedLabel(draft)
        let siteName = app.profileName(original.device.account)
        let canSave = label != nil && label != original.label
        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        ProfileAvatar(name: siteName ?? original.label, account: original.device.account, size: 48)
                        VStack(alignment: .leading, spacing: 4) {
                            Group {
                                if let siteName {
                                    MessageText("服务器昵称 \(siteName)")
                                } else {
                                    Text(verbatim: original.label)
                                }
                            }
                            .font(.headline).lineLimit(2)
                            PhoneAccountPrefix(value: String(original.device.account.hexString.prefix(12)) + "…")
                                .font(.subheadline.monospaced()).foregroundStyle(ChirpTheme.secondary)
                        }
                    }
                    FriendLabelField(text: $draft, focusOnAppear: true)
                        .disabled(app.busy)
                        .onSubmit { save(original) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { noteHeight = $0 }
                .privacySensitive()
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle("编辑备注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { editing = nil }
                        .disabled(app.busy)
                        .accessibilityIdentifier("cancel-friend-label")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if app.busy {
                        ProgressView()
                    } else {
                        Button { save(original) } label: {
                            Text("保存")
                                .foregroundStyle(canSave ? Color.white : ChirpTheme.disabledForeground)
                                .opacity(canSave ? 1 : 0.6)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(ChirpTheme.accent)
                        .disabled(!canSave)
                        .accessibilityIdentifier("save-friend-label")
                    }
                }
            }
        }
        .sessionNotice(app)
        .presentationDetents([.height(noteHeight + 80)])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(app.busy || draft != original.label)
        .chirpSheet()
    }
    #endif
}

private struct DeviceSummary: View {
    let app: ApplicationSession
    let friend: FriendDevice
    var showPrefix = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { badges }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { badges }
            }
            if showPrefix {
                MessageText("设备指纹 \(friend.device.shortFingerprint)")
                    .font(.footnote.monospaced()).foregroundStyle(ChirpTheme.secondary)
            }
        }
    }

    @ViewBuilder private var badges: some View {
        let allowed = app.authorizationCurrent && !app.revoked.contains(friend.id)
        PlatformBadge(platform: friend.platform)
        ChirpStatusPill(allowed ? "授权有效" : "授权不可用",
                        symbol: allowed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                        tone: allowed ? ChirpTheme.success : ChirpTheme.warning)
    }
}

private struct FriendDeviceDetails: View {
    let app: ApplicationSession
    let fingerprint: Data
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingRemoval = false

    private var peer: FriendDevice? { app.trust.devices.first { $0.device.fingerprint == fingerprint } }

    var body: some View {
        ChirpForm {
            if let peer {
                Section {
                    HStack(spacing: 14) {
                        ProfileAvatar(name: peer.label, account: peer.device.account, size: 60)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(verbatim: peer.label)
                                .font(.system(.title3, design: .rounded, weight: .bold))
                                .fixedSize(horizontal: false, vertical: true)
                            if let name = app.profileName(peer.device.account) {
                                MessageText("服务器昵称 \(name)（仅供参考）")
                                    .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                            }
                            DeviceSummary(app: app, friend: peer, showPrefix: false)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    DeviceReferences(peer: peer.device, layout: .friend)
                }
                Section {
                    #if os(macOS)
                    HStack(spacing: 20) {
                        Text("只移除这台设备的信任，不影响通话或好友的其他设备。")
                            .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        Spacer()
                        ChirpDestructiveButton("移除信任") { confirmingRemoval = true }
                    }
                    .sheet(isPresented: $confirmingRemoval) {
                        MacDecisionSheet(title: "移除此设备的信任？", symbol: "laptopcomputer.and.iphone", tone: ChirpTheme.warning) {
                            HStack(spacing: 12) {
                                ProfileAvatar(name: peer.label, account: peer.device.account, size: 48)
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(verbatim: peer.label).font(.headline)
                                    DeviceSummary(app: app, friend: peer)
                                }
                            }
                            Text("这台 Mac 将取消对该设备的核验并隐藏备注，其他设备不受影响。你们仍可通话，也可以在房间里重新核验。")
                                .lineSpacing(3)
                        } action: {
                            Button("移除信任", role: .destructive) {
                                confirmingRemoval = false
                                app.run { try await app.forget(peer.device) }
                            }
                            .macAction(.danger)
                        }
                        .privacySensitive()
                    }
                    #else
                    ChirpDestructiveButton("移除信任") { confirmingRemoval = true }
                        .chirpConfirmation("移除此设备的信任？", isPresented: $confirmingRemoval) {
                            Button("移除信任", role: .destructive) { app.run { try await app.forget(peer.device) } }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("只在本机取消对「\(peer.label)」（指纹 \(peer.device.shortFingerprint)）的核验并隐藏该设备的备注。其他设备不受影响。你们仍可通话，随时在房内重新核验。")
                        }
                    #endif
                }
            }
        }
        #if os(macOS)
        .messageNavigationTitle("好友设备")
        #else
        .navigationTitle("好友设备")
        #endif
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(app.call == nil && app.roomJoin == nil ? .hidden : .automatic, for: .tabBar)
        #endif
        .privacySensitive()
        .disabled(app.busy)
        .onChange(of: peer, initial: true) { _, current in if current == nil { dismiss() } }
    }
}

#if os(iOS)
/// A checkmark means inclusion in the next review, not a change to trust.
private struct PhoneDeviceSelection: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(configuration.isOn ? ChirpTheme.accent : ChirpTheme.icon)
                    .accessibilityHidden(true)
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
#endif

private struct ManageSeenDevices: View {
    let app: ApplicationSession
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<Data>()
    @State private var preview: TrustBook.Cleanup?
    @State private var version: UInt64?
    @State private var stale = false
    @State private var estimatedRelease: Int?
    #if os(macOS)
    @Environment(\.locale) private var locale
    #endif

    var body: some View {
        let available = app.cleanupCandidates
        let used = app.book.encoded.count
        ChirpForm {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    let released = preview?.released ?? (stale ? nil : estimatedRelease)
                    #if os(iOS)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        metricCard(title: "已用空间", value: used.formatted(.byteCount(style: .memory)),
                                   accent: used >= TrustBook.limit ? ChirpTheme.warning.foreground : ChirpTheme.ink)
                        metricCard(title: released == nil ? "空间上限" : "预计释放",
                                   value: (released ?? TrustBook.limit).formatted(.byteCount(style: .memory)),
                                   accent: released != nil ? ChirpTheme.success.foreground : ChirpTheme.secondary)
                    }
                    #else
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        metricCard(title: "信任记录已用空间", value: used.formatted(.byteCount(style: .memory).locale(locale)),
                                   accent: used >= TrustBook.limit ? ChirpTheme.warning.foreground : ChirpTheme.ink)
                        metricCard(title: "空间上限", value: TrustBook.limit.formatted(.byteCount(style: .memory).locale(locale)),
                                   accent: ChirpTheme.secondary)
                        if let released {
                            metricCard(title: "预计释放空间", value: released.formatted(.byteCount(style: .memory).locale(locale)),
                                       accent: ChirpTheme.success.foreground)
                        }
                    }
                    #endif
                    ProgressView(value: Double(used), total: Double(TrustBook.limit))
                        .tint(used >= TrustBook.limit ? ChirpTheme.warning.foreground : ChirpTheme.accent)
                        .messageAccessibilityLabel("信任记录已用 \(used) 字节，上限 \(TrustBook.limit) 字节。")
                }
                .padding(.vertical, 4)
                if stale {
                    Label("记录已变化，请返回后重新选择。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                }
            }
            if !stale {
                if let preview { review(preview) } else { choices(available) }
            }
        }
        .onChange(of: selected) { _, ids in
            // This is an estimate only. Review and commit still revalidate every device.
            let peers = available.filter { ids.contains($0.id) }
            estimatedRelease = ids.isEmpty || ids.count != peers.count ? nil : app.previewCleanup(peers)?.released
        }
        #if os(iOS)
        .navigationTitle(preview == nil ? "管理未核验设备" : "核对所选设备")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(app.call == nil && app.roomJoin == nil ? .hidden : .automatic, for: .tabBar)
        #else
        .messageNavigationTitle(preview == nil ? "管理未核验设备" : "核对所选设备")
        #endif
        .safeAreaInset(edge: .bottom) {
            if !stale && !available.isEmpty {
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        if let preview {
                            Button("返回选择") { self.preview = nil }
                                #if os(iOS)
                                .buttonStyle(ChirpGlassCapsuleStyle())
                                #else
                                .macAction(.neutral)
                                #endif
                            #if os(macOS)
                            Button(role: .destructive) {
                                app.run {
                                    try await app.forgetSeen(preview)
                                    dismiss()
                                }
                            } label: {
                                if preview.peers.count == 1 { Text("遗忘这台设备") }
                                else { MessageText("遗忘 \(preview.peers.count) 台设备") }
                            }
                            .macAction(.danger)
                            #else
                            let title: LocalizedStringKey = "确认遗忘（\(preview.peers.count)）"
                            ChirpDestructiveButton(title) {
                                app.run {
                                    try await app.forgetSeen(preview)
                                    dismiss()
                                }
                            }
                            #endif
                        } else {
                            Button {
                                let peers = available.filter { selected.contains($0.id) }
                                guard peers.count == selected.count, version == app.book.version,
                                      let review = app.previewCleanup(peers) else { stale = true; return }
                                preview = review
                            } label: { MessageText("检查所选设备（\(selected.count)）") }
                            .chirpPrimaryAction().disabled(selected.isEmpty)
                        }
                    }
                }
                #if os(iOS)
                .phoneFooter()
                #else
                .macSheetFooter()
                #endif
            }
        }
        .onChange(of: app.book.version, initial: true) { _, current in
            if let version, version != current { stale = true }
            version = current
        }
        .onChange(of: available.map(\.id)) { _, ids in
            if !selected.isSubset(of: ids) { stale = true }
        }
        .privacySensitive()
        .disabled(app.busy)
    }

    private func metricCard(title: LocalizedStringKey, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(ChirpTheme.secondary)
            Text(verbatim: value)
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(accent)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(ChirpTheme.surfaceSubtle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private func choices(_ peers: [TrustedDevice]) -> some View {
        Section {
            if peers.isEmpty {
                Text("没有可清理的设备。空间不足时，可尝试缩短私人备注。")
            } else {
                ForEach(peers) { peer in
                    Toggle(isOn: Binding(get: { selected.contains(peer.id) }, set: { enabled in
                        if enabled { selected.insert(peer.id) } else { selected.remove(peer.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 4) {
                            if let name = app.profileName(peer.account) {
                                Text(verbatim: name).font(.headline)
                            }
                            MessageText("账号 \(String(peer.account.hexString.prefix(12)))")
                                .font(.footnote.monospaced()).foregroundStyle(ChirpTheme.secondary)
                            MessageText("设备指纹 \(String(peer.fingerprint.hexString.prefix(24)))")
                                .font(.caption.monospaced()).foregroundStyle(ChirpTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    #if os(macOS)
                    .toggleStyle(MacAcknowledgementStyle(inList: true))
                    #else
                    .toggleStyle(PhoneDeviceSelection())
                    #endif
                }
            }
        } header: {
            Text("只列出空闲、身份一致且从未核验的设备。昵称仅供参考。")
                .font(.footnote).textCase(nil).foregroundStyle(ChirpTheme.secondary)
        }
    }

    @ViewBuilder private func review(_ preview: TrustBook.Cleanup) -> some View {
        Section {
            Label("遗忘会同步到你的其他设备。下次相遇时，将重新记录该设备的身份。", systemImage: "arrow.triangle.2.circlepath")
                .font(.subheadline).lineSpacing(3)
            if !preview.lostRoots.isEmpty {
                #if os(macOS)
                let warning: LocalizedMessage = preview.lostRoots.count == 1
                    ? "将删除一个账号的最后一条记录。下次相遇时，Chirp 无法再用它检查这个账号的身份是否改变。"
                    : "将删除 \(preview.lostRoots.count) 个账号的最后一条记录。下次相遇时，Chirp 无法再用这些记录检查账号身份是否改变。"
                MessageText(warning)
                    .foregroundStyle(ChirpTheme.warning.foreground)
                    .font(.body.weight(.medium)).lineSpacing(3)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .chirpNotice(ChirpTheme.warning)
                #else
                MessageText("有 \(preview.lostRoots.count) 个账号将失去最后一条记录，之后无法据此检查账号根密钥是否变化。")
                    .foregroundStyle(ChirpTheme.warning.foreground)
                    .font(.subheadline.weight(.medium)).lineSpacing(3)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .chirpNotice(ChirpTheme.warning)
                    .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                #endif
            }
        }
        ForEach(preview.peers) { peer in
            Section {
                FriendProfileHint(app: app, account: peer.account)
                if preview.lostRoots.contains(peer.account) {
                    #if os(macOS)
                    Label("清理后，该账号将没有核对记录", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                    #else
                    Label("将删除该账号的根密钥记录", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                    #endif
                }
                #if os(macOS)
                DeviceReferences(peer: peer, layout: .friend)
                #else
                DeviceReferences(peer: peer)
                #endif
            }
        }
    }
}

extension ApplicationSession {
    func profileName(_ account: Data) -> String? {
        profiles.first(where: { $0.id == account })?.name
    }

    func verify(_ request: VerificationOptions.Request, decline: Bool = false) {
        run { try await self.verifyFriend(request, decline: decline) }
    }
}

struct FriendProfileHint: View {
    let app: ApplicationSession
    let account: Data

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let name = app.profileName(account) {
                #if os(macOS)
                MessageText("\(name) · 昵称仅供参考").lineLimit(2)
                    .help(Text(verbatim: name))
                #else
                MessageText("服务器昵称 \(name)（仅供参考）").lineLimit(2)
                #endif
            }
            MessageText("账号 \(String(account.hexString.prefix(12)))").font(.caption.monospaced())
        }
    }
}

struct FriendLabelField: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    var focusOnAppear = false
    var brief = false

    var body: some View {
        let invalid = !text.isEmpty && FriendDevice.normalizedLabel(text) == nil
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("私人备注").font(.subheadline.weight(.medium))
                if brief {
                    if invalid {
                        Text("请输入 1～80 个字符，不要换行。")
                            .font(.callout).foregroundStyle(ChirpTheme.danger.foreground)
                    } else if text.isEmpty {
                        Text("请填写备注").font(.callout).foregroundStyle(ChirpTheme.secondary)
                    } else {
                        Text("仅自己可见").font(.callout).foregroundStyle(ChirpTheme.secondary)
                    }
                }
            }
            TextField("私人备注", text: $text, prompt: Text("例如，小林").foregroundColor(ChirpTheme.muted))
                .focused($focused)
                .autocorrectionDisabled().privacySensitive()
                .submitLabel(.done)
                .accessibilityIdentifier("friend-device-label")
                .onAppear { if focusOnAppear { focused = true } }
                .chirpInput(isFocused: focused, invalid: invalid) { focused = true }
            if !brief {
                Text("该账号共用此备注，仅自己可见。请输入 1～80 个字符，不能换行。")
                    .font(.footnote).foregroundStyle(invalid ? ChirpTheme.danger.foreground : ChirpTheme.secondary)
            }
        }
    }
}
