import ChirpMLS
import LocalAuthentication
import Observation
import SwiftUI

struct OwnDevicesView: View {
    let app: ApplicationSession
    let api: APIClient, own: LocalDevice
    let pairingActive: Bool
    @State private var rows = [AdminDevice]()
    #if os(macOS)
    @State private var expandedDevices: [Data: Bool] = [:]
    #endif
    @State private var reviews = [Data]()
    @State private var failure: ClientFailure?
    @State private var target: AdminDevice?
    @State private var reminderToRemove: Data?
    @State private var refreshing = false
    @State private var localID: Data?
    @State private var revoking = false
    private func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        failure = nil
        do { reviews = try DeviceIdentityStore.issuedFingerprints(api.site, account: own.bundle.account) }
        catch { failure = .capture(error) }
        do {
            let current = try TrustedDevice(own.bundle, api.native.verify(own.bundle))
            localID = current.id
            rows = try await api.listedDevices(own: current, all: false)
        } catch {
            localID = nil
            rows = []
            failure = .capture(error)
        }
    }
    private func removeReview(_ fingerprint: Data) {
        do {
            try DeviceIdentityStore.reviewPairing(api.site, account: own.bundle.account, fingerprint: fingerprint, keep: false)
            reviews.removeAll { $0 == fingerprint }
        } catch { failure = .capture(error) }
    }

    private func dismissReview(_ fingerprint: Data) -> some View {
        #if os(macOS)
        Button("仅移除这台 Mac 上的提醒") { reminderToRemove = fingerprint }
            .macAction(.neutral, compact: true)
        #else
        Button("仅移除本机提醒") { reminderToRemove = fingerprint }
        #endif
    }

    #if os(iOS)
    private func confirmReminderRemoval(_ fingerprint: Data) -> some View {
        NavigationStack {
            ChirpForm {
                Label("请先核对新设备。移除提醒不会撤销设备的登录权限。", systemImage: "info.circle.fill")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(ChirpTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
                PhoneReferenceValue(title: "设备指纹", value: fingerprint.hexString)
            }
            .navigationTitle("移除此配对提醒？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { reminderToRemove = nil }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button("仅移除本机提醒") {
                    reminderToRemove = nil
                    removeReview(fingerprint)
                }
                .chirpPrimaryAction()
                .disabled(!reviews.contains(fingerprint))
                .phoneFooter()
            }
        }
        .presentationDetents([.height(444), .large])
        .presentationDragIndicator(.visible)
        .chirpSheet()
    }
    #endif

    var body: some View {
        NavigationLink {
            devices
        } label: {
            #if os(iOS)
            HStack(spacing: 8) {
                SettingLinkLabel(title: "个人设备", detail: "查看已授权的设备和登录权限", symbol: "laptopcomputer.and.iphone",
                                 colors: (ChirpTheme.hero, ChirpTheme.accent), artwork: .laptop)
                Spacer(minLength: 0)
                if !reviews.isEmpty {
                    MessageText("\(reviews.count) 台待核对")
                        .font(.footnote.weight(.semibold)).foregroundStyle(ChirpTheme.warning.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ChirpTheme.icon).accessibilityHidden(true)
            }
            #else
            SettingLinkLabel(title: "个人设备", detail: "核对本机和其他设备，撤销不再使用的设备", symbol: "laptopcomputer.and.iphone",
                             artwork: .laptop)
            if !reviews.isEmpty {
                Text(verbatim: reviews.count.formatted()).font(.callout.monospacedDigit().bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .chirpNotice(ChirpTheme.warning)
            }
            #endif
        }
        .chirpNavigationRow()
        #if os(iOS)
        .navigationLinkIndicatorVisibility(.hidden)
        #endif
        .accessibilityIdentifier("account-devices")
        .task(id: pairingActive) {
            guard !pairingActive else { return }
            do { reviews = try DeviceIdentityStore.issuedFingerprints(api.site, account: own.bundle.account) }
            catch { failure = .capture(error) }
        }
    }

    private var orderedDevices: [AdminDevice] {
        func priority(_ row: AdminDevice) -> Int {
            if reviews.contains(row.fingerprint) { return 0 }
            if row.id == localID { return 1 }
            return row.blocked ? 3 : 2
        }
        return rows.sorted { priority($0) < priority($1) }
    }

    private var allReviewedDevicesRevoked: Bool {
        !reviews.isEmpty && reviews.allSatisfy { fingerprint in
            rows.contains { $0.fingerprint == fingerprint && $0.revoked }
        }
    }

    #if os(iOS)
    private func phoneDeviceRow(_ row: AdminDevice, review: Bool) -> some View {
        let local = row.id == localID
        let icon = row.blocked ? "xmark.shield" : local ? "iphone" : "laptopcomputer.and.iphone"
        return HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3.weight(.medium))
                .foregroundStyle(row.blocked ? ChirpTheme.danger.foreground : ChirpTheme.accent)
                .frame(width: 42, height: 42)
                .background(row.blocked ? ChirpTheme.danger.background : ChirpTheme.accentSubtle,
                            in: .rect(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(local ? "本机" : "其他设备").font(.headline)
                        .foregroundStyle(ChirpTheme.ink)
                    Spacer(minLength: 0)
                    if row.blocked {
                        ChirpStatusPill(row.banned ? "账号已封禁" : "设备已撤销", tone: ChirpTheme.danger)
                    } else if review {
                        ChirpStatusPill("待核对", tone: ChirpTheme.warning)
                    } else if local {
                        ChirpStatusPill("当前设备", tone: ChirpTheme.success)
                    }
                }
                HStack(spacing: 6) {
                    Text("设备编号")
                    Text(verbatim: row.id.prefix(4).hexString + "…" + row.id.suffix(4).hexString)
                        .monospaced()
                }
                .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                if review && !row.blocked {
                    Text("已登记，请核对新设备是否已保存身份")
                        .font(.footnote).foregroundStyle(ChirpTheme.warning.foreground)
                }
            }
        }
        .padding(.vertical, 7)
    }
    #endif

    #if os(macOS)
    private var deviceOverview: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "laptopcomputer.and.iphone")
                    .foregroundStyle(ChirpTheme.accent)
                MessageText("\(rows.count) 台设备")
                if refreshing { ProgressView().controlSize(.small) }
            }
            .font(.system(.title2, design: .rounded, weight: .bold))
            .accessibilityAddTraits(.isHeader)
            Text("展开设备可核对编号和完整指纹。撤销其他设备后，它将无法再登录。")
                .foregroundStyle(ChirpTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerValue(\.macFormRole, .plain)
    }

    private var reviewInstructions: some View {
        let inactive = allReviewedDevicesRevoked
        let hasMatch = rows.contains { reviews.contains($0.fingerprint) }
        let tone = inactive || !hasMatch ? ChirpTheme.info : ChirpTheme.warning
        return VStack(alignment: .leading, spacing: 6) {
            if inactive {
                Label("标为「设备已撤销」的设备已失去登录权限。核对指纹后，可移除本机提醒。", systemImage: "info.circle.fill")
            } else if !hasMatch {
                Label("如果新设备已保存身份，可以先尝试登录。请勿仅因超时撤销设备。", systemImage: "info.circle.fill")
            } else {
                Label("请先在新设备上核对编号。若身份已保存，先尝试登录。", systemImage: "exclamationmark.triangle.fill")
                    .font(.body.weight(.semibold))
                Text("只有确认身份未保存且无法继续时，才需要核对完整指纹、永久撤销对应设备并重新配对。")
                Text("请勿仅因超时撤销设备。请保留一台能登录的管理设备。")
            }
        }
        .font(.callout).foregroundStyle(tone.foreground).lineSpacing(2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).chirpNotice(tone)
        .containerValue(\.macFormRole, .plain)
    }

    private func missingDevice(_ fingerprint: Data) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if failure == nil && !refreshing {
                HStack(spacing: 16) {
                    Label("未找到匹配的设备。请稍后刷新，再核对此指纹。", systemImage: "magnifyingglass")
                        .font(.body.weight(.medium))
                    Spacer()
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await refresh() } }
                        .macAction(.primary, compact: true)
                }
            } else {
                Text("登记结果待核对。请稍后刷新，查找此证书指纹。")
            }
            MacReferenceValue(title: "完整指纹", value: fingerprint.hexString, compact: true)
            dismissReview(fingerprint)
        }
        .padding(.vertical, 4)
        .privacySensitive()
    }

    private func macDevice(_ row: AdminDevice) -> some View {
        let pending = reviews.contains(row.fingerprint)
        let local = row.id == localID
        let expanded = Binding(get: { expandedDevices[row.id] ?? (pending && row.blocked) },
                               set: { expandedDevices[row.id] = $0 })
        return DisclosureGroup(isExpanded: expanded) {
            VStack(alignment: .leading, spacing: 14) {
                if !local && !row.blocked && !pending {
                    Text("请先与另一台设备核对编号。撤销前，请再核对完整指纹。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                }
                MacReferenceValue(title: "设备编号", value: row.id.hexString, compact: true)
                MacReferenceValue(title: "完整指纹", value: row.fingerprint.hexString, compact: true)
                HStack {
                    if pending { dismissReview(row.fingerprint) }
                    Spacer()
                    if !row.blocked, let localID, row.id != localID {
                        ChirpDestructiveButton("永久撤销设备") { target = row }
                    }
                }
            }
            .padding(.bottom, 4)
        } label: {
            HStack(spacing: 14) {
                let tone = row.blocked ? ChirpTheme.danger : pending ? ChirpTheme.warning : ChirpTheme.info
                Image(systemName: row.blocked ? "xmark.shield" : local ? "laptopcomputer" : "display")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(tone.foreground)
                    .frame(width: 42, height: 42)
                    .background(tone.background, in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(local ? "这台 Mac" : "其他设备").font(.headline)
                    let shortID = row.id.prefix(4).hexString + "…" + row.id.suffix(4).hexString
                    MessageText("设备编号 \(shortID)")
                        .font(.callout.monospaced()).foregroundStyle(ChirpTheme.secondary)
                    if pending && !row.blocked {
                        Text("已登记，请核对新设备是否已保存身份")
                            .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
                    }
                }
                Spacer(minLength: 4)
                if row.blocked {
                    ChirpStatusPill(row.banned ? "账号已封禁" : "设备已撤销", tone: ChirpTheme.danger)
                } else if local {
                    ChirpStatusPill("当前设备", tone: ChirpTheme.success)
                } else if pending {
                    ChirpStatusPill("待核对", tone: ChirpTheme.warning)
                }
            }
            .padding(.vertical, 4)
        }
        .privacySensitive()
    }

    private func reminderSheet(_ fingerprint: Data) -> some View {
        MacDecisionSheet(title: "移除此配对提醒？", symbol: "bell.badge", tone: ChirpTheme.info) {
            Text("请先核对新设备。移除提醒不会撤销设备的登录权限。").lineSpacing(3)
            if let device = rows.first(where: { $0.fingerprint == fingerprint }) {
                MacReferenceValue(title: "设备编号", value: device.id.hexString, compact: true)
            }
            MacReferenceValue(title: "完整指纹", value: fingerprint.hexString, compact: true)
        } action: {
            Button("仅移除这台 Mac 上的提醒") {
                reminderToRemove = nil
                removeReview(fingerprint)
            }
            .macAction(.primary)
            .disabled(!reviews.contains(fingerprint) || refreshing || revoking)
        }
        .privacySensitive()
    }

    private func revokeSheet(_ row: AdminDevice) -> some View {
        MacDecisionSheet(title: "永久撤销设备", symbol: "xmark.shield", tone: ChirpTheme.warning) {
            Label { Text(verbatim: api.site.authority).textSelection(.enabled) } icon: { Image(systemName: "server.rack") }
                .foregroundStyle(ChirpTheme.secondary)
            Label("下方设备将永久失去登录权限，请核对设备编号和完整指纹。", systemImage: "exclamationmark.triangle.fill")
                .font(.body.weight(.medium))
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .chirpNotice(ChirpTheme.warning)
            MacReferenceValue(title: "设备编号", value: row.id.hexString, compact: true)
            MacReferenceValue(title: "完整指纹", value: row.fingerprint.hexString, compact: true)
        } action: {
            revokeButton(row)
        }
        .privacySensitive()
    }
    #endif

    private var devices: some View {
        ChirpForm {
            #if os(macOS)
            if !rows.isEmpty || refreshing { Section { deviceOverview } }
            if let failure { ChirpFailureNotice(failure) }
            if rows.isEmpty && !refreshing && failure == nil && reviews.isEmpty {
                Label("暂无设备", systemImage: "laptopcomputer.and.iphone")
                    .foregroundStyle(ChirpTheme.secondary).frame(maxWidth: .infinity, minHeight: 64)
            }
            if !reviews.isEmpty {
                ForEach(reviews.filter { fp in !rows.contains { $0.fingerprint == fp } }, id: \.self) { fp in
                    Section { missingDevice(fp) }
                }
                Section { reviewInstructions }
            }
            Section {
                ForEach(orderedDevices) { row in macDevice(row) }
            }
            #else
            if !rows.isEmpty {
                Section {
                    PhonePageSummary(title: "\(rows.count) 台设备",
                                     detail: "展开设备可核对编号和完整指纹。撤销其他设备后，它将无法再登录。",
                                     pose: .laptop)
                        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                        .listRowBackground(Color.clear)
                }
            }
            if let failure { ChirpFailureNotice(failure) }
            if rows.isEmpty && !refreshing && failure == nil {
                Label("暂无设备", systemImage: "laptopcomputer.and.iphone")
                    .foregroundStyle(ChirpTheme.secondary).frame(maxWidth: .infinity, minHeight: 64)
            }
            if !reviews.isEmpty {
                Section {
                    Group {
                        if allReviewedDevicesRevoked {
                            Label("已撤销这些设备的登录权限。核对下方的指纹后，可以移除本机提醒。",
                                  systemImage: "info.circle.fill")
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("请先在新设备上核对编号。若身份已保存，先尝试登录。", systemImage: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                Text("只有确认身份未保存且无法继续时，才需要核对完整指纹、永久撤销对应设备并重新配对。")
                                Text("请勿仅因超时撤销设备。请保留一台能登录的管理设备。")
                            }
                        }
                    }
                    .font(.subheadline).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
                    .foregroundStyle(allReviewedDevicesRevoked ? ChirpTheme.info.foreground : ChirpTheme.warning.foreground)
                    .listRowBackground(allReviewedDevicesRevoked ? ChirpTheme.info.background : ChirpTheme.warning.background)
                }
                ForEach(reviews.filter { fp in !rows.contains { $0.fingerprint == fp } }, id: \.self) { fp in
                    VStack(alignment: .leading) {
                        if failure == nil && !refreshing {
                            Label("未找到匹配的设备。请稍后刷新，再核对此指纹。", systemImage: "magnifyingglass")
                                .font(.subheadline.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 4)
                        } else {
                            Text("登记结果待核对。请稍后刷新，查找此证书指纹。")
                        }
                        AdminField("完整指纹", fp.hexString, identifier: true)
                        dismissReview(fp)
                    }
                }
            }
            ForEach(orderedDevices) { row in
                let review = reviews.contains(row.fingerprint)
                DisclosureGroup {
                    AdminField("设备编号", row.id.hexString, identifier: true)
                    AdminField("完整指纹", row.fingerprint.hexString, identifier: true)
                    if !row.blocked, let localID, row.id != localID {
                        ChirpDestructiveButton("永久撤销设备") { target = row }
                    }
                    if review { dismissReview(row.fingerprint) }
                } label: {
                    phoneDeviceRow(row, review: review)
                }.privacySensitive()
            }
            #endif
        }
        #if os(macOS)
        .messageNavigationTitle("个人设备")
        .sheet(isPresented: Binding(
            get: { reminderToRemove != nil },
            set: { if !$0 { reminderToRemove = nil } }
        )) {
            if let fingerprint = reminderToRemove { reminderSheet(fingerprint) }
        }
        #else
        .navigationTitle("个人设备")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(app.call == nil && app.pairing == nil ? .hidden : .automatic, for: .tabBar)
        .sheet(isPresented: Binding(
            get: { reminderToRemove != nil },
            set: { if !$0 { reminderToRemove = nil } }
        )) {
            if let fingerprint = reminderToRemove { confirmReminderRemoval(fingerprint) }
        }
        #endif
        .refreshable { if !revoking { await refresh() } }
        .toolbar {
            #if os(macOS)
            MacRefreshItem(busy: refreshing || revoking) { Task { await refresh() } }
            #else
            if refreshing || revoking { ProgressView().controlSize(.small) }
            Button { Task { await refresh() } } label: { Label("刷新", systemImage: "arrow.clockwise") }
                .help("刷新").disabled(refreshing || revoking)
            #endif
        }
        .task { await refresh() }
        .disabled(revoking || refreshing)
        .sheet(item: $target) { row in
            #if os(macOS)
            revokeSheet(row)
            #else
            NavigationStack {
                ChirpForm {
                    Label { Text(verbatim: api.site.authority).textSelection(.enabled) } icon: { Image(systemName: "server.rack") }
                    Label("下方设备将永久失去登录权限，请核对设备编号和完整指纹。", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                        .font(.callout.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                    AdminField("设备编号", row.id.hexString, identifier: true)
                    AdminField("完整指纹", row.fingerprint.hexString, identifier: true)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { revokeButton(row).phoneFooter() }
                .navigationTitle("永久撤销设备")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", role: .cancel) { target = nil }
                    }
                }
            }
            .presentationDetents([.height(652), .large])
            .presentationDragIndicator(.visible)
            .chirpSheet()
            #endif
        }
    }

    private func revokeButton(_ row: AdminDevice) -> some View {
        Button("确认撤销", role: .destructive) { revoke(row) }
            .chirpPrimaryAction(destructive: true).controlSize(.large)
    }

    private func revoke(_ row: AdminDevice) {
        guard !revoking, let localID, row.id != localID, target == row, rows.contains(row) else { return }
        target = nil
        revoking = true
        Task {
            defer { revoking = false }
            do {
                try await app.revokeDevice(row, from: own.bundle, on: api)
                await refresh()
            } catch { failure = .capture(error) }
        }
    }
}

enum AdminTab: Hashable {
    case requests, rooms, members, maintenance
}

struct AdminCategories: View {
    @Binding var tab: AdminTab
    let pendingCount: Int

    var body: some View {
        ChirpCategoryPicker(selection: $tab, options: [
            .init(id: .requests, title: "审批", icon: "tray", identifier: "admin-requests", count: pendingCount),
            .init(id: .rooms, title: "房间", icon: "waveform", identifier: "admin-rooms"),
            .init(id: .members, title: "成员", icon: "person.2", identifier: "admin-members"),
            .init(id: .maintenance, title: "维护", icon: "wrench.and.screwdriver", identifier: "admin-maintenance")
        ])
        .accessibilityLabel("空间管理分区")
    }
}

struct AdminHeader: View {
    let server: String
    #if os(iOS)
    let summary: LocalizedMessage?
    #endif

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 6) {
            Text("空间管理")
                .font(.system(.title, design: .rounded, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Label { Text(verbatim: server).textSelection(.enabled) } icon: {
                Image(systemName: "server.rack")
            }
            .labelStyle(.titleAndIcon)
            .foregroundStyle(ChirpTheme.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 270, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(22)
        .background { CoastalCover(daylight: .beacon, textWidth: 292) }
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .privacySensitive()
        #else
        VStack(alignment: .leading, spacing: 6) {
            PhoneTabHeading("空间管理")
                .padding(.trailing, 104)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    serverName.fixedSize()
                    Spacer(minLength: 0)
                    statistics.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    serverName
                    statistics
                }
            }
            .font(.subheadline)
            .foregroundStyle(ChirpTheme.secondary)
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        .privacySensitive()
        #endif
    }

    #if os(iOS)
    private var serverName: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").imageScale(.small).accessibilityHidden(true)
            Text(verbatim: server).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var statistics: some View {
        if let summary {
            MessageText(summary).monospacedDigit()
                .accessibilityIdentifier("admin-summary")
        }
    }
    #endif
}

private struct AdminEmptyState: View {
    let title: LocalizedStringKey
    let pose: GullArtwork.Pose

    var body: some View {
        VStack(spacing: 10) {
            GullArtwork(pose: pose, size: 108)
            Text(title).font(.title3.weight(.semibold))
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        #if os(macOS)
        .containerValue(\.macFormRole, .plain)
        #else
        .foregroundStyle(ChirpTheme.ink)
        .listRowBackground(Color.clear)
        #endif
    }
}

struct NativeAdminView: View {
    let api: APIClient
    let app: ApplicationSession
    #if os(iOS)
    let showsNotices: Bool
    #else
    @FocusState private var creating: Bool
    @State private var focusOnCreation = false
    #endif
    @Binding var openRoomCreation: Bool
    private var lobby: [LobbyRoom] { app.rooms }
    private var certificateReminder: OnlineCertificateReminder? { app.certificateReminder }
    private var own: LocalDevice? { app.device }
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @State private var tab = AdminTab.requests
    @State private var path = [Page]()
    @State private var loaded = false
    @State private var busy = false
    @State private var completed = false
    #if os(macOS)
    @State private var completedTitle: LocalizedStringKey?
    #endif
    @State private var failure: ClientFailure?
    @State private var review: AdminReview?
    @State private var open = false
    @State private var reviewedWindow: LobbyMaintenance?
    @State private var duration = "30"
    @State private var pending = [RequestRow]()
    @State private var members = [AdminDevice]()
    @State private var rooms = [RoomRow]()
    @State private var newRoom = ""
    @State private var search = ""
    #if os(iOS)
    @State private var searching = false
    #else
    @FocusState private var searchFocused: Bool
    private var searching: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    #endif
    @State private var localID: Data?
    @State private var descriptionSave: UUID?

    private enum Page: Hashable {
        case room(String)
    }

    typealias RequestRow = AdminApplication
    typealias RoomRow = RoomConfiguration

    var body: some View {
        NavigationStack(path: $path) {
            page("管理", root: true) {
                #if os(macOS)
                Section {
                    AdminHeader(server: api.site.authority)
                        .containerValue(\.macFormRole, .heading)
                    AdminCategories(tab: $tab, pendingCount: pending.count)
                        .padding(.top, 7)
                        .containerValue(\.macFormRole, .plain)
                }
                #endif
                if let certificateReminder {
                    Section {
                        MessageLabel(certificateReminder.message(locale: locale, timeZone: timeZone), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(ChirpTheme.warning.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                            #if os(iOS)
                            .font(.subheadline.weight(.medium))
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .chirpNotice(ChirpTheme.warning, radius: 18)
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                            #endif
                    }
                }
                if !loaded, let failure {
                    // Keep the first failure and its retry action in the scrollable form.
                    Section {
                        #if os(macOS)
                        adminFailure(failure)
                            .containerValue(\.macFormRole, .plain)
                        #else
                        ChirpFailureNotice(failure)
                        Button { Task { await reload() } } label: {
                            Label("刷新", systemImage: "arrow.clockwise")
                        }
                        .chirpPrimaryAction().controlSize(.large)
                        .accessibilityIdentifier("retry-admin-load")
                        #endif
                    }
                } else if loaded {
                    switch tab {
                    case .requests: approvals
                    case .rooms: roomList
                    case .members: memberList
                    case .maintenance: maintenanceControls
                    }
                }
            }
            .navigationDestination(for: Page.self) { destination in
                switch destination {
                case .room(let id):
                    #if os(macOS)
                    let selected = rooms.first { $0.id == id }
                    let title: LocalizedMessage = selected.map { "编辑房间 · \($0.name)" } ?? "编辑房间"
                    page(title) {
                        if let selected {
                            AdminRoomEditor(room: selected, members: lobby.first { $0.id == id }?.members ?? [],
                                            descriptionSave: descriptionSave, change: change)
                                .id(id)
                        }
                    }
                    #else
                    page("编辑房间") {
                        if let room = rooms.first(where: { $0.id == id }) {
                            AdminRoomEditor(room: room, members: lobby.first { $0.id == id }?.members ?? [],
                                            descriptionSave: descriptionSave, change: change)
                                .id(id)
                        }
                    }
                    .toolbar(app.call == nil && app.pairing == nil ? .hidden : .automatic, for: .tabBar)
                    #endif
                }
            }
            .onChange(of: tab) { endSearch() }
        }
        .onChange(of: openRoomCreation, initial: true) { _, requested in
            guard requested else { return }
            path = []
            endSearch()
            #if os(macOS)
            focusOnCreation = true
            #endif
            tab = .rooms
            openRoomCreation = false
        }
        .task { await reload() }
        .sheet(item: $review) { item in
            AdminReviewView(item: item, server: api.site.authority, cancel: {
                api.dismissAdmin(item.intent)
                review = nil
            }, confirm: { confirm(item) }).chirpSheet()
        }
    }

    #if os(iOS)
    private var directoryHeader: some View {
        VStack(spacing: 14) {
            if searching {
                searchField
            } else {
                AdminHeader(server: api.site.authority,
                            summary: loaded ? "\(rooms.count) 个房间 · \(members.count) 台设备" : nil)
                    .overlay(alignment: .topTrailing) {
                        HStack(spacing: 8) {
                            if hasSearchItems, let searchPrompt {
                                Button(searchPrompt, systemImage: "magnifyingglass") { searching = true }
                                    .keyboardShortcut("f", modifiers: .command)
                                    .accessibilityIdentifier("admin-search")
                            }
                            refreshButton
                        }
                        .buttonStyle(ChirpGlassCircleStyle(side: 44))
                        .padding(.top, 10)
                    }
            }
            AdminCategories(tab: $tab, pendingCount: pending.count)
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .background(ChirpTheme.canvas)
    }

    private var refreshButton: some View {
        Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
            .help("刷新").disabled(busy)
            .accessibilityIdentifier("admin-refresh")
            .keyboardShortcut("r", modifiers: .command)
    }
    #endif

    private var hasSearchItems: Bool {
        guard loaded else { return false }
        switch tab {
        case .requests: return !pending.isEmpty
        case .rooms: return !rooms.isEmpty
        case .members: return !members.isEmpty
        case .maintenance: return false
        }
    }

    private var searchPrompt: LocalizedStringKey? {
        switch tab {
        case .requests: "搜索昵称、申请编号或指纹"
        case .rooms: "搜索房间名称、编号或说明"
        case .members: "搜索昵称、设备编号或指纹"
        case .maintenance: nil
        }
    }

    private func endSearch() {
        search = ""
        #if os(iOS)
        searching = false
        #else
        searchFocused = false
        #endif
    }

    #if os(macOS)
    @ViewBuilder private func directoryHeading(_ title: LocalizedMessage) -> some View {
        if let searchPrompt, hasSearchItems || !search.isEmpty {
            HStack(spacing: 14) {
                adminHeading(title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                MacSearchField(prompt: searchPrompt, text: $search, focused: $searchFocused, identifier: "admin-search")
                    .frame(width: 308)
            }
        }
    }

    private func noMatches(_ title: LocalizedStringKey) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 26)).foregroundStyle(ChirpTheme.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Button("清除搜索") {
                search = ""
                searchFocused = true
            }
            .macAction(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 24)
    }
    #else
    @ViewBuilder private var searchField: some View {
        if let searchPrompt {
            PhoneDirectorySearch(prompt: searchPrompt, text: $search, identifier: "admin", cancel: endSearch)
                .padding(.horizontal, 4).padding(.top, 6)
        }
    }
    #endif

    private func page<Content: View>(_ title: LocalizedMessage, root: Bool = false,
                                     @ViewBuilder content: () -> Content) -> some View {
        ChirpForm(content: content)
            #if os(iOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                if root { directoryHeader }
            }
            .contentMargins(.bottom, 24, for: .scrollContent)
            // Inset the notice inside the stack so the toolbar and Back stay reachable during maintenance.
            .sessionNotice(app, visible: showsNotices)
            .messageNavigationTitle(root ? "空间管理" : title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(root ? .hidden : .automatic, for: .navigationBar)
            #else
            .messageNavigationTitle(title)
            #endif
            .scrollDismissesKeyboard(.interactively)
            .disabled(busy)
            .refreshable { await reload() }
            .toolbar {
                #if os(macOS)
                MacRefreshItem(busy: busy) { Task { await reload() } }
                #else
                if !root { refreshButton }
                #endif
            }
            #if os(macOS)
            .safeAreaInset(edge: .top, spacing: 0) {
                if busy {
                    ProgressView().progressViewStyle(.linear).accessibilityLabel("正在处理，请稍候…")
                } else if loaded, let failure {
                    MacInlineNotice { adminFailure(failure) }
                } else if completed {
                    MacInlineNotice { completionNotice }
                }
            }
            #else
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if busy {
                    ChirpProgressNotice()
                } else if loaded, let failure {
                    PhoneNoticeTray { retryNotice(failure).padding(12) }
                } else if completed {
                    completionNotice
                }
            }
            #endif
            .task(id: completed && failure == nil && !busy) {
                guard completed, failure == nil, !busy else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                completed = false
            }
    }

    #if os(macOS)
    private var completionNotice: some View {
        HStack(spacing: 10) {
            Label(completedTitle ?? "管理操作已完成", systemImage: "checkmark.circle.fill")
                .font(.headline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { completed = false } label: {
                Label("关闭", systemImage: "xmark")
                    .labelStyle(.iconOnly).foregroundStyle(ChirpTheme.secondary)
                    .frame(width: 30, height: 30).contentShape(.rect)
            }
            .buttonStyle(.plain).chirpPlainHover().help("关闭")
        }
        .padding(.vertical, 8).padding(.leading, 16).padding(.trailing, 8)
        .chirpNotice(ChirpTheme.success)
        .onAppear { AccessibilityNotification.Announcement(LocalizedMessage("管理操作已完成").localized(in: locale)).post() }
    }

    private func adminFailure(_ failure: ClientFailure) -> some View {
        ChirpFailureNotice(failure,
                           headline: completed ? completedTitle : nil,
                           detail: completed ? "列表刷新失败，其他信息可能不是最新的。" : nil,
                           refresh: { Task { await reload() } },
                           dismiss: loaded ? { completed = false; self.failure = nil } : nil)
    }
    #else
    private var completionNotice: some View {
        HStack(spacing: 12) {
            Label("管理操作已完成", systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .font(.callout.weight(.semibold))
                .foregroundStyle(ChirpTheme.success.foreground)
            Button { completed = false } label: {
                Label("关闭", systemImage: "xmark").labelStyle(.iconOnly)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ChirpTheme.success.foreground)
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 18).padding(.trailing, 3).padding(.vertical, 3)
        .glassEffect(.regular.tint(ChirpTheme.success.background.opacity(0.92)), in: .capsule)
        .padding(12)
        .onAppear { AccessibilityNotification.Announcement(LocalizedMessage("管理操作已完成").localized(in: locale)).post() }
    }

    private func retryNotice(_ failure: ClientFailure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if completed { Text("操作已生效，但列表未更新。请刷新查看。").font(.headline) }
            ChirpFailureNotice(failure)
            PhoneGridLayout {
                Button("关闭") { completed = false; self.failure = nil }
                    .phoneAction(.neutral, expand: true)
                Button("刷新", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .phoneAction(.primary, expand: true)
            }
        }
    }
    #endif

    private var registrationSettings: some View {
        Section {
            let status: LocalizedStringKey = open ? "已开放注册" : "已关闭注册"
            let detail: LocalizedStringKey = open ? "新用户提交注册申请后，需管理员批准。" : "已提交的申请仍可审批，恢复和设备配对不受影响。"
            let title: LocalizedStringKey = open ? "关闭新注册" : "开放新注册"
            let registration = Button(title) {
                change(AdminAction("registration", ["open": .bool(!open)], title, target: .registration(open: open), destructive: open,
                                   consequence: open ? "关闭后暂停接收新注册。已提交的申请仍可审批，恢复和设备配对不受影响。" : "允许新用户申请注册，仍需管理员批准。"))
            }
            .accessibilityIdentifier("admin-registration")
            #if os(macOS)
            HStack(spacing: 14) {
                SettingLinkLabel(title: status, detail: detail,
                                 symbol: "person.badge.plus", colors: open ? ChirpTheme.teal : (ChirpTheme.hero, ChirpTheme.accent),
                                 artwork: .identity)
                Spacer(minLength: 0)
                registration.macAction(open ? .neutral : .secondary).fixedSize()
            }
            .padding(.vertical, 5)
            #else
            VStack(alignment: .leading, spacing: 8) {
                registration.phoneAction(open ? .neutral : .secondary).adaptiveActionRow {
                    Label(status, systemImage: "person.badge.plus")
                        .labelStyle(SettingsLabel(pose: .identity, tint: open ? ChirpTheme.teal.fill : ChirpTheme.hero))
                }
                Text(detail).font(.footnote).lineSpacing(2)
                    .foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            #endif
        }
    }

    private var approvals: some View {
        Group {
            #if os(iOS)
            if !searching { registrationSettings }
            #else
            registrationSettings
            #endif
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = pending.filter {
                query.isEmpty || $0.name.localizedStandardContains(query) || $0.id.localizedStandardContains(query)
                || $0.account.hexString.localizedStandardContains(query) || $0.fingerprint.localizedStandardContains(query)
            }
            Section {
                if matches.isEmpty {
                    #if os(iOS)
                    if !query.isEmpty { ContentUnavailableView.search(text: query) }
                    else { AdminEmptyState(title: "暂无待审批申请", pose: .mail) }
                    #else
                    if !query.isEmpty { noMatches("未找到申请") }
                    else { AdminEmptyState(title: "暂无待审批申请", pose: .mail) }
                    #endif
                } else {
                    Label("批准前，请通过可信渠道与申请人核对申请编号和完整指纹。", systemImage: "exclamationmark.shield")
                        .labelStyle(.titleAndIcon)
                        #if os(iOS)
                        .font(.footnote.weight(.medium))
                        .listRowSeparator(.hidden)
                        #else
                        .font(.callout.weight(.medium))
                        #endif
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).chirpNotice(ChirpTheme.warning)
                }
                ForEach(matches) { request in
                    requestRow(request)
                }
            } header: {
                #if os(iOS)
                if searching { adminHeading("匹配 \(matches.count) 条申请") }
                else if !pending.isEmpty { adminHeading("待审批申请") }
                #else
                directoryHeading(searching ? "匹配 \(matches.count) 条申请" : "待审批申请")
                #endif
            }
        }
    }

    private func adminHeading(_ title: LocalizedMessage) -> some View {
        MessageText(title)
            #if os(iOS)
            .font(.subheadline.weight(.semibold)).foregroundStyle(ChirpTheme.accent).textCase(nil)
            #endif
    }

    private var approvalLayout: AnyLayout {
        #if os(iOS)
        AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
        #else
        AnyLayout(HStackLayout(spacing: 12))
        #endif
    }

    private var avatarSize: CGFloat {
        #if os(iOS)
        44
        #else
        36
        #endif
    }

    private func requestRow(_ request: RequestRow) -> some View {
        let kind: LocalizedStringKey = request.kind == "register" ? "注册账号" : "恢复账号"
        #if os(macOS)
        let fields = [
            AdminField(kind, request.name),
            AdminField("申请编号", request.id, identifier: true),
            AdminField("完整指纹", request.fingerprint, identifier: true),
            AdminField("账号编号", request.account.hexString, identifier: true)
        ]
        #else
        let fields = [
            AdminField(kind, request.name),
            AdminField("账号编号", request.account.hexString, identifier: true),
            AdminField("申请编号", request.id, identifier: true),
            AdminField("完整指纹", request.fingerprint, identifier: true)
        ]
        #endif
        let body: [String: CBOR] = ["request": .text(request.id), "fingerprint": .text(request.fingerprint)]
        return DisclosureGroup {
            #if os(macOS)
            fields[1]
            fields[2]
            DisclosureGroup("账号编号") {
                MacReferenceValue(title: "账号编号", value: request.account.hexString, showsHeading: false, compact: true)
            }
            .disclosureGroupStyle(MacInnerDisclosureStyle())
            #else
            ForEach(fields.indices.dropFirst(), id: \.self) { fields[$0] }
            #endif
            approvalLayout {
                // Keep the name in view even when the expanded row scrolls.
                actionSubject(request.name, role: kind)
                Button("批准申请") {
                    change(AdminAction("approve", body, "批准申请", target: .application(request), fields: fields,
                                       consequence: request.kind == "recover"
                                           ? "批准恢复会新增一台设备，原设备仍可登录。请先核对申请编号和完整指纹。"
                                           : "批准前，请通过可信渠道与申请人核对申请编号和完整指纹。"))
                }
                .chirpPrimaryAction()
                #if os(macOS)
                .fixedSize()
                #endif
                .accessibilityIdentifier("admin-approve-request")
                ChirpDestructiveButton("拒绝申请") {
                    change(AdminAction("reject", body, "拒绝申请", target: .application(request), fields: fields, destructive: true,
                                       consequence: "拒绝后，申请人需要重新提交申请。"))
                }
            }
        } label: {
            HStack(spacing: 12) {
                ChirpInitial(name: request.name, key: request.id, size: avatarSize)
                ChirpStatusPill(kind, tone: request.kind == "recover" ? ChirpTheme.warning : ChirpTheme.info)
                    .adaptiveActionRow {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: request.name).font(.headline)
                            #if os(iOS)
                            MessageText("申请号 \(String(request.id.prefix(12)))…")
                                .font(.footnote.monospacedDigit()).foregroundStyle(ChirpTheme.secondary)
                            #else
                            MessageText("申请号 \(String(request.id.prefix(12)))…")
                                .font(.callout.monospacedDigit()).foregroundStyle(ChirpTheme.secondary)
                            #endif
                        }
                    }
            }.padding(.vertical, 4)
        }
        #if os(iOS)
        .chirpBorderedButtons()
        .controlSize(.large)
        #endif
    }

    private var creationForm: some View {
        Section {
            let name = AdminRoomInput.name(newRoom)
            AdminEditLine {
                ChirpFormField(label: "新房间名称", invalid: !newRoom.isEmpty && name == nil) {
                    #if os(iOS)
                    TextField("新房间名称", text: $newRoom, prompt: Text("例如，周末读书会").foregroundColor(ChirpTheme.muted))
                        .accessibilityIdentifier("admin-new-room-name")
                    #else
                    TextField("新房间名称", text: $newRoom, prompt: Text("例如，周五音乐会").foregroundColor(ChirpTheme.muted))
                        .accessibilityIdentifier("admin-new-room-name")
                        .focused($creating)
                        .onAppear {
                            if focusOnCreation { creating = true; focusOnCreation = false }
                        }
                        #endif
                }
            } hint: {
                if !newRoom.isEmpty && name == nil { RoomNameHint() }
            } action: {
                Button {
                    guard let name else { return }
                    change(AdminAction("room/create", ["name": .text(name)], "创建房间", target: .createRoom,
                                       fields: [AdminField("房间名称", name)],
                                       consequence: "新房间创建后立即可见，初始没有密码。可在房间管理中设置。"))
                } label: {
                    #if os(iOS)
                    HStack(spacing: 6) {
                        Image(systemName: "plus").accessibilityHidden(true)
                        Text("创建房间")
                    }
                    #else
                    Label("创建房间", systemImage: "plus")
                    #endif
                }
                .chirpPrimaryAction()
                .disabled(name == nil)
                .accessibilityIdentifier("admin-create-room")
            }
        } footer: {
            Text("新房间创建后立即可见，初始没有密码。可在房间管理中设置。")
                .foregroundStyle(ChirpTheme.secondary)
        }
    }

    private var roomList: some View {
        Group {
            #if os(iOS)
            if !searching { creationForm }
            #else
            creationForm
            #endif
            let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = rooms.filter {
                query.isEmpty || $0.name.localizedStandardContains(query) || $0.id.localizedStandardContains(query)
                || $0.description.localizedStandardContains(query)
            }
            #if os(macOS)
            let duplicates = MacRoomDirectory.duplicateNames(in: rooms)
            #endif
            Section {
                #if os(iOS)
                if matches.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
                else if matches.isEmpty { AdminEmptyState(title: "暂无房间", pose: .music) }
                #else
                if matches.isEmpty && !query.isEmpty { noMatches("未找到房间") }
                else if matches.isEmpty { AdminEmptyState(title: "暂无房间", pose: .music) }
                #endif
                ForEach(matches) { room in
                    NavigationLink(value: Page.room(room.id)) {
                        HStack(spacing: 12) {
                            #if os(iOS)
                            RoomThumbnail(room: room, active: false, size: 46)
                                .accessibilityHidden(true)
                            #else
                            RoomThumbnail(room: room, active: false, size: 38)
                            #endif
                            let description = VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: room.name).font(.headline).foregroundStyle(ChirpTheme.ink)
                                #if os(iOS)
                                Text(verbatim: room.id)
                                    .lineLimit(1).truncationMode(.middle)
                                    .font(.subheadline.monospaced()).foregroundStyle(ChirpTheme.secondary)
                                    .accessibilityHint(room.hasPassword ? "已设置密码" : "未设置密码")
                                #else
                                HStack(spacing: 10) {
                                    if duplicates.contains(room.name) {
                                        Text(verbatim: room.id).monospaced().lineLimit(1).truncationMode(.middle)
                                            .help(Text(verbatim: room.id))
                                    }
                                    Text(room.hasPassword ? "已设置密码" : "未设置密码").fixedSize()
                                }
                                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                                #endif
                            }
                            if room.isDefault {
                                ChirpStatusPill("默认房间", tone: ChirpTheme.info)
                                    .adaptiveActionRow { description }
                            } else {
                                description
                                Spacer(minLength: 0)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .chirpNavigationRow()
                    .accessibilityIdentifier("admin-room-\(room.id)")
                }
            } header: {
                #if os(iOS)
                if searching { adminHeading("匹配 \(matches.count) 个房间") }
                else if !rooms.isEmpty { adminHeading("房间") }
                #else
                directoryHeading(searching ? "匹配 \(matches.count) 个房间" : "房间 · \(rooms.count)")
                #endif
            }
        }
    }

    @ViewBuilder private var memberList: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = members.filter {
            query.isEmpty || $0.name.localizedStandardContains(query) || $0.account.hexString.localizedStandardContains(query)
                || $0.id.hexString.localizedStandardContains(query) || $0.fingerprint.hexString.localizedStandardContains(query)
        }
        Section {
            if filtered.isEmpty {
                #if os(iOS)
                if !query.isEmpty { ContentUnavailableView.search(text: query) }
                else { AdminEmptyState(title: "暂无设备", pose: .laptop) }
                #else
                if !query.isEmpty { noMatches("未找到成员设备") }
                else { AdminEmptyState(title: "暂无成员设备", pose: .laptop) }
                #endif
            }
            memberRows(filtered)
        } header: {
            #if os(iOS)
            if searching { adminHeading("匹配 \(filtered.count) 台设备") }
            else if !filtered.isEmpty { adminHeading("成员设备") }
            #else
            directoryHeading(searching ? "匹配 \(filtered.count) 台设备" : "\(members.count) 台设备")
            #endif
        }
    }

    private func memberRows(_ filtered: [AdminDevice]) -> some View {
        ForEach(filtered) { member in
            let ownAccount = member.account == own?.bundle.account
            let thisDevice = ownAccount && member.id == localID
            let account = [AdminField("昵称", member.name), AdminField("账号编号", member.account.hexString, identifier: true)]
            #if os(macOS)
            let device = [
                account[0],
                AdminField("完整指纹", member.fingerprint.hexString, identifier: true),
                AdminField("设备编号", member.id.hexString, identifier: true),
                account[1]
            ]
            #else
            let device = account + [AdminField("设备编号", member.id.hexString, identifier: true),
                                    AdminField("完整指纹", member.fingerprint.hexString, identifier: true)]
            #endif
            DisclosureGroup {
                #if os(macOS)
                DisclosureGroup("核对设备与账号编号") {
                    ForEach(device.indices.dropFirst(), id: \.self) { device[$0] }
                }
                .disclosureGroupStyle(MacInnerDisclosureStyle())
                #else
                ForEach(device.indices.dropFirst(), id: \.self) { device[$0] }
                #endif
                #if os(macOS)
                actionSubject(member.name, role: thisDevice ? "本机" : ownAccount ? "我的账号" : "成员账号")
                #else
                actionSubject(member.name, role: member.blocked
                              ? (member.banned ? "账号已封禁" : "设备已撤销")
                              : (thisDevice ? "本机" : ownAccount ? "我的账号" : "成员"))
                #endif
                #if os(macOS)
                if !member.blocked || member.canBanAccount {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: "info.circle").accessibilityHidden(true)
                        Text(member.blocked ? "封禁账号后，该成员的所有设备都将失去登录权限。" : "封禁设备只停用这一台。封禁账号会停用该成员的所有设备。")
                    }
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                #endif
                adminActions {
                    Button("重置昵称") {
                        change(AdminAction("reset-name", ["account": .bytes(member.account)], "重置昵称", target: .member(member),
                                           fields: account, destructive: false,
                                           consequence: "服务器会为这个账号随机生成由字母和数字组成的 8 位昵称。成员之后可以自行修改。"))
                    }
                    #if os(macOS)
                    .macSecondaryAction()
                    #else
                    .phoneAction(.neutral, expand: true)
                    #endif
                    .accessibilityIdentifier("admin-reset-name")
                    if !member.blocked {
                        ChirpDestructiveButton("封禁设备") {
                            change(AdminAction("ban-device", ["account": .bytes(member.account), "device": .bytes(member.id)],
                                               "封禁设备", target: .member(member), fields: device, destructive: true,
                                               consequence: thisDevice ? "这是本机。封禁会让你退出登录，并永久停用本机的此设备身份。服务器需保留至少一台可用的管理员设备。"
                                                   : "这台设备将永久失去登录权限，其他可用设备仍可登录。请核对完整指纹。"))
                        }
                        .accessibilityIdentifier("admin-ban-device")
                    }
                    if member.canBanAccount {
                        ChirpDestructiveButton("封禁账号") {
                            change(AdminAction("ban-account", ["account": .bytes(member.account)], "封禁账号", target: .member(member),
                                               fields: account, destructive: true,
                                               consequence: ownAccount ? "这是你的账号。封禁后你将退出登录，所有设备都将永久失去访问权限，账号无法恢复。服务器需保留至少一台可用的管理员设备。"
                                                   : "封禁后，所有设备都将永久失去访问权限，且无法恢复账号。请核对账号编号。"))
                        }
                        .accessibilityIdentifier("admin-ban-account")
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    ProfileAvatar(name: member.name, account: member.account, size: avatarSize)
                    memberSummary(member, thisDevice: thisDevice, ownAccount: ownAccount)
                }
                .padding(.vertical, 5).privacySensitive()
            }
            #if os(iOS)
            .chirpBorderedButtons()
            .controlSize(.large)
            #endif
        }
    }

    private func actionSubject(_ name: String, role: LocalizedStringKey) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "person.crop.circle").foregroundStyle(ChirpTheme.secondary)
                .accessibilityHidden(true)
            Text(verbatim: name).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Text(role).font(.subheadline).foregroundStyle(ChirpTheme.secondary)
        }
        .padding(.vertical, 3)
        .privacySensitive()
    }

    @ViewBuilder private func adminActions<Actions: View>(@ViewBuilder actions: () -> Actions) -> some View {
        #if os(macOS)
        HStack(spacing: 12) { actions() }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.vertical, 3)
        #else
        VStack(spacing: 12) { actions() }
            .padding(.vertical, 4)
            .listRowSeparator(.hidden)
        #endif
    }

    private func memberSummary(_ member: AdminDevice, thisDevice: Bool, ownAccount: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let name = Text(verbatim: member.name).font(.headline)
            let status = HStack(spacing: 6) {
                if thisDevice {
                    ChirpStatusPill("本机", tone: ChirpTheme.success)
                } else if ownAccount {
                    ChirpStatusPill("我的账号", tone: ChirpTheme.info)
                }
                if member.blocked {
                    ChirpStatusPill(member.banned ? "账号已封禁" : "设备已撤销", tone: ChirpTheme.danger)
                }
            }
            if ownAccount || member.blocked {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { name; status }.fixedSize()
                    VStack(alignment: .leading, spacing: 5) { name; status }
                }
            } else {
                name
            }
            #if os(macOS)
            MessageText("设备指纹 \(member.fingerprint.prefix(6).hexString)…")
                .font(.callout.monospacedDigit()).foregroundStyle(ChirpTheme.secondary)
            #else
            MessageText("设备指纹 \(member.fingerprint.prefix(6).hexString)")
                .font(.footnote.monospaced()).foregroundStyle(ChirpTheme.secondary)
            #endif
        }
    }

    private func localTime(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale, timeZone: timeZone))
    }

    @ViewBuilder private var maintenanceControls: some View {
        Section {
            if let window = reviewedWindow, window == app.maintenance {
                maintenanceEditor(window)
            } else {
                Label("维护状态已变化，请刷新后再操作。", systemImage: "arrow.clockwise")
                    .foregroundStyle(ChirpTheme.warning.foreground)
                Button("刷新") { Task { await reload() } }.chirpBorderedButtons()
            }
        }
        if let expiry = app.certificateExpiry {
            Section {
                HStack(spacing: 14) {
                    SettingsArt(pose: .license, tint: ChirpTheme.teal.fill)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("服务器在线证书").font(.headline)
                        #if os(macOS)
                        HStack(spacing: 6) {
                            Text("有效至")
                            Text(verbatim: localTime(expiry)).monospacedDigit().textSelection(.enabled)
                        }
                        .foregroundStyle(ChirpTheme.secondary)
                        if certificateReminder == nil {
                            Text("证书由服务器维护者负责续期。").font(.callout).foregroundStyle(ChirpTheme.secondary)
                        }
                        #else
                        LabeledContent("有效至") {
                            Text(verbatim: localTime(expiry)).monospacedDigit().textSelection(.enabled)
                        }
                        .foregroundStyle(ChirpTheme.secondary)
                        if certificateReminder == nil {
                            Text("证书由服务器维护者负责续期。").font(.footnote).foregroundStyle(ChirpTheme.secondary)
                        }
                        #endif
                    }
                }
                #if os(iOS)
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                #endif
            }
        }
        #if os(macOS)
        Section {
            DisclosureGroup {
                MacReferenceValue(title: "服务器地址", value: api.site.origin, compact: true)
                    .accessibilityIdentifier("admin-server-address")
                MacReferenceValue(title: "服务器编号", value: api.site.sid.base64URL, groupBase64URL: true, compact: true)
                MacReferenceValue(title: "服务器根指纹", value: api.site.pin.base64URL, groupBase64URL: true, compact: true)
            } label: {
                Label("服务器信息", systemImage: "server.rack")
                    .labelStyle(SettingsLabel(pose: .identity, tint: ChirpTheme.hero))
                    .accessibilityIdentifier("admin-server-info")
            }
        }
        #else
        Section {
            DisclosureGroup {
                PhoneReferenceValue(title: "服务器地址", value: api.site.origin, valueIdentifier: "admin-server-address", size: .compact)
                PhoneReferenceValue(title: "服务器编号", value: api.site.sid.base64URL, size: .compact, groupBase64URL: true)
                PhoneReferenceValue(title: "服务器根指纹", value: api.site.pin.base64URL, size: .compact, groupBase64URL: true)
            } label: {
                Label("服务器信息", systemImage: "server.rack")
                    .labelStyle(SettingsLabel(pose: .identity, tint: ChirpTheme.hero))
                    .padding(.vertical, 5)
                    .accessibilityIdentifier("admin-server-info")
            }
        }
        #endif
    }

    @ViewBuilder private func maintenanceEditor(_ window: LobbyMaintenance) -> some View {
        let active = window.active
        let target = AdminTarget.maintenance(revision: window.revision, active: active)
        #if os(macOS)
        let effect: LocalizedStringKey = active
            ? "从现在起重新计时。仍会暂停新入房和发送新附件，到时需手动结束维护。"
            : "维护会取消候场，暂停新入房和发送新附件。到时需手动结束维护。"
        let end = Button("结束维护") {
            change(AdminAction("maintenance", ["revision": .uint(window.revision), "minutes": .uint(0)], "结束维护",
                               target: target, consequence: "结束后，成员可以重新申请入房和发送新附件。"))
        }
        .accessibilityIdentifier("admin-maintenance-end")
        #else
        let effect: LocalizedStringKey = active
            ? "从现在起重新计算预计结束时间。入房和新附件预留仍会暂停，需手动结束维护。"
            : "维护会取消候场，暂停新入房和新附件预留。到时仍需手动结束。"
        let status: LocalizedStringKey = active ? "维护进行中" : "未开启维护"
        let end = Button("结束维护") {
            change(AdminAction("maintenance", ["revision": .uint(window.revision), "minutes": .uint(0)], "结束维护",
                               target: target, consequence: "结束后成员可再次申请入房和预留新附件。"))
        }
        .accessibilityIdentifier("admin-maintenance-end")
        #endif
        #if os(macOS)
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                if let deadline = window.deadline {
                    TimelineView(.explicit([Date.now, deadline].sorted())) { context in
                        Label(context.date >= deadline ? "已到预计结束时间" : "维护进行中", systemImage: "clock.fill")
                            .font(.headline).foregroundStyle(ChirpTheme.warning.foreground)
                    }
                    Text("已暂停新入房和发送新附件。需手动结束维护。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Label("未开启维护", systemImage: "clock").font(.headline)
                    Text(effect).font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if active {
                Spacer(minLength: 0)
                end.macAction(.primary).fixedSize()
            }
        }
        .padding(.vertical, 4)
        if let start = window.started, let deadline = window.deadline {
            HStack(spacing: 32) {
                AdminField("开始时间", localTime(start))
                AdminField("预计结束时间", localTime(deadline))
            }
            .monospacedDigit()
        }
        #else
        VStack(alignment: .leading, spacing: 12) {
            let summary: LocalizedStringKey = active
                ? "已暂停新入房和新附件预留。结束维护后恢复。" : effect
            SettingLinkLabel(title: status, detail: summary, symbol: "clock",
                             colors: active ? (ChirpTheme.warning.background, ChirpTheme.warning.foreground) : ChirpTheme.violet,
                             artwork: .chime)
            if let start = window.started, let deadline = window.deadline {
                VStack(spacing: 8) {
                    LabeledContent("开始时间") { Text(verbatim: localTime(start)) }
                    LabeledContent("预计结束时间") { Text(verbatim: localTime(deadline)) }
                }
                .font(.subheadline).monospacedDigit().foregroundStyle(ChirpTheme.secondary)
            }
            if active { end.phoneAction(.primary, expand: true) }
        }
        .padding(.vertical, 4)
        #endif
        let minutes = UInt64(duration)
        let valid = minutes.map { (1...1440).contains($0) } ?? false
        let field = ChirpFormField(label: "预计时长（分钟）", needsDoneKey: true, invalid: !valid) {
            TextField("预计时长（分钟）", text: $duration, prompt: Text("1 到 1440").foregroundColor(ChirpTheme.muted))
                .accessibilityIdentifier("admin-maintenance-duration")
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
        }
        let hint = Text("请输入 1 到 1440 分钟。").foregroundStyle(ChirpTheme.danger.foreground)
        let title: LocalizedStringKey = active ? "更新维护时长" : "开始维护"
        let schedule = Button(title, role: active ? nil : .destructive) {
            guard let minutes, valid else { return }
            change(AdminAction("maintenance", ["revision": .uint(window.revision), "minutes": .uint(minutes)],
                               title, target: target, fields: [AdminField("预计时长（分钟）", String(minutes))],
                               destructive: !active, consequence: effect))
        }
        #if os(iOS)
        .phoneAction(active ? .secondary : .danger)
        .padding(.bottom, 4) // Centre the compact action on the 48-point field.
        #else
        .macAction(active ? .secondary : .danger)
        #endif
        .disabled(!valid)
        .accessibilityIdentifier("admin-maintenance-schedule")
        AdminEditLine {
            #if os(macOS)
            field.frame(maxWidth: 224)
            #else
            field
            #endif
        } hint: {
            if !valid { hint }
            if valid {
                Text(active ? "可设置 1 至 1440 分钟。更新后从现在起重新计时，仍需手动结束。" : "可设置 1 至 1440 分钟。")
                    .foregroundStyle(ChirpTheme.secondary)
            }
        } action: {
            schedule
        }
    }

    private func reload() async {
        guard !busy, review == nil else { return }
        busy = true
        completed = false
        failure = nil
        defer { busy = false }
        do { try await refresh() }
        catch { failure = .capture(error) }
    }

    private func refresh() async throws {
        let settings = try await api.post("/admin/settings")
        let window = try LobbyMaintenance(settings.field("maintenance"))
        let registration = try settings.field("registration").flag
        let current = try app.administrator(on: api)
        let requests = try await api.adminList("/admin/requests", parse: RequestRow.init)
        let devices = try await api.listedDevices(own: current, all: true)
        let listed = try await api.listedRooms()
        guard try app.administrator(on: api) == current else { throw ClientFailure(.adminTargetChanged) }
        localID = current.id
        open = registration
        if reviewedWindow != window { duration = "30" }
        reviewedWindow = window
        pending = requests
        members = devices
        rooms = listed
        loaded = true
        if case let .room(id)? = path.last, !listed.contains(where: { $0.id == id }) { path.removeLast() }
    }

    private func check(_ action: AdminAction) throws {
        _ = try app.administrator(on: api)
        guard action.target.matches(rooms: app.rooms, maintenance: app.maintenance)
        else { throw ClientFailure(.adminTargetChanged) }
    }

    private func change(_ action: AdminAction) {
        guard !busy, review == nil else { return }
        busy = true
        completed = false
        failure = nil
        Task {
            defer { busy = false }
            do {
                try check(action)
                let intent = try await api.prepareAdmin("/admin/" + action.path, action.body)
                do { try check(action) }
                catch { api.dismissAdmin(intent); throw error }
                review = AdminReview(intent: intent, action: action)
            } catch { failure = .capture(error) }
        }
    }

    private func confirm(_ item: AdminReview) {
        guard !busy, review?.id == item.id else { return }
        review = nil
        busy = true
        Task {
            defer {
                busy = false
                api.dismissAdmin(item.intent)
            }
            do {
                try check(item.action)
                if item.intent.requiresPresence {
                    let context = try await DeviceIdentityStore.authorize(purpose: "验证身份以确认管理操作")
                    context.invalidate()
                }
                try check(item.action)
                try await api.recheckAdmin(item.action.target, own: app.administrator(on: api))
                try check(item.action)
                try await api.confirmAdmin(item.intent)
                item.action.onConfirmed?()
                #if os(macOS)
                item.action.target.removeConfirmedRequest(from: &pending)
                completedTitle = item.action.macCompletion
                #endif
                completed = true
                if item.action.path == "room/create" {
                    newRoom = ""
                }
                try await refresh()
                if item.action.path == "room/description" { descriptionSave = UUID() }
            } catch { failure = .capture(error) }
        }
    }
}

