import SwiftUI

#if os(macOS)
enum MacRoomDirectory {
    // Only surface identifiers where names alone cannot distinguish rooms.
    static func duplicateNames(in rooms: [RoomConfiguration]) -> Set<String> {
        var seen = Set<String>(), repeated = Set<String>()
        for room in rooms where !seen.insert(room.name).inserted { repeated.insert(room.name) }
        return repeated
    }

    /// Put the matching text first, even when the roster is wider than the sidebar.
    static func match(in room: LobbyRoom, query: String) -> String? {
        guard !query.isEmpty, !room.name.localizedStandardContains(query) else { return nil }
        if let member = room.members.first(where: { $0.name.localizedStandardContains(query) }) {
            return member.name
        }
        return room.description.localizedStandardContains(query) ? room.description : nil
    }
}

struct RoomOccupancy: View {
    let room: LobbyRoom

    var body: some View {
        if room.occupiedCount > 0 {
            MessageLabel(room.waitingCount > 0 ? room.occupancyDetails : "\(room.members.count) 人已加入",
                         systemImage: "person.2")
                .font(.body.weight(.medium)).monospacedDigit()
        }
    }
}

struct ActiveRoomSidebarRow: View {
    let room: LobbyRoom
    @ObservedObject var call: CallController
    var distinguishByID = false
    var match: String?

    var body: some View {
        RoomSidebarRow(room: room, active: true, distinguishByID: distinguishByID, match: match, unreadCount: call.chat.unreadCount,
                       memberCount: call.members.count, speaking: call.members.contains { call.showsSpeech(for: $0) })
    }
}

struct RoomSidebarRow: View {
    let room: LobbyRoom
    let active: Bool
    var admitted = false
    var distinguishByID = false
    var match: String?
    var unreadCount = 0
    var memberCount = 0
    var speaking = false
    @Environment(\.locale) private var locale

    private var names: String {
        room.members.map(\.name).joined(separator: locale.language.languageCode == "zh" ? "、" : ", ")
    }

    @ViewBuilder private var subtitle: some View {
        if distinguishByID {
            Text(verbatim: room.id).fontDesign(.monospaced).truncationMode(.middle)
        } else if let match {
            Text(verbatim: match).privacySensitive().help(Text(verbatim: match))
        } else if active || admitted {
            let count = active ? memberCount : room.members.count
            HStack(spacing: 5) {
                Image(systemName: "person.2")
                Text(verbatim: count.formatted()).monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("成员 · \(count)")
        } else if room.occupiedCount == 0 {
            if room.description.isEmpty { Text("暂无成员") }
            else { Text(verbatim: room.description) }
        } else if room.waitingCount > 0 {
            MessageText("\(room.waitingCount) 人候场")
        } else {
            Text(verbatim: names).privacySensitive()
        }
    }

    @ViewBuilder private var status: some View {
        if active {
            if unreadCount > 0 {
                ChirpStatusPill(verbatim: "\(unreadCount)", symbol: "bubble.left.fill", tone: ChirpTheme.info)
                    .messageAccessibilityLabel("\(unreadCount) 条新消息").fixedSize()
            } else {
                ChirpStatusPill("当前", tone: ChirpTheme.success)
            }
        } else if admitted {
            ChirpStatusPill("已加入", tone: ChirpTheme.success).fixedSize()
        } else if room.hasPlace {
            ChirpStatusPill("为你留位", tone: ChirpTheme.success).fixedSize()
        } else if !room.canRequestPlace {
            ChirpStatusPill(message: room.fullLabel, tone: ChirpTheme.warning).fixedSize()
        }
    }

    var body: some View {
        Label {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: room.name).font(.body.weight(.medium))
                    HStack(spacing: 4) {
                        subtitle.font(.callout).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        status.fixedSize()
                    }
                }
                .lineLimit(1)
                if !active && !admitted && !room.hasPlace && room.canRequestPlace && room.occupiedCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "person.2").font(.caption2)
                        Text(verbatim: room.occupiedCount.formatted())
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    .fixedSize().foregroundStyle(ChirpTheme.selectedForeground)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(ChirpTheme.accentSubtle, in: .capsule)
                    .accessibilityElement(children: .ignore)
                    .messageAccessibilityLabel(room.occupancyLabel)
                }
            }.frame(minHeight: 46)
        } icon: {
            RoomThumbnail(room: room.configuration, active: active, size: 36, speaking: speaking)
        }
        .labelStyle(MacSidebarLabel(iconWidth: 36))
        .help(Text(verbatim: room.name + (distinguishByID ? "\n" + room.id : "")
                   + (active || names.isEmpty ? "" : "\n" + names)))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("voice-room-\(room.id)")
    }
}

