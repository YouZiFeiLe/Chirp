#if os(iOS)
import SwiftUI

extension RoomSwitchRequest: Identifiable {
    var id: String { target.id }
}

/// Show both sides of a switch before releasing the current place. Never
/// include the room password in the summary, its identity or accessibility.
struct PhoneRoomSwitchReview: View {
    let choice: RoomSwitchRequest
    let source: LobbyRoom?
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(spacing: 14) {
                        roomRow("即将离开", id: choice.source.roomID, name: source?.name)
                        Divider().padding(.leading, 62)
                        roomRow("申请加入", id: choice.target.id, name: choice.target.name)
                    }
                    .padding(16).phonePanel()
                    Label("加入后默认开启麦克风", systemImage: "mic.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ChirpTheme.teal.ink)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("离开会清空本房聊天和草稿，并停止附件传输。即使取消申请，返回原房也需重新加入。")
                            .foregroundStyle(ChirpTheme.ink)
                        Text("目标房间满员、密码更改或服务器维护时，可能无法加入。")
                            .foregroundStyle(ChirpTheme.secondary)
                    }
                    .font(.subheadline).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(ChirpTheme.canvas)
            .navigationTitle("切换房间？")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel, action: cancel)
                        .accessibilityIdentifier("cancel-room-switch")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button("离开并申请加入", role: .destructive, action: confirm)
                    .chirpPrimaryAction(destructive: true)
                    .accessibilityIdentifier("confirm-room-switch")
                    .phoneFooter()
            }
        }
        .presentationDetents([.height(510), .large])
        .presentationDragIndicator(.visible)
        .chirpSheet()
    }

    private func roomRow(_ title: LocalizedStringKey, id: String, name: String?) -> some View {
        HStack(spacing: 14) {
            RoomArtwork(roomID: id, thumbnail: true)
                .frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).foregroundStyle(ChirpTheme.secondary).font(.footnote)
                Text(verbatim: name ?? id).font(.headline).foregroundStyle(ChirpTheme.ink)
                if source?.name == choice.target.name {
                    Text(verbatim: id).font(.footnote.monospaced()).foregroundStyle(ChirpTheme.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .privacySensitive().accessibilityElement(children: .combine)
    }
}

/// Keep the title on the shaded side of the painting. Room details can wrap
/// the entire name, even when the shorter directory label doesn't fit.
struct PhoneRoomBanner<Caption: View>: View {
    let room: RoomConfiguration
    var active = false
    var fullTitle = false
    @ViewBuilder let caption: () -> Caption
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        let art = !typeSize.isAccessibilitySize && heightClass != .compact
        RoomHeadingLayout(allowsArtwork: art) {
            VStack(alignment: .leading, spacing: 10) {
                if active {
                    ChirpCoverBadge("当前通话", symbol: "phone.fill")
                } else if room.isDefault {
                    ChirpCoverBadge("默认房间", symbol: "house.fill")
                } else if room.hasPassword {
                    ChirpCoverBadge("需要密码", symbol: "lock.fill")
                } else {
                    ChirpCoverBadge("语音房间", symbol: "waveform")
                }
                Text(verbatim: room.name)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .lineLimit(fullTitle ? nil : 2)
                    .minimumScaleFactor(fullTitle ? 1 : 0.86)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                caption()
            }
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 16)
            .frame(minHeight: art ? 136 : 0)
            .foregroundStyle(.white)
            RoomArtwork(roomID: room.id)
                .opacity(contrast == .increased ? 0.67 : 1)
                .zIndex(-1)
        }
        .background(ChirpTheme.sea)
    }
}

private struct PhoneRoomCover: View {
    let room: LobbyRoom
    var active = false
    var preview = false

    var body: some View {
        PhoneRoomBanner(room: room.configuration, active: active, fullTitle: preview) {
            if !preview && !active && !room.description.isEmpty {
                Text(verbatim: room.description)
                    .font(.footnote).lineSpacing(2)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { occupancy }.fixedSize()
                VStack(alignment: .leading, spacing: 6) { occupancy }
            }
        }
    }