private struct AdminAction {
    let path: String
    let body: [String: CBOR]
    let title: LocalizedStringKey
    let target: AdminTarget
    let fields: [AdminField]
    let destructive: Bool
    let consequence: LocalizedStringKey?
    let onConfirmed: (@MainActor () -> Void)?

    init(_ path: String, _ body: [String: CBOR], _ title: LocalizedStringKey, target: AdminTarget,
         fields: [AdminField] = [], destructive: Bool = false, consequence: LocalizedStringKey? = nil,
         onConfirmed: (@MainActor () -> Void)? = nil) {
        self.path = path
        self.body = body
        self.title = title
        self.target = target
        self.fields = fields
        self.destructive = destructive
        self.consequence = consequence
        self.onConfirmed = onConfirmed
    }
}

#if os(macOS)
extension AdminTarget {
    /// A failed list refresh must not offer another decision on a confirmed request.
    func removeConfirmedRequest(from pending: inout [AdminApplication]) {
        if case let .application(request) = self {
            pending.removeAll { $0 == request }
        }
    }
}

private extension AdminAction {
    /// Name the affected account or room where the same action can apply to many rows.
    var macCompletion: LocalizedStringKey {
        switch target {
        case .application(let request):
            return path == "approve" ? "已批准「\(request.name)」的申请" : "已拒绝「\(request.name)」的申请"
        case .member(let member):
            switch path {
            case "ban-account": return "已封禁「\(member.name)」的账号"
            case "ban-device": return "已封禁「\(member.name)」的设备"
            default: return "已重置「\(member.name)」的昵称"
            }
        case .room(let room, let member):
            if let member { return "已将「\(member.name)」移出房间" }
            if path == "room/delete" { return "已删除房间「\(room.name)」" }
            if path == "room/clear-password" { return "已清除房间密码" }
            if path == "room/password" { return "已设置房间密码" }
            return "房间更改已保存"
        case .registration(let open):
            return open ? "已关闭注册" : "已开放注册"
        case .createRoom: return "已创建房间"
        case .maintenance(_, let active):
            return fields.isEmpty ? "已结束维护" : active ? "已更新维护时长" : "已开始维护"
        }
    }

