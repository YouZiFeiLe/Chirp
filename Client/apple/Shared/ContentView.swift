import SwiftUI

struct ContentView: View {
    @Bindable var app: ApplicationSession
    @Environment(\.scenePhase) private var phase
    #if os(macOS)
    @ObservedObject var audio: CallAudioController
    #else
    @StateObject private var audio = CallAudioController(hardware: LiveKitAudioHardware())
    #endif
    private var monitorLoginTime: Bool {
        phase == .active && (!app.signedIn || app.pairing?.isDevicePairing == true)
    }
    #if os(iOS)
    // Retain navigation across a validated recovery, never across sign-out.
    @State private var selection = PhoneDestination.rooms
    @State private var roomPath: [String] = []
    @State private var search = ""
    #endif

    #if os(iOS)
    private var welcomeStatus: LocalizedStringKey {
        if app.checkingOnWake { return "正在检查登录状态…" }
        if app.reconnecting { return "正在恢复连接…" }
        return app.savedLogin == nil ? "正在连接服务器…" : "正在自动登录…"
    }
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            ZStack {
                if app.signedIn {
                    SignedInView(app: app, audio: audio, search: $search, selection: $selection, roomPath: $roomPath)
                        .allowsHitTesting(!app.checkingOnWake)
                        .accessibilityHidden(app.checkingOnWake)
                } else if !app.reconnecting && !app.resumingLaunch {
                    LoginView(app: app).sessionNotice(app)
                        // A receipt can arrive behind the Face ID sheet. Keep the covered
                        // content out of accessibility navigation until the scene returns.
                        .accessibilityHidden(phase != .active)
                }
                if app.checkingOnWake || app.reconnecting || app.resumingLaunch {
                    PhoneWelcomeView(status: welcomeStatus) { app.signInManually() }
                }
            }
            .onChange(of: app.signedIn || app.reconnecting) { _, hasSession in
                if !hasSession { selection = .rooms; roomPath = []; search = "" }
            }
            #else
            if app.signedIn {
                SignedInView(app: app, audio: audio)
            } else {
                LoginView(app: app)
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: MacWorkspace.minimum.width, minHeight: MacWorkspace.minimum.height)
        .macWindowSurface()
        #endif
        .accountDeletionFeedback(app)
        .environment(app)
        .background(ChirpTheme.canvas)
        #if os(iOS)
        .alert("核验邀请", isPresented: Binding(get: { app.busyInvitation != nil }, set: {
            if !$0 { app.busyInvitation = nil }
        }), presenting: app.busyInvitation) { conflict in
            if let existing = conflict.continuation {
                Button("接受邀请") { app.verify(existing) }
            } else {
                Button("重新邀请") { app.verify(conflict.original) }
            }
            Button("返回", role: .cancel) {}
        } message: { conflict in
            if let existing = conflict.continuation, let id = existing.invitationID {
                let pin = existing.pin
                Text("对方也发来了邀请。接受后，请通过独立渠道核对三组安全码。\n设备指纹 \(String(pin.fingerprint.hexString.prefix(12)))\n邀请编号 \(String(id.hexString.prefix(12)))")
            } else if conflict.matches.isEmpty {
                Text("对方正忙，没有找到匹配的邀请。请稍后重试。")
            } else {
                Text("有多份匹配的邀请。请返回核对邀请编号，或稍后重试。")
            }
        }
        #endif
        .sheet(isPresented: Binding(get: { app.showingPairing }, set: {
            if !$0 && !app.pairingCollapsed { app.stopPairing() }
        })) {
            if let pairing = app.pairing { SASVerificationView(app: app, pairing: pairing).chirpSheet() }
        }
        .task {
            ClientLog.shared.startRetention()
        }
        .task(id: phase) {
            if phase == .active { app.resumeOnLaunch() }
        }
        .task(id: monitorLoginTime) {
            if monitorLoginTime { await app.networkClock.monitor() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AttachmentCache.didClear)) { _ in
            app.call?.attachments.cacheWasCleared()
        }
        #if os(iOS)
        // A socket can fail during the switch animation, several seconds
        // before SwiftUI renders a background scene.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            app.becameInactive()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            app.enteredBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            ClientLog.shared.maintain()
            app.checkOnWake()
        }
        #else
        .onChange(of: phase) { _, p in
            if p == .active {
                ClientLog.shared.maintain()
                app.checkOnWake()
            }
        }
        #endif
        .onOpenURL { url in
            // Only the disconnected link form may accept a URL. Never discard an in-progress
            // registration, recovery or connected identity in response to an external link.
            guard (try? ServerConnection(invite: url.absoluteString)) != nil, !app.signedIn,
                  !app.reconnecting, app.pairing == nil, app.draft == nil else { return }
            if app.resumingLaunch { app.signInManually() }
            guard app.api == nil, !app.busy else { return }
            app.failure = nil
            app.invite = url.absoluteString
        }
    }
}