#endif

/// Give long names and descriptions the full width instead of squeezing them
/// next to the illustration. Measure the actual localized text at this width.
struct RoomHeadingLayout: Layout {
    #if os(iOS)
    var allowsArtwork = true
    #endif

    private func widths(_ width: CGFloat, text: LayoutSubview) -> (text: CGFloat, art: CGFloat) {
        let column = width * 0.61
        #if os(iOS)
        guard allowsArtwork, width >= 268 else { return (width, 0) }
        guard text.sizeThatFits(.init(width: column, height: nil)).height <= 208 else { return (width, 0) }
        #else
        guard text.sizeThatFits(.init(width: column, height: nil)).height <= 280 else { return (width, 0) }
        #endif
        return (column, width)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? 600, 820)
        let columns = widths(width, text: subviews[0])
        let text = subviews[0].sizeThatFits(.init(width: columns.text, height: nil))
        return CGSize(width: width, height: max(text.height, columns.art == 0 ? 0 : min(208, width * 0.32)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = widths(bounds.width, text: subviews[0])
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: .init(width: columns.text, height: nil))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing,
                          proposal: .init(width: columns.art, height: bounds.height))
    }
}

#if os(macOS)
struct RoomOverview: View {
    let room: LobbyRoom
    let progress: RoomJoinControls?
    let inAnotherRoom: Bool
    let canSwitch: Bool
    let maintenance: Bool
    let busy: Bool
    let activeTitle: String
    var outsideResults = false
    let returnToCall: () -> Void
    let join: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 0) {
                    roomBanner
                    joinActions
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(ChirpTheme.secondary)
                        .padding(.horizontal, 20).padding(.vertical, 16)
                }
                .background(ChirpTheme.surface)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
                .shadow(color: ChirpTheme.shadow.opacity(0.46), radius: 10, y: 4)
                directory
            }
            .frame(maxWidth: 820).padding(24).frame(maxWidth: .infinity)
        }
    }

    private var roomBanner: some View {
        RoomHeadingLayout {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    if room.passwordRequired {
                        ChirpCoverBadge("需要密码", symbol: "lock.fill")
                    } else {
                        ChirpCoverBadge(room.isDefault ? "默认房间" : "语音房间",
                                        symbol: room.isDefault ? "house.fill" : "waveform")
                    }
                    if outsideResults { ChirpCoverBadge("此前选择", symbol: "clock.arrow.circlepath") }
                }
                Text(verbatim: room.name)
                    .font(.system(size: room.name.count > 14 ? 25 : 29, weight: .semibold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                if !room.description.isEmpty {
                    Text(verbatim: room.description).font(.body).lineSpacing(3)
                }
                RoomOccupancy(room: room)
            }
            .foregroundStyle(.white).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(24)
            RoomArtwork(roomID: room.id)
                .zIndex(-1)
        }
        .background(ChirpTheme.sea)
    }

    @ViewBuilder private var joinActions: some View {
        VStack(alignment: .leading, spacing: 14) {
            if progress == nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("房间容量").font(.caption.weight(.semibold)).foregroundStyle(ChirpTheme.secondary)
                        if room.hasPlace {
                            ChirpStatusPill("已为你留位", symbol: "checkmark", tone: ChirpTheme.success)
                        }
                        Spacer(minLength: 0)
                        Text(verbatim: "\(room.occupiedCount) / \(LobbyRoom.capacity)")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(room.canRequestPlace ? ChirpTheme.ink : ChirpTheme.warning.foreground)
                            .messageAccessibilityLabel(room.occupancyLabel)
                    }
                    RoomOccupancyBar(room: room)
                }
            }
            if let progress {
                progress
            } else if maintenance {
                Label("维护中，暂停加入房间。", systemImage: "wrench.and.screwdriver")
            } else if inAnotherRoom && !canSwitch {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        MessageLabel("正在申请加入「\(activeTitle)」", systemImage: "clock").font(.headline)
                        Text("请先等候，或返回入房进度取消申请。")
                            .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("返回入房进度", action: returnToCall).macSecondaryAction().fixedSize()
                }
            } else if !room.canRequestPlace {
                Label("房间已满，有空位后即可加入。", systemImage: "person.2.fill")
                    .foregroundStyle(ChirpTheme.warning.foreground)
            } else {
                HStack(spacing: 14) {
                    joinHint
                    Spacer(minLength: 0)
                    joinButton
                }
            }
        }
    }

    private var joinHint: some View {
        Label("接通后默认开麦，候场时不会采集声音。", systemImage: "mic")
            .font(.body).foregroundStyle(ChirpTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var joinButton: some View {
        Button(action: join) {
            Group {
                if room.passwordRequired { Label("输入房间密码", systemImage: "lock") }
                else if canSwitch { Label("切换到此房间", systemImage: "arrow.left.arrow.right") }
                else if outsideResults {
                    MessageLabel("加入「\(room.name)」", systemImage: "phone.fill")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 230)
                        .help(Text(verbatim: room.name))
                } else {
                    Label("加入房间", systemImage: "phone.fill")
                }
            }
            .frame(minWidth: 108, minHeight: 24)
        }
        .chirpPrimaryAction().controlSize(.large)
        .disabled(busy)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("room-join")
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(room.waitingCount > 0 ? "已加入成员" : "房间成员")
                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if room.members.isEmpty {
                VStack(spacing: 10) {
                    GullArtwork(pose: .friends, size: 108)
                    Text("还没有人加入").font(.headline)
                    if !maintenance && !inAnotherRoom && progress == nil && room.waitingCount == 0 {
                        Text("你可以先加入，等朋友进来。").foregroundStyle(ChirpTheme.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 164), spacing: 12, alignment: .top)], spacing: 12) {
                    ForEach(room.members) { member in
                        HStack(spacing: 12) {
                            ProfileAvatar(name: member.name, account: member.account, size: 40)
                            Text(verbatim: member.name).font(.body.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .macPanel()
                    }
                }.privacySensitive()
            }
        }.foregroundStyle(ChirpTheme.ink)
    }
}