    @ViewBuilder private var occupancy: some View {
        if preview {
            if room.waitingCount > 0 {
                ViewThatFits(in: .horizontal) {
                    MessageLabel(room.occupancyDetails, systemImage: "person.2.fill").fixedSize()
                    VStack(alignment: .leading, spacing: 4) {
                        MessageLabel("\(room.members.count) 人已加入", systemImage: "person.2.fill")
                        MessageLabel("\(room.waitingCount) 人候场", systemImage: "clock")
                    }
                    .accessibilityElement(children: .combine)
                }
            } else {
                MessageLabel("\(room.members.count) 人已加入", systemImage: "person.2.fill")
            }
        } else {
            PhoneRoomCount(room: room)
        }
        if room.passwordRequired && room.isDefault && !active {
            Label("需要密码", systemImage: "lock.fill")
        }
    }
}

private struct PhoneRoomCount: View {
    let room: LobbyRoom

    var body: some View {
        Label {
            Text(verbatim: "\(room.occupiedCount) / \(LobbyRoom.capacity)").monospacedDigit()
        } icon: {
            Image(systemName: "person.2.fill").imageScale(.small)
        }
        .messageAccessibilityLabel(room.occupancyLabel)
    }
}

struct PhoneRoomEmptyState: View {
    @Binding var search: String
    let hasRooms: Bool
    let isAdmin: Bool
    let manage: () -> Void
    @Environment(\.dismissSearch) private var dismissSearch

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: 15) {
                GullArtwork(pose: hasRooms ? .search : .friends, size: 148)
                Text(hasRooms ? "未找到房间" : "暂无房间")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .foregroundStyle(ChirpTheme.ink)
            }
        } description: {
            Group {
                if hasRooms { Text("试试其他房间名或成员名。") }
                else if isAdmin { Text("在「管理」中创建房间后，就可以开始通话。") }
                else { Text("管理员创建房间后，房间会自动显示在这里。") }
            }
            .font(.callout).lineSpacing(4).foregroundStyle(ChirpTheme.secondary)
                .frame(maxWidth: 330)
        } actions: {
            if hasRooms {
                Button("清除搜索") {
                    search = ""
                    dismissSearch()
                }
                .phoneAction()
            } else if isAdmin {
                Button(action: manage) { Label("创建房间", systemImage: "plus") }
                    .phoneAction(.primary)
            }
        }
    }
}

/// The whole row opens the room. Only the explicit action in its preview joins a call.
struct PhoneRoomDirectory: View {
    let rooms: [LobbyRoom]
    let activeCall: CallController?
    let search: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass

    @Environment(\.displayScale) private var displayScale

    private var activeID: String? { activeCall?.chat.admission?.roomID }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var featured: LobbyRoom? {
        guard query.isEmpty, !typeSize.isAccessibilitySize, heightClass != .compact else { return nil }
        return rooms.first { $0.id == activeID } ?? rooms.first(where: \.isDefault) ?? rooms.first
    }

    var body: some View {
        let first = featured
        let remaining = rooms.filter { $0.id != first?.id }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let first { link(first, featured: true) }
                if !remaining.isEmpty {
                    if first != nil {
                        Text("其他房间")
                            .font(.headline).foregroundStyle(ChirpTheme.ink)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.horizontal, 4).padding(.top, 8)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(remaining) { room in
                            link(room, featured: false)
                                .overlay(alignment: .top) {
                                    if room.id != remaining.first?.id && room.id != activeID {
                                        Rectangle().fill(ChirpTheme.separator)
                                            .frame(height: 1 / displayScale)
                                            .padding(.leading, typeSize.isAccessibilitySize ? 16 : 82)
                                            .padding(.trailing, 16)
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
                        }
                    }
                    .phonePanel()
                }
            }
            .frame(maxWidth: 720).padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(ChirpTheme.canvas)
    }

    private func link(_ room: LobbyRoom, featured: Bool) -> some View {
        let active = room.id == activeID
        return NavigationLink(value: room.id) {
            if active, let activeCall {
                PhoneActiveRoomRow(room: room, call: activeCall, featured: featured, query: query)
            } else {
                PhoneRoomRow(room: room, active: false, featured: featured, query: query)
            }
        }
        .buttonStyle(ChirpInteractiveCardStyle(radius: 20))
        .accessibilityElement(children: .combine)
        .accessibilityHint(active ? Text("返回通话") : Text("查看房间和成员"))
        .accessibilityIdentifier("voice-room-\(room.id)")
    }
}

private extension CallController {
    var hasSpeakingMember: Bool { members.contains { showsSpeech(for: $0) } }
}

// Only the active row needs to observe live changes in the call.
private struct PhoneActiveRoomRow: View {
    let room: LobbyRoom
    @ObservedObject var call: CallController
    let featured: Bool
    let query: String