#if os(iOS)
private enum PhoneDestination: Hashable { case rooms, friends, account, admin }

/// Static artwork shared by launch and the app switcher. No session, timers
/// or sign-in controls are attached to the privacy cover.
struct PhoneWelcomeArtwork: View {
    let locked: Bool

    var body: some View {
        VStack(spacing: 16) {
            Image(.chirpWelcomeMark)
                .resizable().interpolation(.high).scaledToFit()
                .frame(width: 76, height: 76)
                .background(ChirpTheme.markBackground)
                .clipShape(.rect(cornerRadius: 22))
                .overlay(alignment: .bottomTrailing) {
                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ChirpTheme.onAccent)
                            .frame(width: 30, height: 30)
                            .background(ChirpTheme.accent.gradient, in: .circle)
                            .padding(3)
                            .background(ChirpTheme.canvas, in: .circle)
                            .offset(x: 7, y: 6)
                    }
                }
                .accessibilityHidden(true)
            Text("Chirp")
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .tracking(-1)
                .foregroundStyle(ChirpTheme.ink)
                .accessibilityLabel("正在打开 Chirp")
                .accessibilityIdentifier("phone-welcome")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(colors: [ChirpTheme.hero, ChirpTheme.canvas, ChirpTheme.canvas],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .accessibilityHidden(locked)
    }
}

struct PhoneWelcomeView: View {
    var status: LocalizedStringKey = "正在恢复连接…"
    let signInManually: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var showOptions = false

    var body: some View {
        PhoneWelcomeArtwork(locked: false)
            .overlay(alignment: .bottom) {
                if showOptions && phase == .active {
                    VStack(spacing: 18) {
                        HStack(spacing: 10) {
                            ProgressView().tint(ChirpTheme.accent).accessibilityHidden(true)
                            Text(status).font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                        }
                        Button("手动登录", action: signInManually)
                            .buttonStyle(.glass)
                            .controlSize(.large)
                            .accessibilityIdentifier("manual-sign-in")
                    }.padding(.bottom, 20)
                }
            }
            .task(id: phase) {
                // Count only time the user spends looking at the welcome screen.
                showOptions = false
                guard phase == .active else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                showOptions = true
            }
    }
}

#Preview("Welcome") { PhoneWelcomeView {} }
#Preview("App switcher") { PhoneWelcomeArtwork(locked: true) }
#Preview("App switcher · Dark") { PhoneWelcomeArtwork(locked: true).preferredColorScheme(.dark) }
#endif

#if os(iOS)
// Keep feedback inside the selected tab so it never covers the tab bar or the call shortcut.
extension View {
    func sessionNotice(_ app: ApplicationSession, visible: Bool = true) -> some View {
        // Keep a maintenance banner outside the navigation bar's drawing
        // area. A top inset on the entire stack can cover the Back button.
        VStack(spacing: 0) {
            if visible, let deadline = app.maintenance?.deadline {
                MaintenanceNotice(deadline: deadline)
            }
            self
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if visible, let failure = app.bannerFailure, !app.showingPairing {
                let denied = !app.signedIn && !app.reconnecting && app.api == nil &&
                    failure.code == ClientErrorCode.denied.rawValue
                PhoneFailureTray(failure: failure, explanation: denied ? "请求被拒绝，请联系管理员确认访问权限。" : nil) {
                    app.failure = nil
                }
            }
        }
    }
}
#else
struct MacSessionNotices: View {
    let app: ApplicationSession

    var body: some View {
        let deadline = app.maintenance?.deadline
        let failure = app.showingPairing ? nil : app.bannerFailure
        if deadline != nil || failure != nil {
            let messages = VStack(spacing: 8) {
                if let deadline { MaintenanceNotice(deadline: deadline) }
                if let failure {
                    let denied = !app.signedIn && !app.reconnecting && app.api == nil &&
                        failure.code == ClientErrorCode.denied.rawValue
                    ChirpFailureNotice(failure, explanation: denied ? "请求被拒绝，请联系管理员确认访问权限。" : nil) {
                        app.failure = nil
                    }
                }
            }
            if app.signedIn {
                MacInlineNotice { messages }
            } else {
                messages
            }
        }
    }
}
#endif

struct MaintenanceNotice: View {
    let deadline: Date
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingDetails = false
    #endif