struct RoomPasswordView: View {
    let room: LobbyRoom
    let busy: Bool
    let canSwitch: Bool
    let maintenance: Bool
    @Binding var failure: ClientFailure?
    let progress: RoomJoinControls?
    let join: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var revealed = false
    @FocusState private var focused: Bool

    private var valid: Bool { AdminRoomInput.validPassword(password) }
    private var denied: Bool { failure?.code == ClientErrorCode.denied.rawValue }
    private var canJoin: Bool { valid && !busy && progress == nil && !maintenance && room.canRequestPlace }

    private func submit() {
        guard canJoin else { return }
        revealed = false
        focused = false
        join(password)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    RoomArtwork(roomID: room.id, thumbnail: true)
                        .frame(width: 48, height: 48).clipShape(.rect(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 5) {
                        Label("需要密码", systemImage: "lock.fill")
                            .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                        Text(verbatim: room.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 0)
                    if room.hasPlace {
                        ChirpStatusPill("已为你留位", symbol: "checkmark", tone: ChirpTheme.success).fixedSize()
                    }
                }
                if progress == nil {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("房间密码").fontWeight(.medium)
                            Spacer()
                            if !password.isEmpty && password.unicodeScalars.count < 8 {
                                Text("至少输入 8 位").foregroundStyle(ChirpTheme.warning.foreground)
                            }
                        }
                        MacPasswordInput(title: "房间密码", hint: "输入 8 至 128 位密码", text: $password, revealed: $revealed)
                            .chirpInput(isFocused: focused, invalid: denied || (password.unicodeScalars.count >= 8 && !valid)) { focused = true }
                            .focused($focused).disabled(busy || maintenance || !room.canRequestPlace)
                            .submitLabel(.join).onSubmit(submit)
                            .accessibilityIdentifier("room-password")
                            .onChange(of: password) { failure = nil }
                        if !valid && password.unicodeScalars.count >= 8 {
                            Text("请使用 8 至 128 位密码，避免换行和控制字符。部分表情和组合字符会占多位。")
                                .foregroundStyle(ChirpTheme.warning.foreground)
                        }
                    }
                    if let failure {
                        if denied {
                            ChirpFailureNotice(failure, explanation: "无法加入。请检查房间密码，或联系管理员确认加入权限。")
                                .onAppear { focused = true }
                        } else {
                            ChirpFailureNotice(failure)
                        }
                    }
                    if maintenance {
                        Label("维护中，暂停加入房间。", systemImage: "wrench.and.screwdriver")
                            .foregroundStyle(ChirpTheme.warning.foreground)
                    } else if !room.canRequestPlace {
                        Text("房间已满，有空位后即可加入。").foregroundStyle(ChirpTheme.warning.foreground)
                    } else {
                        Label("接通后默认开麦，候场时不会采集声音。", systemImage: "mic")
                            .foregroundStyle(ChirpTheme.secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            Group {
                if let progress { progress }
                else {
                    LoginActions {
                        Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                        joinButton
                    }
                }
            }.macSheetFooter()
        }
        .foregroundStyle(ChirpTheme.ink)
        .frame(width: 488)
        .background(ChirpTheme.canvas)
        .macFittedSheet()
        .withPresentationPreferences()
        .interactiveDismissDisabled(busy || progress != nil)
        .onChange(of: progress == nil, initial: true) { _, editing in focused = editing }
    }

    private var joinButton: some View {
        Button(action: submit) {
            if canSwitch { Label("切换到此房间", systemImage: "arrow.left.arrow.right") }
            else { Label("加入房间", systemImage: "phone.fill") }
        }
        .chirpPrimaryAction().controlSize(.large)
        .disabled(!canJoin)
        .accessibilityIdentifier("room-join")
    }
}

struct MacCallReturnButton: View {
    let title: String
    let status: CallShortcutStatus
    var unreadCount = 0
    var joining = false
    let action: () -> Void