    var body: some View {
        PhoneRoomRow(room: room, active: true, featured: featured, query: query, speaking: call.hasSpeakingMember)
    }
}

struct PhoneRoomRow: View {
    let room: LobbyRoom
    let active: Bool
    let featured: Bool
    let query: String
    var speaking = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(spacing: 0) {
            if featured {
                PhoneRoomCover(room: room, active: active)
                    .overlay(alignment: .topTrailing) {
                        if active && speaking { RoomSpeechBadge().padding(18) }
                    }
                if !active {
                    RoomOccupancyBar(room: room)
                        .padding(.horizontal, 18).padding(.top, 16)
                }
            }
            HStack(spacing: 14) {
                if !featured && !typeSize.isAccessibilitySize {
                    RoomThumbnail(room: room.configuration, active: active, size: 52, speaking: speaking)
                }
                VStack(alignment: .leading, spacing: 5) {
                    if !featured { title }
                    if active {
                        Label("返回通话", systemImage: "phone.fill")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(ChirpTheme.accent)
                    } else {
                        summary
                    }
                    if room.waitingCount > 0 || (featured && (room.isFull || room.hasPlace)) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { availability }.fixedSize()
                            VStack(alignment: .leading, spacing: 5) { availability }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold)).foregroundStyle(ChirpTheme.icon)
                    .frame(width: featured ? 30 : 12, height: 30)
                    .background(featured ? ChirpTheme.controlFill : .clear, in: .circle)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            .padding(.horizontal, featured ? 18 : 16).padding(.vertical, active && featured ? 10 : 14)
        }
        .background(active ? ChirpTheme.accentSubtle : ChirpTheme.surface)
        .clipShape(.rect(cornerRadius: 20))
        .overlay {
            if active {
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(ChirpTheme.accent, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .shadow(color: featured ? ChirpTheme.shadow.opacity(0.5) : .clear, radius: 10, y: 4)
        .contentShape(.rect(cornerRadius: 20))
    }

    @ViewBuilder private var title: some View {
        let name = Text(verbatim: room.name).font(.headline).foregroundStyle(ChirpTheme.ink)
        if typeSize.isAccessibilitySize {
            name.fixedSize(horizontal: false, vertical: true)
            count
            if room.passwordRequired { Label("需要密码", systemImage: "lock.fill") }
        } else if room.isFull {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    name.fixedSize()
                    Spacer(minLength: 0)
                    count.fixedSize()
                }
                VStack(alignment: .leading, spacing: 5) {
                    name.lineLimit(2)
                    count
                }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                name.lineLimit(2)
                Spacer(minLength: 0)
                count.fixedSize()
            }
        }
        if room.isDefault { Text("默认房间").font(.footnote.weight(.medium)).foregroundStyle(ChirpTheme.accent) }
    }

    @ViewBuilder private var count: some View {
        if active {
            ChirpStatusPill("当前", tone: ChirpTheme.success)
        } else if room.hasPlace {
            ChirpStatusPill("已为你留位", symbol: "checkmark", tone: ChirpTheme.success)
                .messageAccessibilityValue(room.occupancyLabel)
        } else if room.isFull {
            ChirpStatusPill(message: room.fullLabel, tone: ChirpTheme.warning)
                .messageAccessibilityValue(room.occupancyLabel)
        } else if room.occupiedCount > 0 {
            ChirpStatusPill(verbatim: room.occupiedCount.formatted(), symbol: "person.2.fill")
                .messageAccessibilityLabel(room.occupancyLabel)
        }
    }

    @ViewBuilder private var availability: some View {
        if featured && room.hasPlace && !active {
            ChirpStatusPill("已为你留位", symbol: "checkmark", tone: ChirpTheme.success)
        } else if featured && room.isFull && !active {
            ChirpStatusPill(message: room.fullLabel, tone: ChirpTheme.warning)
        }
        if room.waitingCount > 0 { MessageText(room.occupancyDetails).font(.footnote) }
    }

    @ViewBuilder private var summary: some View {
        let matching = query.isEmpty ? [] : room.members.filter { $0.name.localizedStandardContains(query) }
        let descriptionMatch = !query.isEmpty && room.description.localizedStandardContains(query)
        if !featured && matching.isEmpty && (descriptionMatch || (room.members.isEmpty && !room.description.isEmpty)) {
            Text(verbatim: room.description).lineLimit(descriptionMatch ? 2 : 1)
        } else if !room.members.isEmpty {
            let people = matching.isEmpty ? room.members : matching
            HStack(spacing: 10) {
                if featured {
                    AvatarStack(members: people, avatarSize: 30, limit: 3)
                }
                Text(verbatim: people.map(\.name).joined(separator: locale.language.languageCode == "zh" ? "、" : ", "))
                    .font(featured ? .footnote : .subheadline)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : featured ? 2 : 1)
            }
            .privacySensitive()
        } else if room.waitingCount == 0 {
            Text("暂无成员")
        }
    }
}