    var body: some View {
        #if os(iOS)
        if heightClass == .compact || typeSize.isAccessibilitySize {
            Button { showingDetails = true } label: {
                Label("维护进行中", systemImage: "wrench.and.screwdriver")
                    .font(.callout.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(ChirpTheme.warning.foreground)
            .background(ChirpTheme.warning.background)
            .accessibilityHint("查看维护时间和受限操作")
            .accessibilityIdentifier("maintenance-notice")
            .alert("维护进行中", isPresented: $showingDetails) {
                Button("完成") {}
            } message: {
                if Date.now < deadline {
                    Text("维护中，暂停新入房和发送新附件。计划结束时间 \(deadline, format: .dateTime.month().day().hour().minute())")
                } else {
                    Text("维护中，暂停新入房和发送新附件。已到计划结束时间，等待管理员结束维护。")
                }
            }
        } else { details }
        #else
        details
        #endif
    }

    private var details: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: 3) {
                Label("维护中，暂停新入房和发送新附件。", systemImage: "wrench.and.screwdriver")
                    .fontWeight(.semibold)
                if context.date < deadline {
                    Text("计划结束时间 \(deadline, format: .dateTime.month().day().hour().minute())")
                } else {
                    Text("已到计划结束时间，等待管理员结束维护。")
                }
            }
            .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            .chirpNotice(ChirpTheme.warning)
            #else
            .background(ChirpTheme.warning.background)
            #endif
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("maintenance-notice")
        }
    }
}

#if os(macOS)
extension RoomSwitchRequest: Identifiable {
    var id: String { target.id }
}

private struct RoomSwitchConfirmation: ViewModifier {
    @Environment(ApplicationSession.self) private var app
    @Binding var request: RoomSwitchRequest?
    let confirm: (RoomSwitchRequest) -> Void

    func body(content: Content) -> some View {
        content.sheet(item: $request) { choice in
            let source = app.rooms.first { $0.id == choice.source.roomID }
            let disambiguate = source?.name == choice.target.name
            MacDecisionSheet(title: "切换房间？", symbol: "arrow.left.arrow.right", tone: ChirpTheme.info) {
                VStack(spacing: 12) {
                    row("即将离开", id: choice.source.roomID, name: source?.name, showID: disambiguate)
                    Divider().padding(.leading, 50)
                    row("申请加入", id: choice.target.id, name: choice.target.name, showID: disambiguate)
                }
                .padding(14).macPanel()
                Label("加入后默认开启麦克风", systemImage: "mic.fill")
                    .font(.body.weight(.semibold)).foregroundStyle(ChirpTheme.teal.ink)
                VStack(alignment: .leading, spacing: 8) {
                    Text("离开会清空本房聊天和草稿，并停止附件传输。即使取消申请，返回原房也需重新加入。")
                    Text("目标房间满员、密码更改或服务器维护时，可能无法加入。")
                        .foregroundStyle(ChirpTheme.secondary)
                }.lineSpacing(3)
            } action: {
                Button("离开并申请加入", role: .destructive) {
                    guard let current = request,
                          current.source == choice.source, current.target == choice.target else { return }
                    request = nil
                    confirm(current)
                }
                .macAction(.danger)
                .accessibilityIdentifier("confirm-room-switch")
            }
        }
    }