    private var isAttention: Bool {
        if case .attention = status { return true }
        return false
    }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(verbatim: title).lineLimit(1)
                        .font(.body.weight(.semibold)).foregroundStyle(ChirpTheme.ink)
                    Spacer(minLength: 0)
                    MessageLabel(joining ? "入房进度" : "返回通话", systemImage: "arrow.uturn.backward")
                        .font(.callout.weight(.semibold)).foregroundStyle(ChirpTheme.link)
                        .labelStyle(.titleAndIcon).fixedSize()
                }
                HStack(spacing: 8) {
                    heading
                        .font(.callout).multilineTextAlignment(.leading)
                        .foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if unreadCount > 0 {
                        Text(verbatim: "\(unreadCount)").monospacedDigit().bold().font(.caption)
                            .foregroundStyle(ChirpTheme.onAccent)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(ChirpTheme.accent, in: .capsule).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
        }
        .buttonStyle(MacCardButtonStyle(surface: isAttention ? .notice(ChirpTheme.warning) : .callShortcut))
        .messageHelp(joining ? "返回入房进度" : "返回通话")
        .messageAccessibilityLabel(joining ? "返回入房进度" : "返回通话")
        .messageAccessibilityValue(unreadCount > 0
            ? "\(title)，\(status.message)，\(unreadCount) 条新消息" : "\(title)，\(status.message)")
        .accessibilityIdentifier("return-to-call")
        .privacySensitive()
    }

    @ViewBuilder private var heading: some View {
        switch status {
        case .connected(let muted):
            MessageLabel(status.message, systemImage: muted ? "mic.slash.fill" : "mic.fill")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(muted ? ChirpTheme.secondary : ChirpTheme.success.foreground)
        case .connecting(let message):
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                MessageText(message)
            }
        case .attention(let message):
            MessageLabel(message, systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon).foregroundStyle(ChirpTheme.warning.foreground)
        }
    }
}
#endif

enum CallShortcutStatus {
    case connecting(LocalizedMessage)
    case attention(LocalizedMessage)
    case connected(muted: Bool)

    var message: LocalizedMessage {
        switch self {
        case .connecting(let message), .attention(let message): message
        case .connected(let muted): muted ? "麦克风已静音" : "麦克风已开启"
        }
    }
}

struct ReturnToCall: View {
    @ObservedObject var call: CallController
    let app: ApplicationSession
    let title: String
    let action: () -> Void