private struct PhoneRoomHeading: View {
    let room: LobbyRoom

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PhoneRoomCover(room: room, preview: true)
            VStack(alignment: .leading, spacing: 10) {
                if !room.description.isEmpty {
                    Text(verbatim: room.description).lineSpacing(3)
                        .foregroundStyle(ChirpTheme.ink).padding(.bottom, 2)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("房间容量").font(.caption.weight(.semibold)).foregroundStyle(ChirpTheme.secondary)
                        if room.isFull && room.hasPlace {
                            ChirpStatusPill("已为你留位", symbol: "checkmark", tone: ChirpTheme.success)
                        }
                        Spacer(minLength: 0)
                        Text(verbatim: "\(room.occupiedCount) / \(LobbyRoom.capacity)")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(room.isFull && !room.hasPlace ? ChirpTheme.warning.foreground : ChirpTheme.ink)
                    }
                    RoomOccupancyBar(room: room)
                }
                Label("语音和消息端到端加密", systemImage: "lock.shield.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ChirpTheme.success.foreground)
            }
            .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
        .textSelection(.enabled)
        .background(ChirpTheme.surface)
        .clipShape(.rect(cornerRadius: 20))
        .shadow(color: ChirpTheme.shadow, radius: 10, y: 4)
    }
}

struct PhoneRoomPreview: View {
    let room: LobbyRoom
    let progress: RoomJoinControls?
    private var joining: Bool { progress != nil }
    let inAnotherRoom: Bool
    let canSwitch: Bool
    let pendingElsewhere: Bool
    let maintenance: Bool
    let busy: Bool
    @Binding var failure: ClientFailure?
    let join: (String) -> Void
    @State private var password = ""
    @State private var showingPassword = false
    @FocusState private var focused: Bool
    @State private var narrow = false

    // Keep the room, the password and the first row of people together
    // while the keyboard shares the screen on a smaller phone.
    private var compact: Bool { narrow && focused }