    private func row(_ title: LocalizedStringKey, id: String, name: String?, showID: Bool) -> some View {
        HStack(spacing: 12) {
            RoomArtwork(roomID: id, thumbnail: true).frame(width: 38, height: 38)
                .clipShape(.rect(cornerRadius: 11))
            Text(title).foregroundStyle(ChirpTheme.secondary).fixedSize()
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 5) {
                Text(verbatim: name ?? id).font(.headline)
                if showID { Text(verbatim: id).font(.callout.monospaced()).foregroundStyle(ChirpTheme.secondary) }
            }.multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif

private struct SignedInView: View {
    let app: ApplicationSession
    let audio: CallAudioController
    #if os(macOS)
    @State private var lockedRoom: LobbyRoom?
    @Environment(MacWindowNavigation.self) private var navigation
    #endif
    @State private var passwordFailure: ClientFailure?
    @State private var roomSwitch = RoomSwitchPreview()
    #if os(iOS)
    @Binding var search: String
    @State private var searchingRooms = false
    #endif
    @State private var openRoomCreation = false
    #if os(iOS)
    @Binding var selection: PhoneDestination
    @Binding var roomPath: [String]
    private var matches: [LobbyRoom] { LobbyRoom.matching(search, in: app.rooms) }
    #endif

    private var activeID: String? { app.call?.chat.admission?.roomID }
    private var callID: String? { app.call?.entry.screen == .call ? activeID : nil }
    private var returnRoomID: String? { activeID ?? app.roomJoin?.roomID }
    private var activeTitle: String { app.rooms.first { $0.id == returnRoomID }?.name ?? app.api?.site.authority ?? "Chirp" }

    var body: some View {
        workspace
            #if os(macOS)
            .modifier(RoomSwitchConfirmation(request: switchBinding(inPasswordSheet: false), confirm: confirmSwitch))
            .sheet(item: $lockedRoom, onDismiss: abandonSwitchPreview) { room in
                if let current = app.rooms.first(where: { $0.id == room.id && $0.passwordRequired }) {
                    RoomPasswordView(room: current, busy: app.busy, canSwitch: callID != nil,
                                     maintenance: app.maintenance?.active == true, failure: $passwordFailure,
                                     progress: progress(for: room.id)) {
                        requestJoin(current, password: $0)
                    }
                    .modifier(RoomSwitchConfirmation(request: switchBinding(inPasswordSheet: true), confirm: confirmSwitch))
                    .chirpSheet()
                }
            }
            .onChange(of: app.call?.chat.admission, initial: true) { _, admission in
                let id = admission?.roomID
                roomSwitch.cancel()
                if id != nil || lockedRoom?.id != app.roomJoin?.roomID { lockedRoom = nil }
                if id != nil { returnToCall() }
                else { selectAvailableRoom() }
            }
            .onChange(of: app.rooms) {
                if let room = lockedRoom, !app.rooms.contains(where: { $0.id == room.id && $0.passwordRequired }) {
                    lockedRoom = nil
                }
            }
            .onChange(of: navigation.pending, initial: true) { _, requested in
                guard let requested else { return }
                navigation.pending = nil
                if case .room(let id) = requested, id != returnRoomID { return }
                selection = requested
            }
            .onChange(of: selection) {
                // The sidebar's Join action selects its target and starts
                // the read-only check during the very same update.
                if let request = roomSwitch.checking ?? roomSwitch.confirmation,
                   selection == .room(request.target.id) { return }
                abandonSwitchPreview()
            }
            #else
            .sheet(item: $roomSwitch.confirmation) { choice in
                PhoneRoomSwitchReview(choice: choice, source: app.rooms.first { $0.id == choice.source.roomID },
                                      cancel: roomSwitch.cancel) {
                    // A change to the admission or the destination can dismiss the sheet.
                    guard let current = roomSwitch.confirmation,
                          current.source == choice.source, current.target.id == choice.target.id else { return }
                    roomSwitch.cancel()
                    confirmSwitch(current)
                }
            }
            .onChange(of: app.call?.chat.admission, initial: true) { _, admission in
                let id = admission?.roomID
                roomSwitch.cancel()
                if id != nil { returnToCall() }
            }
            .onChange(of: callID) { previous, id in
                if id == nil && roomPath.last == previous { roomPath = [] }
            }
            .onChange(of: app.rooms, initial: true) {
                if let id = roomPath.last, id != activeID, !app.rooms.contains(where: { $0.id == id }) {
                    roomPath = []
                }
            }
            .onChange(of: roomPath) { passwordFailure = nil; abandonSwitchPreview() }
            .onChange(of: selection) { abandonSwitchPreview() }
            .onChange(of: app.isAdmin, initial: true) {
                if !app.isAdmin && selection == .admin { selection = .rooms }
            }
            #endif
            .onChange(of: app.maintenance?.active) { if app.maintenance?.active == true { abandonSwitchPreview() } }
            .onChange(of: app.rooms) {
                guard let request = roomSwitch.checking ?? roomSwitch.confirmation else { return }
                do {
                    try request.validate(current: app.call?.chat.admission,
                                         destination: app.rooms.first { $0.id == request.target.id },
                                         maintenance: app.maintenance?.active == true)
                } catch { roomSwitch.cancel() }
            }
            .onChange(of: app.busy) { if app.busy { roomSwitch.cancel() } }
            .onChange(of: app.showingPairing) { if app.showingPairing { abandonSwitchPreview() } }
            .onDisappear { abandonSwitchPreview() }
    }

    private func abandonSwitchPreview() {
        roomSwitch.cancel()
        // The user may also leave the page during the final password/capacity
        // check. Once the old place is released, normal join navigation applies.
        if let activeID, let attempt = app.roomJoin, activeID != attempt.roomID { app.cancelJoin(attempt) }
    }

    private func progress(for id: String) -> RoomJoinControls? {
        if roomSwitch.checking?.target.id == id {
            return RoomJoinControls(call: nil, cancelling: false, checkingTarget: true, cancel: roomSwitch.cancel)
        }
        if let attempt = app.roomJoin, attempt.roomID == id, let activeID, activeID != id {
            return RoomJoinControls(call: nil, cancelling: app.cancellingJoin, checkingTarget: true) { app.cancelJoin(attempt) }
        }
        guard id == returnRoomID, callID == nil else { return nil }
        let call = app.call, attempt = app.roomJoin
        return RoomJoinControls(call: call, cancelling: app.cancellingJoin) {
            if let call { call.leave() }
            else if let attempt { app.cancelJoin(attempt) }
        }
    }

    @ViewBuilder private func roomDestination(_ id: String) -> some View {
        if id == callID, let call = app.call {
            #if os(macOS)
            RoomStageView(call: call, title: activeTitle, app: app, sidebarHidden: columns == .detailOnly)
                .id(ObjectIdentifier(call))
            #else
            RoomStageView(call: call, title: activeTitle, app: app).id(ObjectIdentifier(call))
                .environment(\.phoneChatVisible, selection == .rooms && showingCall && !app.showingPairing)
            #endif
        } else if let room = app.rooms.first(where: { $0.id == id }) {
            let elsewhere = returnRoomID != nil && returnRoomID != id
            #if os(macOS)
            RoomOverview(room: room, progress: progress(for: id), inAnotherRoom: elsewhere, canSwitch: elsewhere && callID != nil,
                         maintenance: app.maintenance?.active == true, busy: app.busy,
                         activeTitle: activeTitle, outsideResults: LobbyRoom.matching(roomQuery, in: [room]).isEmpty,
                         returnToCall: returnToCall, join: { requestJoin(room) })
                .id(id).messageNavigationTitle("语音房间")
            #else
            PhoneRoomPreview(room: room, progress: progress(for: id), inAnotherRoom: elsewhere, canSwitch: elsewhere && callID != nil,
                             pendingElsewhere: elsewhere && app.roomJoin != nil && app.call == nil,
                             maintenance: app.maintenance?.active == true,
                             busy: app.busy, failure: $passwordFailure) { requestJoin(room, password: $0) }.id(id)
            #endif
        } else if let progress = progress(for: id) {
            progress.padding()
        }
    }

    @ViewBuilder private var administration: some View {
        if app.isAdmin, let api = app.api {
            #if os(iOS)
            NativeAdminView(api: api, app: app, showsNotices: selection == .admin, openRoomCreation: $openRoomCreation)
            #else
            NativeAdminView(api: api, app: app, openRoomCreation: $openRoomCreation)
            #endif
        }
    }

    #if os(macOS)
    private func switchBinding(inPasswordSheet: Bool) -> Binding<RoomSwitchRequest?> {
        Binding(get: { (lockedRoom != nil) == inPasswordSheet ? roomSwitch.confirmation : nil }, set: { value in
            if (lockedRoom != nil) == inPasswordSheet { roomSwitch.confirmation = value }
        })
    }

    private func quickJoin(_ room: LobbyRoom) {
        if room.id == returnRoomID { returnToCall(); return }
        guard lockedRoom == nil, roomSwitch.confirmation == nil, !app.busy,
              app.call == nil || app.call?.canSwitchRooms == true,
              app.rooms.first(where: { $0.id == room.id }) == room else { return }
        if let pending = roomSwitch.checking {
            guard pending.target.id != room.id else { return }
            roomSwitch.cancel()
        }
        selection = .room(room.id)
        requestJoin(room)
    }

    private func requestJoin(_ room: LobbyRoom) {
        guard !app.busy, app.maintenance?.active != true, room.canRequestPlace else { return }
        if room.passwordRequired {
            passwordFailure = nil
            lockedRoom = room
        } else {
            requestJoin(room, password: "")
        }
    }

    #endif

    private func requestJoin(_ room: LobbyRoom, password: String) {
        guard !app.busy, app.maintenance?.active != true, room.canRequestPlace else { return }
        guard let call = app.call else { join(room, password: password); return }
        guard call.entry.screen == .call, let source = call.chat.admission else { return }
        let request = RoomSwitchRequest(source: source, target: room, password: password)
        passwordFailure = nil
        roomSwitch.start(request) {
            try await app.preflightSwitch(request)
        } failed: { error in
            do { try reportJoinError(error, room: room) }
            catch { app.failure = .capture(error) }
        }
    }

    private func confirmSwitch(_ request: RoomSwitchRequest) {
        join(request.target, password: request.password, replacing: request)
    }

    private func join(_ room: LobbyRoom, password: String, replacing request: RoomSwitchRequest? = nil) {
        guard !app.busy else { return }
        passwordFailure = nil
        app.run(joiningRoom: room.id) {
            do {
                try await audio.prepareForCall()
                try Task.checkCancellation()
                try await app.join(room, password: password, replacing: request?.source) {
                    let media = LiveKitCallMedia(preset: .load())
                    let controller = CallController(media: media, audio: audio)
                    media.event = { [weak controller] event in controller?.event(event) }
                    return controller
                }
            } catch { try reportJoinError(error, room: room) }
        }
    }

    private func reportJoinError(_ error: Error, room: LobbyRoom) throws {
        if Task.isCancelled && error is CancellationError { return }
        #if os(macOS)
        guard lockedRoom?.id == room.id else { throw error }
        #else
        guard room.passwordRequired, roomPath.last == room.id, selection == .rooms else { throw error }
        #endif
        passwordFailure = .capture(error)
    }

    #if os(macOS)
    private typealias Destination = MacDestination
    @State private var selection: Destination?
    @State private var columns: NavigationSplitViewVisibility = .automatic
    @State private var roomQuery = ""
    @State private var showRoomSearch = false
    @FocusState private var roomSearchFocused: Bool

    private var shortcutPlacement: MacCallShortcutPlacement {
        .init(roomID: returnRoomID, selection: selection, columns: columns)
    }

    private func returnToCall() {
        guard let returnRoomID else { return }
        selection = .room(returnRoomID)
    }

    private func selectAvailableRoom() {
        if let selection {
            guard case .room(let id) = selection, id != activeID, !app.rooms.contains(where: { $0.id == id }) else { return }
        }
        let preferred = activeID ?? app.rooms.first(where: \.isDefault)?.id ?? app.rooms.first?.id
        selection = preferred.map(Destination.room)
    }

    private var searchFocus: Binding<Bool>? {
        guard !app.rooms.isEmpty else { return nil }
        return Binding(get: { roomSearchFocused }, set: { focused in
            if focused { openRoomSearch() }
            else { roomSearchFocused = false }
        })
    }

    private func openRoomSearch() {
        if columns == .detailOnly { columns = .all }
        showRoomSearch = true
        roomSearchFocused = true
    }

    private func closeRoomSearch() {
        roomQuery = ""
        roomSearchFocused = false
        showRoomSearch = false
    }

    private var sidebarHeader: some View {
        HStack(spacing: 6) {
            ChirpWordmark(server: app.api?.site.authority)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !app.rooms.isEmpty && !showRoomSearch {
                Button(action: openRoomSearch) {
                    Image(systemName: "magnifyingglass").font(.body.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .foregroundStyle(ChirpTheme.secondary)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).chirpPlainHover()
                .accessibilityIdentifier("sidebar-find-rooms")
                .accessibilityLabel("查找房间")
                .help("搜索房间、说明或成员")
            }
        }
        .padding(.leading, 20).padding(.trailing, 14).padding(.top, 12).padding(.bottom, 8)
    }

    // A filter can hide the highlighted row. The room on the right should stay open.
    private var sidebarSelection: Binding<Destination?> {
        Binding(get: { selection }, set: { value in
            if value != nil || roomQuery.isEmpty { selection = value }
        })
    }

    private var sidebar: some View {
        let duplicates = MacRoomDirectory.duplicateNames(in: app.rooms.map(\.configuration))
        let query = roomQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayed = LobbyRoom.matching(query, in: app.rooms)
        let heading: LocalizedMessage = query.isEmpty || displayed.isEmpty ? "语音房间" : "匹配 \(displayed.count) 个房间"
        return VStack(spacing: 0) {
            sidebarHeader
            ScrollViewReader { proxy in
                List(selection: sidebarSelection) {
                    Section {
                        Label("好友", systemImage: "person.2")
                            .font(.body.weight(.medium)).padding(.vertical, 6)
                            .help("好友")
                            .macSidebarItem(.friends, selection: selection)
                            .accessibilityIdentifier("main-friends")
                        if app.isAdmin {
                            Label("空间管理", systemImage: "slider.horizontal.3")
                                .font(.body.weight(.medium)).padding(.vertical, 6)
                                .badge(app.certificateReminder == nil ? 0 : 1)
                                .macSidebarItem(.admin, selection: selection)
                        }
                        if showRoomSearch {
                            HStack(spacing: 8) {
                                MacSearchField(prompt: "房间或成员", text: $roomQuery, focused: $roomSearchFocused,
                                               identifier: "sidebar-room-query", shortcut: nil)
                                    .help("搜索房间、说明或成员")
                                    .onAppear { roomSearchFocused = true }
                                    .onExitCommand { closeRoomSearch() }
                                Button(action: closeRoomSearch) {
                                    Text("取消").font(.callout.weight(.semibold))
                                        .foregroundStyle(ChirpTheme.link)
                                        .frame(minHeight: 34).fixedSize().contentShape(.rect)
                                }
                                .buttonStyle(.plain).chirpPlainHover(padding: 3)
                                .help("结束搜索").accessibilityLabel("结束搜索")
                                .accessibilityIdentifier("sidebar-end-search")
                            }
                            .id("room-query")
                            .selectionDisabled()
                            .padding(.top, 6)
                        }
                    }
                    Section(header: MessageText(heading).font(.callout.weight(.semibold)).foregroundStyle(ChirpTheme.secondary)) {
                        ForEach(displayed) { room in
                            let match = MacRoomDirectory.match(in: room, query: query)
                            Group {
                                if callID == room.id, let call = app.call {
                                    ActiveRoomSidebarRow(room: room, call: call, distinguishByID: duplicates.contains(room.name), match: match)
                                } else {
                                    RoomSidebarRow(room: room, active: false,
                                                   admitted: activeID == room.id && app.call?.entry.screen == .connecting,
                                                   distinguishByID: duplicates.contains(room.name), match: match)
                                }
                            }
                            .macSidebarItem(.room(room.id), selection: selection)
                            .simultaneousGesture(TapGesture(count: 2).onEnded { quickJoin(room) })
                            .contextMenu {
                                if room.id == returnRoomID {
                                    Button("返回房间", systemImage: "arrow.uturn.backward", action: returnToCall)
                                } else if app.maintenance?.active == true {
                                    Button("维护中，暂停加入", systemImage: "wrench.and.screwdriver") {}.disabled(true)
                                } else if !room.canRequestPlace {
                                    Button("房间已满", systemImage: "person.2.fill") {}.disabled(true)
                                } else {
                                    Button("加入房间", systemImage: "arrow.right.circle") { quickJoin(room) }
                                        .disabled(app.busy || (app.call != nil && app.call?.canSwitchRooms != true))
                                }
                            }
                        }
                        if app.rooms.isEmpty {
                            Text("暂无房间").foregroundStyle(ChirpTheme.secondary)
                        } else if displayed.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("未找到房间").fontWeight(.medium)
                                Text("试试其他房间名或成员名。").font(.callout).foregroundStyle(ChirpTheme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 8)
                        }
                    }
                }
                .listStyle(.sidebar)
                .labelStyle(MacSidebarLabel())
                .onChange(of: showRoomSearch) { _, showing in
                    if showing { proxy.scrollTo("room-query", anchor: .center) }
                }
            }
            Divider().padding(.horizontal, 18)
            VStack(spacing: 10) {
                if shortcutPlacement == .sidebar { callShortcut }
                profileButton
            }
            .padding(10)
        }
        // Cap restored divider positions too. macOS prefers the saved width over the ideal.
        .navigationSplitViewColumnWidth(min: MacWorkspace.sidebar.lowerBound, ideal: MacWorkspace.sidebarIdeal,
                                        max: MacWorkspace.sidebar.upperBound)
    }

    private var workspace: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
        } detail: {
            let inRoom = callID.map { selection == .room($0) } ?? false
            VStack(spacing: 0) {
                if !inRoom { MacSessionNotices(app: app) }
                detail.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                // Reserve space outside nested navigation stacks when the sidebar is hidden.
                if shortcutPlacement == .detail {
                    Divider()
                    callShortcut.frame(maxWidth: 360).padding(12)
                }
            }
            // The active room owns its cover and places notices below it.
            .ignoresSafeArea(.container, edges: inRoom ? .top : [])
            .background(ChirpTheme.canvas.ignoresSafeArea())
        }
        .navigationSplitViewStyle(.balanced)
        .focusedSceneValue(\.chirpDestination, $selection)
        .focusedSceneValue(\.chirpFindRooms, searchFocus)
        .focusedSceneValue(\.chirpReturnRoomID, shortcutPlacement == .hidden ? nil : returnRoomID)
        .onChange(of: app.rooms.map(\.id), initial: true) { _, rooms in
            if rooms.isEmpty { closeRoomSearch() }
            selectAvailableRoom()
        }
        .onChange(of: app.isAdmin) { _, allowed in
            if !allowed && selection == .admin { selection = nil; selectAvailableRoom() }
        }
    }