    private var callStatus: CallShortcutStatus {
        if call.entry.screen == .connecting { return .connecting("已加入，正在连接语音") }
        #if os(macOS)
        if call.entry.screen == .negotiating && call.ownRequest?.status == .queued { return .connecting("正在排队加入…") }
        #endif
        if call.entry.screen == .negotiating { return .connecting(RoomJoinControls.negotiatingTitle) }
        if !call.isMuted && !call.isConnected { return .attention("麦克风已开启，正在等待语音恢复") }
        if !call.isMuted && !call.listening { return .attention("已暂停收听，麦克风仍开启。") }
        if let interruption = call.audioInterruption {
            return call.canResumeAudio ? .attention(interruption.status) : .connecting(interruption.status)
        }
        if app.pairing?.request != nil { return .attention("继续核验") }
        if !call.verificationOptions(in: app).incoming.isEmpty { return .attention("收到核验邀请") }
        if [.limited, .pending, .unsafe].contains(call.security.level) { return .attention(call.security.title) }
        if call.openingOnEntry { return .connecting("正在准备开麦") }
        if !call.isConnected { return .connecting(call.status) }
        return .connected(muted: call.isMuted)
    }

    #if os(macOS)
    var body: some View {
        MacCallReturnButton(title: title, status: callStatus, unreadCount: call.chat.unreadCount,
                            joining: call.entry.screen != .call, action: action)
    }
    #else
    var body: some View {
        PhoneRoomShortcut(title: title, state: callStatus, unreadCount: call.chat.unreadCount,
                          joining: call.entry.screen != .call, action: action)
    }
    #endif
}

#if os(iOS)
struct PhoneRoomShortcut: View {
    let title: String
    let state: CallShortcutStatus
    var unreadCount = 0
    var joining = true
    let action: () -> Void

    private func indicator(for status: CallShortcutStatus) -> (symbol: String, ink: Color, fill: Color) {
        switch status {
        case .attention:
            ("exclamationmark.triangle.fill", ChirpTheme.warning.foreground, ChirpTheme.warning.background)
        case .connecting:
            ("waveform", ChirpTheme.accent, ChirpTheme.accentSubtle)
        case .connected(let muted):
            muted ? ("mic.slash.fill", ChirpTheme.secondary, ChirpTheme.controlFill)
                  : ("mic.fill", ChirpTheme.success.foreground, ChirpTheme.success.background)
        }
    }

    var body: some View {
        let status = state.message
        let badge = indicator(for: state)
        return Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: badge.symbol)
                    .font(.subheadline.weight(.medium)).foregroundStyle(badge.ink)
                    .frame(width: 32, height: 32).background(badge.fill, in: .circle)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(ChirpTheme.ink).lineLimit(1)
                    MessageText(status).font(.caption).foregroundStyle(badge.ink).lineLimit(1)
                }
                Spacer(minLength: 0)
                if unreadCount > 0 {
                    Text(verbatim: "\(unreadCount)").font(.caption.bold().monospacedDigit())
                        .foregroundStyle(ChirpTheme.onAccent).padding(.horizontal, 7).frame(minHeight: 22)
                        .background(ChirpTheme.accent, in: .capsule).fixedSize()
                }
                if !joining {
                    ViewThatFits(in: .horizontal) {
                        Label("返回通话", systemImage: "chevron.up")
                            .labelStyle(.titleAndIcon).fixedSize()
                        Image(systemName: "chevron.up").frame(width: 24)
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ChirpTheme.accent)
                } else {
                    Image(systemName: "chevron.up").font(.subheadline.bold())
                        .foregroundStyle(ChirpTheme.accent).frame(width: 24)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(ChirpTheme.raised.opacity(joining ? 0 : 0.78), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .messageAccessibilityLabel(joining ? "返回入房进度" : "返回通话")
        .messageHelp(joining ? "返回入房进度" : "返回通话")
        .messageAccessibilityValue(unreadCount > 0
            ? "\(title)，\(status)，\(unreadCount) 条新消息" : "\(title)，\(status)")
        .accessibilityIdentifier(joining ? "return-to-join" : "return-to-call")
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityShowsLargeContentViewer {
            VStack {
                Text(verbatim: title)
                MessageText(status)
                if unreadCount > 0 { MessageText("\(unreadCount) 条新消息") }
            }
        }
    }
}
#endif