    private var available: Bool { !maintenance && (!inAnotherRoom || canSwitch) && (joining || room.canRequestPlace) }
    private var validPassword: Bool { AdminRoomInput.validPassword(password) }
    private var canJoin: Bool { available && !busy && !joining && (!room.passwordRequired || validPassword) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 12 : 20) {
                if room.passwordRequired && focused && !joining {
                    passwordSummary
                } else {
                    PhoneRoomHeading(room: room)
                }
                if room.passwordRequired && available && !joining { passwordEntry }
                VStack(alignment: .leading, spacing: compact ? 8 : 12) {
                    Text("房间成员").font(.headline).accessibilityAddTraits(.isHeader)
                    if room.members.isEmpty {
                        VStack(spacing: 10) {
                            GullArtwork(pose: .friends)
                            Text("还没有人加入").font(.headline)
                            if available && !joining && room.waitingCount == 0 {
                                Text("你可以先加入，等朋友进来。").foregroundStyle(ChirpTheme.secondary)
                            }
                        }
                        .multilineTextAlignment(.center).padding(24).frame(maxWidth: .infinity).phonePanel()
                    } else {
                        PhoneGridLayout(columns: .adaptive(minimum: 156, limit: 3), spacing: 12) {
                            ForEach(room.members) { member in
                                HStack(spacing: 10) {
                                    ProfileAvatar(name: member.name, account: member.account, size: compact ? 32 : 38)
                                    Text(verbatim: member.name).font(.body.weight(.medium))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(compact ? 8 : 14)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .phonePanel(radius: 16)
                            }
                        }
                        .privacySensitive()
                    }
                }
            }
            .foregroundStyle(ChirpTheme.ink)
            .frame(maxWidth: 600, alignment: .leading)
            .padding(.horizontal, 20).padding(.vertical, compact ? 8 : 20)
            .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 400 } action: { narrow = $0 }
        .scrollDismissesKeyboard(.interactively)
        .background(ChirpTheme.canvas)
        .navigationTitle("房间详情").navigationBarTitleDisplayMode(.inline)
        .toolbar(inAnotherRoom ? .automatic : .hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let failure {
                    let denied = room.passwordRequired && failure.code == ClientErrorCode.denied.rawValue
                    PhoneFailureTray(failure: failure, explanation: denied ? "无法加入。请检查房间密码，或联系管理员确认加入权限。" : nil) {
                        self.failure = nil
                    }
                }
                joinAction.phoneFooter()
            }
        }
        .onChange(of: room.passwordRequired) { clearPassword() }
        .onChange(of: room.name) { clearPassword() }
        .onChange(of: available) { if !available { clearPassword() } }
    }

    private func clearPassword() {
        focused = false
        showingPassword = false
        password = ""
        failure = nil
    }

    @ViewBuilder private var joinAction: some View {
        if let progress {
            progress
        } else if maintenance {
            joinNotice("维护中，暂停加入房间。", symbol: "wrench.and.screwdriver")
        } else if pendingElsewhere {
            joinNotice("正在申请加入其他房间。请等待结果，或返回进度页取消申请。", symbol: "hourglass")
        } else if inAnotherRoom && !canSwitch {
            joinNotice("请先退出当前房间或取消入房申请。", symbol: "phone.fill")
        } else if !available {
            joinNotice("房间已满，有空位后即可加入。", symbol: "person.2.fill")
        } else {
            VStack(spacing: 10) {
                Label("加入后默认开启麦克风", systemImage: "mic.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ChirpTheme.secondary)
                    .accessibilityIdentifier("room-entry-microphone")
                Button(action: submit) {
                    if canSwitch { Label("切换到此房间", systemImage: "arrow.left.arrow.right") }
                    else { Label("加入房间", systemImage: "phone.fill") }
                }
                .chirpPrimaryAction().disabled(!canJoin)
                .accessibilityIdentifier("room-join")
                .accessibilityValue(Text(verbatim: room.name))
                .accessibilityHint("加入后默认开启麦克风")
            }
        }
    }

    private func joinNotice(_ message: LocalizedStringKey, symbol: String) -> some View {
        Label(message, systemImage: symbol)
            .font(.callout.weight(.medium))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .chirpNotice(ChirpTheme.warning, radius: 16)
    }

    private var passwordSummary: some View {
        HStack(spacing: compact ? 8 : 14) {
            RoomThumbnail(room: room.configuration, active: false, size: compact ? 44 : 56, speaking: false)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: room.name).font(.headline).lineLimit(2)
                ViewThatFits(in: .horizontal) {
                    Label("语音和消息端到端加密", systemImage: "lock.shield.fill").fixedSize()
                    Label("端到端加密", systemImage: "lock.shield.fill")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(ChirpTheme.success.foreground)
                .font(.footnote.weight(.medium))
            }
            Spacer(minLength: 0)
            if room.isFull && room.hasPlace {
                ChirpStatusPill("已为你留位", symbol: "checkmark", tone: ChirpTheme.success)
            } else {
                PhoneRoomCount(room: room).font(.footnote.weight(.semibold))
                    .foregroundStyle(ChirpTheme.secondary).fixedSize()
            }
        }
        .padding(compact ? 10 : 14).phonePanel()
    }

    private var passwordEntry: some View {
        let showMinimum = focused && !password.isEmpty && password.unicodeScalars.count < 8
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("房间密码").font(.headline)
                if showMinimum {
                    Text("至少输入 8 位")
                        .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                        .accessibilityIdentifier("room-password-hint")
                }
            }
            PhonePasswordInput(title: "房间密码", hint: "输入 8 至 128 位密码", identifier: "room-password",
                               text: $password, revealed: $showingPassword, focus: $focused, field: true,
                               invalid: failure?.code == ClientErrorCode.denied.rawValue ||
                                   (!password.isEmpty && !validPassword && !focused))
                .submitLabel(validPassword ? .join : .done)
                .onSubmit {
                    if validPassword { submit() }
                    else {
                        showingPassword = false
                        focused = false
                    }
                }
                .onChange(of: password) { failure = nil }
                .disabled(busy)
            if !password.isEmpty && !validPassword && !showMinimum {
                Text("请使用 8 至 128 位密码，避免换行和控制字符。部分表情和组合字符会占多位。")
                    .font(.footnote)
                    .foregroundStyle(focused ? ChirpTheme.secondary : ChirpTheme.danger.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("room-password-hint")
            }
        }
    }

    private func submit() {
        guard canJoin else { return }
        showingPassword = false
        focused = false
        join(room.passwordRequired ? password : "")
    }
}
#endif