    @ViewBuilder private var callShortcut: some View {
        if let call = app.call, activeID != nil {
            ReturnToCall(call: call, app: app, title: activeTitle, action: returnToCall)
        } else if app.roomJoin != nil {
            MacCallReturnButton(title: activeTitle, status: .connecting(RoomJoinControls.negotiatingTitle), joining: true, action: returnToCall)
        }
    }

    private var profileButton: some View {
        Button { selection = .account } label: {
            HStack(spacing: 10) {
                ProfileAvatar(name: app.name, account: app.device?.bundle.account)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: app.name).font(.headline)
                    Text("账号设置").font(.callout).foregroundStyle(ChirpTheme.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "gearshape").foregroundStyle(selection == .account ? ChirpTheme.selectedForeground : ChirpTheme.icon)
            }
            .padding(10).frame(maxWidth: .infinity)
            .foregroundStyle(selection == .account ? ChirpTheme.selectedForeground : ChirpTheme.ink)
        }
        .buttonStyle(MacCardButtonStyle(surface: .navigation(selected: selection == .account)))
        .help("账号设置")
        .accessibilityLabel("账号设置")
        .accessibilityValue(Text(verbatim: app.name))
        .accessibilityAddTraits(selection == .account ? .isSelected : [])
        .accessibilityIdentifier("client-settings")
        .privacySensitive()
    }

    @ViewBuilder private var detail: some View {
        switch selection {
        case .friends: FriendsView(app: app) { selection = nil; selectAvailableRoom() }
        case .account: AccountView(app: app, audio: audio)
        case .admin: administration
        case .room(let id): roomDestination(id)
        case nil: emptyDirectory
        }
    }
    #else
    private var showingCall: Bool { returnRoomID != nil && roomPath.last == returnRoomID }

    private func returnToCall() {
        guard let returnRoomID else { return }
        selection = .rooms
        roomPath = [returnRoomID]
    }

    private var workspace: some View {
        TabView(selection: $selection) {
            Tab("房间", systemImage: "waveform", value: .rooms) {
                NavigationStack(path: $roomPath) {
                    directory
                        .navigationTitle("房间")
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: String.self, destination: roomDestination)
                }
                .sessionNotice(app, visible: selection == .rooms)
            }.badge(app.activeInvitations.count)
            Tab("好友", systemImage: "person.2", value: .friends) {
                FriendsView(app: app) {
                    selection = .rooms
                    roomPath = returnRoomID.map { [$0] } ?? []
                }.sessionNotice(app, visible: selection == .friends)
            }
            Tab("我的", systemImage: "person.crop.circle", value: .account) {
                AccountView(app: app, audio: audio).sessionNotice(app, visible: selection == .account)
            }
            if app.isAdmin {
                Tab("管理标签", systemImage: "slider.horizontal.3", value: .admin) {
                    administration
                }
                    .badge(app.certificateReminder == nil ? 0 : 1)
            }
        }
        .tint(ChirpTheme.accent)
        .tabViewBottomAccessory(isEnabled: returnRoomID != nil && (selection != .rooms || !showingCall)) {
            if let call = app.call {
                ReturnToCall(call: call, app: app, title: activeTitle, action: returnToCall)
            } else if app.roomJoin != nil {
                PhoneRoomShortcut(title: activeTitle, state: .connecting("返回入房进度"), action: returnToCall)
            }
        }
    }

    private var directory: some View {
        VStack(spacing: 0) {
            Group {
                if searchingRooms {
                    PhoneDirectorySearch(prompt: "搜索房间、说明或成员", text: $search, identifier: "rooms") {
                        search = ""
                        searchingRooms = false
                    }
                } else {
                    PhoneTabHeading("房间", server: app.api?.site.authority) {
                        if !app.rooms.isEmpty {
                            HStack(spacing: 14) {
                                MessageText("共 \(app.rooms.count) 间")
                                    .font(.subheadline.weight(.medium)).monospacedDigit()
                                    .foregroundStyle(ChirpTheme.secondary).fixedSize()
                                Button("搜索房间", systemImage: "magnifyingglass") { searchingRooms = true }
                                    .buttonStyle(ChirpGlassCircleStyle(side: 44))
                                    .accessibilityIdentifier("rooms-search")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 6)
            if matches.isEmpty {
                PhoneRoomEmptyState(search: $search, hasRooms: !app.rooms.isEmpty,
                                    isAdmin: app.isAdmin) {
                    openRoomCreation = true
                    selection = .admin
                }
            } else {
                PhoneRoomDirectory(rooms: matches, activeCall: callID == nil ? nil : app.call, search: search)
            }
        }
        .background(ChirpTheme.canvas.ignoresSafeArea())
        .onChange(of: selection) {
            if selection != .rooms { search = ""; searchingRooms = false }
        }
    }
    #endif

    #if os(macOS)
    @ViewBuilder private var emptyDirectory: some View {
        if app.rooms.isEmpty {
            VStack(spacing: 12) {
                GullArtwork(pose: .friends, size: 136)
                Text("暂无房间").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if app.isAdmin {
                    Text("创建第一个房间，邀请朋友加入通话。")
                        .foregroundStyle(ChirpTheme.secondary)
                    Button {
                        openRoomCreation = true
                        selection = .admin
                    } label: {
                        Label("创建房间", systemImage: "plus")
                    }
                    .macAction(.primary).padding(.top, 6)
                    .disabled(app.busy)
                    .accessibilityIdentifier("create-first-room")
                } else {
                    Text("管理员创建房间后，房间会自动显示在这里。")
                        .foregroundStyle(ChirpTheme.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
            .foregroundStyle(ChirpTheme.ink)
        } else {
            ContentUnavailableView("选择房间", systemImage: "waveform")
        }
    }
    #endif
}