    func macTitle(for local: TrustedDevice?) -> LocalizedStringKey {
        switch target {
        case .application(let request) where path == "approve":
            return request.kind == "recover" ? "批准账号恢复" : "批准注册申请"
        case .member(let member) where member.account == local?.account:
            if path == "ban-device", member.id == local?.id { return "封禁本机" }
            if path == "ban-account" { return "封禁我的账号" }
            return title
        default:
            return title
        }
    }
}
#endif

private struct AdminReview: Identifiable {
    let intent: AdminIntent
    let action: AdminAction
    var id: UUID { intent.id }
}

private struct AdminReviewView: View {
    let item: AdminReview
    let server: String
    let cancel: () -> Void
    let confirm: () -> Void
    @State private var expired = false
    @State private var verified = false
    #if os(iOS)
    @State private var narrow = false

    private var condensed: Bool { narrow && item.action.fields.count >= 4 }
    #endif
    private var requiresVerification: Bool { item.action.path == "approve" }
    #if os(iOS)

    // Short operations should keep their warning and decision together. Long
    // identifiers and the approval check need the full height of the sheet.
    private var heights: Set<PresentationDetent> {
        let fields = item.action.fields
        guard fields.count <= 4, !requiresVerification else { return [.large] }
        let fieldHeight = fields.reduce(CGFloat.zero) { height, field in
            height + (field.identifier ? (field.value.count > 40 ? 132 : 98) : 60)
        }
        let base: CGFloat = (item.action.consequence == nil ? 308 : 378) + (item.intent.requiresPresence ? 28 : 0)
        guard base + fieldHeight < 820 else { return [.large] }
        return [.height(base + fieldHeight), .large]
    }

    var body: some View {
        NavigationStack {
            ChirpForm {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                            .font(.title2)
                            .foregroundStyle(ChirpTheme.accent)
                            .frame(width: 40, height: 40)
                            .background(ChirpTheme.accentSubtle, in: .rect(cornerRadius: 12))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: server)
                                .font(.headline).foregroundStyle(ChirpTheme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                            if expired {
                                Text("本次确认已过期")
                                    .font(.footnote.weight(.semibold)).foregroundStyle(ChirpTheme.warning.foreground)
                            } else if item.intent.requiresPresence {
                                Text("确认后，需要在本机验证身份。")
                                    .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                            }
                        }
                    }
                    .padding(.vertical, condensed ? 0 : 3)
                    .listRowInsets(condensed ? EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14) : nil)
                    if let consequence = item.action.consequence {
                        Label(consequence, systemImage: item.action.destructive ? "exclamationmark.triangle.fill" : "info.circle")
                            .foregroundStyle(item.action.destructive ? ChirpTheme.danger.foreground : ChirpTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.medium)).lineSpacing(2).padding(.vertical, condensed ? 0 : 4)
                            .listRowInsets(condensed ? EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14) : nil)
                            .listRowBackground(item.action.destructive ? ChirpTheme.danger.background : ChirpTheme.accentSubtle)
                    }
                }
                if !item.action.fields.isEmpty {
                    Section {
                        ForEach(item.action.fields.indices, id: \.self) { index in
                            item.action.fields[index].reviewRow(condensed: condensed)
                                .listRowInsets(condensed ? EdgeInsets(top: 0, leading: 14, bottom: 4, trailing: 14)
                                               : EdgeInsets(top: 2, leading: 16, bottom: 6, trailing: 16))
                        }
                        if requiresVerification && !expired {
                            Toggle("已与申请人核对申请编号和完整指纹", isOn: $verified)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(minHeight: 48)
                                .tint(ChirpTheme.accent)
                                .listRowInsets(condensed ? EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14) : nil)
                                .accessibilityIdentifier("admin-verify-request")
                        }
                    }
                }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width < 400 } action: { narrow = $0 }
            .listSectionSpacing(condensed ? .compact : .default)
            .navigationTitle(item.action.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 8) {
                    if !expired { DeadlineLabel(deadline: item.intent.expires, purpose: .confirmation) }
                    actions
                }
                .phoneFooter()
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel, action: cancel)
                        .accessibilityIdentifier("cancel-admin-action")
                }
            }
        }
        .task(id: item.id) {
            do { try await Task.sleep(until: item.intent.expires, clock: .continuous) } catch { return }
            expired = true
        }
        .presentationDetents(heights)
        .presentationDragIndicator(.visible)
    }


    @ViewBuilder private var actions: some View {
        if expired {
            Label("确认已过期。请返回后重新发起操作。", systemImage: "clock.badge.exclamationmark")
                .foregroundStyle(ChirpTheme.warning.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .listRowSeparator(.hidden)
            Button("返回", action: cancel)
                .keyboardShortcut(.cancelAction)
                .chirpPrimaryAction().controlSize(.large)
        } else {
            Button(role: item.action.destructive ? .destructive : nil) {
                guard !requiresVerification || verified else { return }
                guard ContinuousClock.now < item.intent.expires else { expired = true; return }
                confirm()
            } label: {
                Text(item.action.title)
                    .frame(maxWidth: .infinity)
            }
            .chirpPrimaryAction(destructive: item.action.destructive).controlSize(.large)
            .disabled(requiresVerification && !verified)
            .accessibilityIdentifier("confirm-admin-action")
        }
    }
    #else
    @Environment(ApplicationSession.self) private var app: ApplicationSession?

    private var title: LocalizedStringKey { item.action.macTitle(for: app?.ownDevice) }
    private var tone: ChirpTheme.Status {
        if expired { return ChirpTheme.warning }
        return item.action.destructive ? ChirpTheme.danger : ChirpTheme.info
    }

    var body: some View {
        VStack(spacing: 0) {
            heading
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let consequence = item.action.consequence, !expired {
                        Label(consequence, systemImage: item.action.destructive ? "exclamationmark.triangle.fill" : "info.circle")
                            .font(.body.weight(.medium)).lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .chirpNotice(tone)
                    }
                    if !item.action.fields.isEmpty {
                        details
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 364)
            VStack(spacing: 12) {
                if requiresVerification && !expired {
                    Toggle("已与申请人核对申请编号和完整指纹", isOn: $verified)
                        .font(.body.weight(.medium)).toggleStyle(MacAcknowledgementStyle())
                        .accessibilityIdentifier("admin-verify-request")
                }
                HStack(spacing: 12) {
                    if expired {
                        Text("确认已过期。请返回后重新发起操作。")
                            .foregroundStyle(ChirpTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("返回", action: cancel)
                            .keyboardShortcut(.cancelAction).macAction(.primary)
                    } else {
                        DeadlineLabel(deadline: item.intent.expires, purpose: .confirmation)
                        Spacer(minLength: 0)
                        Button("取消", role: .cancel, action: cancel)
                            .keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("cancel-admin-action")
                        Button(title, role: item.action.destructive ? .destructive : nil) {
                            guard !requiresVerification || verified else { return }
                            guard ContinuousClock.now < item.intent.expires else { expired = true; return }
                            confirm()
                        }
                        .macAction(item.action.destructive ? .danger : .primary)
                        .disabled(requiresVerification && !verified)
                        .accessibilityIdentifier("confirm-admin-action")
                    }
                }
            }
            .macSheetFooter()
        }
        .foregroundStyle(ChirpTheme.ink)
        .frame(width: 624)
        .fixedSize(horizontal: false, vertical: true)
        .background(ChirpTheme.canvas)
        .macFittedSheet()
        .withPresentationPreferences()
        .task(id: item.id) {
            do { try await Task.sleep(until: item.intent.expires, clock: .continuous) } catch { return }
            expired = true
        }
    }

    private var heading: some View {
        HStack(spacing: 14) {
            Image(systemName: expired ? "clock.badge.exclamationmark" :
                    item.action.destructive ? "exclamationmark.shield" : "checkmark.shield")
                .font(.system(size: 21, weight: .medium)).foregroundStyle(tone.foreground)
                .frame(width: 42, height: 42).background(tone.background, in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                HStack(spacing: 10) {
                    Text(verbatim: server).lineLimit(1).truncationMode(.middle).help(Text(verbatim: server))
                    if expired || item.intent.requiresPresence {
                        Circle().frame(width: 3, height: 3).accessibilityHidden(true)
                    }
                    if expired {
                        Text("本次确认已过期").foregroundStyle(ChirpTheme.warning.foreground).fixedSize()
                    } else if item.intent.requiresPresence {
                        Text("确认后，需要在本机验证身份。").fixedSize()
                    }
                }
                .font(.callout).foregroundStyle(ChirpTheme.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.vertical, 16)
        .background(ChirpTheme.raised)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var details: some View {
        let fields = item.action.fields
        return VStack(alignment: .leading, spacing: 10) {
            ForEach(fields.indices, id: \.self) { index in
                let field = fields[index]
                HStack(alignment: field.identifier ? .center : .firstTextBaseline, spacing: 12) {
                    Text(field.title).font(.callout.weight(.medium))
                        .foregroundStyle(ChirpTheme.secondary)
                        .frame(width: 116, alignment: .leading)
                    if field.identifier {
                        MacReferenceValue(title: field.title, value: field.value, showsHeading: false, compact: true)
                    } else {
                        Text(verbatim: field.value).font(.body.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .privacySensitive()
        .padding(14).macPanel(radius: 12)
    }
    #endif
}

#if os(iOS)
private func adminPrompt(_ title: LocalizedStringKey, hint: LocalizedStringKey) -> Text {
    Text(hint).foregroundColor(ChirpTheme.muted)
}
#endif

private struct AdminEditLine<Field: View, Hint: View, Action: View>: View {
    var multiline = false
    @ViewBuilder let field: () -> Field
    @ViewBuilder let hint: () -> Hint
    @ViewBuilder let action: () -> Action

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 12) {
                field()
                action().fixedSize().padding(.bottom, 6)
            }
            hint().font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        #else
        VStack(alignment: .leading, spacing: 8) {
            if multiline {
                field()
                hint().font(.footnote).fixedSize(horizontal: false, vertical: true)
                action()
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: 12) {
                        field().frame(idealWidth: 168)
                        action().fixedSize().padding(.bottom, 2)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        field()
                        action()
                    }
                }
                hint().font(.footnote).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        #endif
    }
}

private struct RoomNameHint: View {
    var body: some View {
        Text("请输入 1 至 80 个字符，不能包含换行或控制字符。")
            .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
    }
}

private struct AdminField: View {
    let title: LocalizedStringKey
    let value: String
    let identifier: Bool

    init(_ title: LocalizedStringKey, _ value: String, identifier: Bool = false) {
        self.title = title
        self.value = value
        self.identifier = identifier
    }

    var body: some View {
        #if os(macOS)
        if identifier { MacReferenceValue(title: title, value: value, compact: true) }
        else { field.frame(maxWidth: .infinity, alignment: .leading) }
        #else
        if identifier { PhoneReferenceValue(title: title, value: value, size: .compact) }
        else { field }
        #endif
    }

    #if os(iOS)
    @ViewBuilder func reviewRow(condensed: Bool) -> some View {
        if identifier {
            PhoneReferenceValue(title: title, value: value, size: condensed ? .condensed : .compact)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(title).font(.subheadline).foregroundStyle(ChirpTheme.secondary).fixedSize()
                    Spacer(minLength: 0)
                    Text(verbatim: value).font(.headline).fixedSize()
                }
                field
            }
            .privacySensitive()
        }
    }
    #endif

    private var field: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
            Text(verbatim: value)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }.padding(.vertical, 4).privacySensitive()
    }
}

// The editor owns the draft. A delayed server confirmation may only clear
// this instance, never a new editor opened for this or another room.
@MainActor @Observable private final class RoomPasswordDraft {
    var password = ""
    var repeated = ""

    func clear() {
        password = ""
        repeated = ""
    }
}

private struct AdminRoomEditor: View {
    let room: NativeAdminView.RoomRow
    let members: [LobbyRoom.Member]
    let descriptionSave: UUID?
    let change: (AdminAction) -> Void
    @State private var name: String
    @State private var description: String
    @State private var passwords = RoomPasswordDraft()
    private enum Entry { case newPassword, repetition }
    @FocusState private var entry: Entry?
    @State private var showPassword = false
    @State private var showRepetition = false

    init(room: NativeAdminView.RoomRow, members: [LobbyRoom.Member], descriptionSave: UUID?, change: @escaping (AdminAction) -> Void) {
        self.room = room
        self.members = members
        self.descriptionSave = descriptionSave
        self.change = change
        _name = State(initialValue: room.name)
        _description = State(initialValue: room.description)
    }

    private func edit(_ path: String, _ body: [String: CBOR], _ title: LocalizedStringKey,
                      removing: LobbyRoom.Member? = nil,
                      fields: [AdminField] = [], destructive: Bool = false, consequence: LocalizedStringKey? = nil,
                      onConfirmed: (@MainActor () -> Void)? = nil) {
        var payload = body
        payload["room"] = .text(room.id)
        let roomName = AdminField("房间名称", room.name)
        let roomID = AdminField("房间编号", room.id, identifier: true)
        // Review the names together before comparing the longer identifiers.
        let names = [roomName] + fields.filter { !$0.identifier }
        let details = names + [roomID] + fields.filter(\.identifier)
        change(AdminAction("room/" + path, payload, title, target: .room(room, removing: removing),
                           fields: details,
                           destructive: destructive, consequence: consequence, onConfirmed: onConfirmed))
    }

    var body: some View {
        #if os(macOS)
        HStack(spacing: 14) {
            RoomThumbnail(room: room, active: false, size: 48)
            Text(verbatim: room.name).font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if room.isDefault { ChirpStatusPill("默认房间").fixedSize() }
        }
        .padding(.vertical, 4).containerValue(\.macFormRole, .heading)
        #else
        PhoneRoomBanner(room: room, fullTitle: true) {
            HStack(spacing: 6) {
                Text("房间编号").fixedSize()
                Text(verbatim: room.id).monospaced().lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("房间编号 \(room.id)")
            .accessibilityValue(room.hasPassword ? "已设置密码" : "未设置密码")
        }
        .clipShape(.rect(cornerRadius: 18))
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        #endif
        #if os(macOS)
        Section {
            let title = AdminRoomInput.name(name)
            MacRoomDraftLine(label: "房间名称", action: "保存房名", hint: "例如，周末读书会",
                             draft: $name, value: title, original: room.name) { value in
                edit("rename", ["name": .text(value)], "保存房名", fields: [AdminField("新房间名称", value)])
            }
            let detail = AdminRoomInput.description(description)
            MacRoomDraftLine(label: "房间说明", action: "保存房间说明", hint: "介绍这个房间，或留空使用默认说明",
                             draft: $description, value: detail, original: room.description, multiline: true) { value in
                edit("description", ["description": .text(value)], "保存房间说明",
                     fields: value.isEmpty ? [] : [AdminField("新说明", value)],
                     consequence: value.isEmpty ? "留空将恢复默认房间说明。" : nil)
            }
        }
        .onChange(of: room.name) { old, new in if name == old { name = new } }
        .onChange(of: room.description) { old, new in if description == old { description = new } }
        .onChange(of: descriptionSave) { description = room.description }
        #else
        Section {
            let value = AdminRoomInput.name(name)
            AdminEditLine {
                ChirpFormField(label: "房间名称", invalid: value == nil) { TextField("房间名称", text: $name, prompt: adminPrompt("房间名称", hint: "例如，周末读书会")) }
            } hint: {
                if value == nil { RoomNameHint() }
            } action: {
                Button("保存名称") {
                    guard let value else { return }
                    name = value
                    edit("rename", ["name": .text(value)], "保存名称", fields: [AdminField("新房间名称", value)])
                }.chirpPrimaryAction().disabled(value == nil || value == room.name)
            }
        }
        .onChange(of: room.name) { old, new in if name == old { name = new } }

        Section {
            let value = AdminRoomInput.description(description)
            AdminEditLine(multiline: true) {
                ChirpFormField(label: "房间说明", needsDoneKey: true, invalid: value == nil) {
                    TextField("房间说明", text: $description, prompt: adminPrompt("房间说明", hint: "介绍这个房间，或留空使用默认说明"), axis: .vertical).lineLimit(2...6)
                }
            } hint: {
                if value == nil {
                    Text("说明最多 280 个字符，可以换行，不能包含其他控制字符。")
                        .font(.callout).foregroundStyle(ChirpTheme.danger.foreground)
                } else if value == "" {
                    Text("留空将恢复默认房间说明。").foregroundStyle(ChirpTheme.secondary)
                }
            } action: {
                Button("保存说明") {
                    guard let value else { return }
                    description = value
                    edit("description", ["description": .text(value)], "保存说明",
                         fields: value.isEmpty ? [] : [AdminField("新房间说明", value)],
                         consequence: value.isEmpty ? "留空将恢复默认房间说明。" : nil)
                }.chirpPrimaryAction().disabled(value == nil || value == room.description)
            }
        }
        .onChange(of: room.description) { old, new in if description == old { description = new } }
        // An intentionally empty draft is valid. Replace it with the server
        // default only after a confirmed save, never on an unrelated refresh.
        .onChange(of: descriptionSave) { description = room.description }
        #endif

        passwordSection
        Section {
            if members.isEmpty { Text("房间内暂无成员").foregroundStyle(ChirpTheme.secondary) }
            ForEach(members) { member in
                ChirpDestructiveButton("移出房间") {
                    edit("kick", ["entry_id": .text(member.id)], "移出房间", removing: member,
                         fields: [AdminField("昵称", member.name), AdminField("入房编号", member.id, identifier: true)],
                         destructive: true, consequence: "这会结束该成员本次通话。对方之后仍可重新加入。")
                }
                .controlSize(.small)
                .adaptiveActionRow {
                    HStack(spacing: 12) {
                        ProfileAvatar(name: member.name, account: member.account)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: member.name).font(.headline)
                            #if os(iOS)
                            Text(verbatim: String(member.id.prefix(12)) + (member.id.count > 12 ? "…" : ""))
                                .font(.subheadline.monospaced()).foregroundStyle(ChirpTheme.secondary)
                            #else
                            if members.contains(where: { $0.id != member.id && $0.name == member.name }) {
                                MessageText("入房编号 \(String(member.id.prefix(12)))…")
                                    .font(.callout.monospaced()).foregroundStyle(ChirpTheme.secondary)
                            }
                            #endif
                        }
                    }
                }
                #if os(macOS)
                .chirpPlainHover(padding: 6)
                #endif
            }
        } header: {
            #if os(iOS)
            Text("房间成员 · \(members.count)")
                .font(.subheadline.weight(.semibold)).foregroundStyle(ChirpTheme.accent).textCase(nil)
            #else
            MessageText("房间成员 · \(members.count)").foregroundStyle(ChirpTheme.secondary)
            #endif
        }
        Section {
            AdminField("房间编号", room.id, identifier: true)
            #if os(iOS)
            if !room.isDefault {
                ChirpDestructiveButton("删除房间") {
                    edit("delete", [:], "删除房间", destructive: true,
                         consequence: "删除后所有成员将离房，候场位置全部取消。此操作无法撤销，重建同名房间会获得新编号。")
                }
            }
            #endif
        }
        #if os(macOS)
        if !room.isDefault {
            Section {
                ChirpDestructiveButton("删除房间") {
                    edit("delete", [:], "删除房间", destructive: true,
                         consequence: "删除后所有成员将离房，候场中的人会退出队列。操作无法撤销，同名新房间也会使用不同的编号。")
                }
                .adaptiveActionRow {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: room.name).font(.headline)
                        Text("所有成员将离房，候场也会取消。删除后无法恢复。")
                            .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    }
                }
            }
        }
        #endif
    }

    private var passwordSection: some View {
        Section {
            DisclosureGroup {
                passwordEditor
            } label: {
                #if os(macOS)
                HStack(spacing: 10) {
                    Image(systemName: room.hasPassword ? "lock.fill" : "lock.open")
                        .foregroundStyle(ChirpTheme.icon).accessibilityHidden(true)
                    Text(room.hasPassword ? "管理房间密码" : "设置密码").font(.headline)
                    Text(room.hasPassword ? "已设置密码" : "未设置密码")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                }
                #else
                Label(room.hasPassword ? "管理房间密码" : "设置密码", systemImage: "key.fill")
                    .labelStyle(SettingsLabel(pose: .key, tint: ChirpTheme.hero))
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("admin-room-password-controls")
                #endif
            }
            #if os(macOS)
            .accessibilityIdentifier("admin-room-password-controls")
            #endif
        } header: {
        }
    }

    private var clearPasswords: @MainActor () -> Void {
        { [weak passwords] in passwords?.clear() }
    }

    @ViewBuilder private var passwordEditor: some View {
        @Bindable var draft = passwords
        let password = draft.password
        let valid = AdminRoomInput.validPassword(password)
        // Swift String equality treats some byte-distinct passwords as equal.
        let matches = password.utf8.elementsEqual(draft.repeated.utf8)
        #if os(iOS)
        VStack(alignment: .leading, spacing: 7) {
            Text("新房间密码").font(.body.weight(.medium)).accessibilityHidden(true)
            PhonePasswordInput(title: "新房间密码", hint: "输入 8 至 128 位密码", identifier: "admin-new-password",
                               text: $draft.password, revealed: $showPassword, focus: $entry, field: .newPassword,
                               invalid: !password.isEmpty && !valid, contentType: .newPassword)
                .submitLabel(.next)
                .onSubmit { showPassword = false; entry = .repetition }
        }
        .padding(.vertical, 4)
        VStack(alignment: .leading, spacing: 7) {
            Text("再次输入房间密码").font(.body.weight(.medium)).accessibilityHidden(true)
            PhonePasswordInput(title: "再次输入房间密码", hint: "再次输入新密码", identifier: "admin-repeat-password",
                               text: $draft.repeated, revealed: $showRepetition, focus: $entry, field: .repetition,
                               invalid: !draft.repeated.isEmpty && !matches, contentType: .newPassword,
                               show: "显示再次输入的密码", hide: "隐藏再次输入的密码")
                .submitLabel(.done)
                .onSubmit { entry = nil }
            if !draft.repeated.isEmpty && !matches {
                Label("两次输入的房间密码不同。", systemImage: "exclamationmark.circle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ChirpTheme.danger.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)

        Text("请使用 8 至 128 位密码，避免换行和控制字符。部分表情和组合字符会占多位。")
            .font(.footnote)
            .foregroundStyle(password.isEmpty || valid ? ChirpTheme.secondary : ChirpTheme.danger.foreground)
        Button("设置密码") {
            guard valid, matches else { return }
            edit("password", ["password": .text(password)], "设置密码",
                 consequence: "之后入房需要新密码。所有候场位置将取消，已入房的成员可继续通话。", onConfirmed: clearPasswords)
        }.chirpPrimaryAction().disabled(!valid || !matches)
        if room.hasPassword {
            ChirpDestructiveButton("清除密码") {
                edit("clear-password", [:], "清除密码", destructive: true,
                     consequence: "清除后入房无需密码。所有候场位置将取消，已入房的成员可继续通话。", onConfirmed: clearPasswords)
            }
        }
        #else
        VStack(alignment: .leading, spacing: 14) {
            if room.hasPassword {
                HStack {
                    Text("清除后，加入房间就不再需要密码。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    Spacer(minLength: 8)
                    Button("清除密码", role: .destructive) {
                        hidePasswords()
                        edit("clear-password", [:], "清除密码", destructive: true,
                             consequence: "清除后入房无需密码。候场中的人会退出队列，已入房的成员可继续通话。", onConfirmed: clearPasswords)
                    }
                    .macAction(.quietDanger, compact: true)
                }
                Divider()
            }
            let mismatch = !draft.repeated.isEmpty && !matches
            VStack(alignment: .leading, spacing: 7) {
                Text("新房间密码").fontWeight(.medium).accessibilityHidden(true)
                MacPasswordInput(title: "新房间密码", hint: "输入 8 至 128 位密码", text: $draft.password, revealed: $showPassword)
                    .chirpInput(isFocused: entry == .newPassword, invalid: !password.isEmpty && !valid) { entry = .newPassword }
                    .focused($entry, equals: .newPassword)
                    .accessibilityIdentifier("admin-new-password")
                    .onSubmit { showPassword = false; entry = .repetition }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("再次输入房间密码").fontWeight(.medium).accessibilityHidden(true)
                MacPasswordInput(title: "再次输入房间密码", hint: "再次输入新密码", text: $draft.repeated,
                                 revealed: $showRepetition, show: "显示再次输入的密码", hide: "隐藏再次输入的密码")
                    .chirpInput(isFocused: entry == .repetition, invalid: mismatch) { entry = .repetition }
                    .focused($entry, equals: .repetition)
                    .accessibilityIdentifier("admin-repeat-password")
                    .onSubmit { hidePasswords() }
                if mismatch {
                    Label("两次输入的房间密码不同。", systemImage: "exclamationmark.circle.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.danger.foreground)
                }
            }
            HStack(spacing: 16) {
                Text(!password.isEmpty && !valid
                     ? "请使用 8 至 128 位密码，避免换行和控制字符。部分表情和组合字符会占多位。"
                     : "密码长度为 8 至 128 位。部分表情会占多位。")
                    .help("请使用 8 至 128 位密码，避免换行和控制字符。部分表情和组合字符会占多位。")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(password.isEmpty || valid ? ChirpTheme.secondary : ChirpTheme.danger.foreground)
                Spacer(minLength: 0)
                let title: LocalizedStringKey = room.hasPassword ? "更新密码" : "设置密码"
                Button(title) {
                    guard valid, matches else { return }
                    hidePasswords()
                    edit("password", ["password": .text(password)], title,
                         consequence: "之后入房需要新密码。候场中的人会退出队列，已入房的成员可继续通话。", onConfirmed: clearPasswords)
                }
                .macAction(.primary).fixedSize().disabled(!valid || !matches)
            }
        }
        .onDisappear { hidePasswords() }
        #endif
    }

    #if os(macOS)
    private func hidePasswords() {
        showPassword = false
        showRepetition = false
        entry = nil
    }
    #endif
}

#if os(macOS)
private struct MacRoomDraftLine: View {
    let label: LocalizedStringKey
    let action: LocalizedStringKey
    let hint: LocalizedStringKey
    @Binding var draft: String
    let value: String?
    let original: String
    var multiline = false
    let save: (String) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text(label).fontWeight(.medium)
                if value != original {
                    Text("未保存").font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.warning.foreground)
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                TextField(label, text: $draft, prompt: Text(hint).foregroundColor(ChirpTheme.muted),
                          axis: multiline ? .vertical : .horizontal)
                    .labelsHidden().accessibilityLabel(label)
                    .lineLimit(multiline ? 2...6 : 1...1)
                    .focused($focused)
                    .chirpInput(isFocused: focused, invalid: value == nil) { focused = true }
                Button {
                    guard let value, value != original else { return }
                    draft = value
                    save(value)
                } label: {
                    // Keep the two controls aligned at their natural localized width.
                    ZStack {
                        Text("保存房间说明").hidden().accessibilityHidden(true)
                        Text(action)
                    }
                }
                .macAction(.primary).fixedSize().padding(.bottom, 2)
                .disabled(value == nil || value == original)
            }
            if value == nil {
                if multiline {
                    Text("说明最多 280 个字符，可以换行，不能包含其他控制字符。")
                        .font(.callout).foregroundStyle(ChirpTheme.danger.foreground)
                } else {
                    RoomNameHint()
                }
            } else if value == "", multiline {
                Text("留空将恢复默认房间说明。").font(.callout).foregroundStyle(ChirpTheme.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
#endif
