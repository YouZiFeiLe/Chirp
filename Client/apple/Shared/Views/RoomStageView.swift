import Accessibility
import SwiftUI
#if os(macOS)
import AppKit
#endif

extension CallController {
    func showsSpeech(for member: CallMember) -> Bool {
        isConnected && member.isSpeaking && (member.identity != .own || !isMuted)
    }

    var microphoneDescription: LocalizedMessage {
        if openingOnEntry { return "正在准备开麦" }
        if isMuted { return "麦克风已静音" }
        return showsConnectionWarning ? "麦克风已开启，正在等待语音恢复" : "麦克风已开启"
    }
}

struct RoomStageView: View {
    let call: CallController
    let title: String
    let app: ApplicationSession
    #if os(macOS)
    var sidebarHidden = false

    var body: some View {
        RoomStagePage(call: call, title: title, app: app, sidebarHidden: sidebarHidden)
    }
    #else
    @State var showingChat = false

    var body: some View {
        RoomStagePage(call: call, title: title, app: app, chatDestination: $showingChat)
            .navigationDestination(isPresented: $showingChat) {
                RoomStagePage(call: call, title: title, app: app, chatDestination: nil)
            }
    }
    #endif
}

// Each page owns its focus and sheets. The draft and the call live across pushes and pops.
private struct RoomStagePage: View {
    @ObservedObject var call: CallController
    let title: String
    let app: ApplicationSession
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif
    @Environment(\.locale) private var locale
    @State private var waitingExpanded = false
    @State private var wideChat = true
    @State private var showingInfo = false
    @FocusState private var composing: Bool
    #if os(macOS)
    var sidebarHidden = false
    #else
    // Only the voice page can push chat. A wide voice page can show it inline instead.
    let chatDestination: Binding<Bool>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.openURL) private var openURL
    @Environment(\.phoneChatVisible) private var visible
    @State private var chatCovered = false
    #endif

    @State private var panel: RoomDetail?
    @State private var next: RoomDetail.Next?
    #if os(macOS)
    @State private var reviewInvitationsFor: Data?
    #endif

    private var resuming: Bool { app.pairing?.request != nil && app.pairingCollapsed }
    private var invited: Bool { !resuming && !call.verificationOptions(in: app).incoming.isEmpty }

    private func openSecurity() {
        composing = false
        if resuming { app.pairingCollapsed = false }
        else { panel = .security }
    }

    private func afterDismiss() {
        defer { next = nil }
        guard app.call === call else { return }
        switch next {
        case .start(let request): app.verify(request)
        case .decline(let request): app.verify(request, decline: true)
        case .resume: app.pairingCollapsed = false
        case .leave: call.leave()
        case nil: break
        }
    }

    private var waitingSummary: LocalizedMessage? {
        guard !call.requests.isEmpty else { return nil }
        return WaitingDisclosure.summary(count: call.requests.count)
    }

    var body: some View {
        GeometryReader { geometry in
            #if os(macOS)
            let layout = MacRoomLayout(width: geometry.size.width)
            macStage(layout, height: geometry.size.height, chat: $wideChat)
            #else
            layout(geometry)
                .environment(\.phoneChatVisible, visible && chatDestination?.wrappedValue != true
                             && !showingInfo && panel == nil && !chatCovered)
                .onPreferenceChange(PhoneChatCover.self) { chatCovered = $0 }
            #endif
        }
        .onChange(of: waitingSummary, initial: true) { _, summary in
            guard let summary else { waitingExpanded = false; return }
            AccessibilityNotification.Announcement(summary.localized(in: locale)).post()
        }
        .background(ChirpTheme.canvas)
        #if os(iOS)
        .sensoryFeedback(.warning, trigger: call.security.level) { $0 == .verified && $1 == .limited }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .sheet(isPresented: $showingInfo) {
            PhoneRotationSheet(call: call)
        }
        #endif
        #if os(macOS)
        .sheet(item: Bindable(app).busyInvitation, onDismiss: {
            // Let AppKit finish closing the decision sheet before showing the
            // matching invitations or the next verification step.
            if let entry = reviewInvitationsFor {
                reviewInvitationsFor = nil
                guard app.call === call, let peer = call.members.first(where: { $0.entry == entry }) else { return }
                panel = .member(peer.id)
            } else {
                afterDismiss()
            }
        }) { conflict in
            MacInvitationConflict(app: app, conflict: conflict) { request in
                next = .start(request)
                app.busyInvitation = nil
            } review: {
                reviewInvitationsFor = conflict.original.room.peerEntry
                app.busyInvitation = nil
            }
        }
        #endif
        .sheet(item: $panel, onDismiss: afterDismiss) { detail in
            RoomSecurityPanel(app: app, call: call, detail: detail) {
                next = $0
                panel = nil
            }
            .chirpSheet()
        }
    }

    #if os(macOS)
    private func macStage(_ layout: MacRoomLayout, height: CGFloat, chat: Binding<Bool>) -> some View {
        let visible = chat.wrappedValue
        return VStack(spacing: 0) {
            macBanner(width: layout.width, height: height)
            header(height: height)
            waiting(height: height)
            VStack(spacing: 0) {
                sectionHeadings(layout, chatVisible: visible)
                // Each column owns its footer. A draft or upload can grow
                // without moving the other participants or the call controls.
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        roster.frame(maxWidth: .infinity, maxHeight: .infinity)
                        RoomCallControls(call: call, audio: call.audio, attachments: call.attachments, chat: chat)
                            .frame(maxWidth: 510)
                            .padding(.horizontal, layout.inset)
                            .padding(.top, 8)
                    }
                    .frame(maxWidth: .infinity)
                    if visible {
                        VStack(spacing: 0) {
                            RoomChatPanel(call: call).frame(maxHeight: .infinity)
                            RoomChatComposer(call: call, draftFocused: $composing)
                                .padding(.leading, 16).padding(.trailing, layout.inset)
                                .padding(.top, 8)
                        }
                        .frame(width: layout.chatWidth)
                    }
                }
                .padding(.bottom, 16)
            }
            .background { roomBackground(layout, chatVisible: visible) }
        }
        .toolbar(removing: .title)
        .focusedSceneValue(\.chirpChatVisible, chat)
    }

    private func sectionHeadings(_ layout: MacRoomLayout, chatVisible: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("成员 · \(call.members.count)").accessibilityAddTraits(.isHeader)
                if showsSecuritySummary { securitySummary }
                Spacer(minLength: 0)
                rotationButton
            }
            .padding(.leading, 22).padding(.trailing, 12)
            if chatVisible {
                chatHeading.padding(.leading, 20).frame(width: layout.chatWidth, alignment: .leading)
            }
        }
        .font(.system(.title3, design: .rounded, weight: .bold))
        .foregroundStyle(ChirpTheme.ink)
        .frame(minHeight: 54)
    }

    // Keep ordinary status by the roster. Promote anything that needs a decision
    // to a full-width notice, including a verification already in progress.
    private var showsSecuritySummary: Bool {
        !invited && !resuming && (call.security.level == .solo || call.security.level == .verified)
    }

    private var securitySummary: some View {
        let security = call.security
        let color = security.tone
        return Button(action: openSecurity) {
            HStack(spacing: 5) {
                MessageLabel(security.title, systemImage: security.symbol)
                Image(systemName: "chevron.forward").imageScale(.small).accessibilityHidden(true)
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(color.foreground)
            .padding(.horizontal, 10)
            .frame(minHeight: 30)
            .background { MacHoverHighlight(shape: Capsule(), fill: color.foreground.opacity(0.10)) }
            .background(color.background, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("查看安全状态")
        .messageAccessibilityHint("查看安全状态")
        .accessibilityIdentifier("room-security")
    }

    @ViewBuilder private func roomBackground(_ layout: MacRoomLayout, chatVisible: Bool) -> some View {
        if chatVisible {
            HStack(spacing: 0) {
                ChirpTheme.memberCanvas
                LinearGradient(colors: [ChirpTheme.memberCanvas, ChirpTheme.chatCanvas],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 56)
                ChirpTheme.chatCanvas.frame(width: max(0, layout.chatWidth - 28))
            }
        } else {
            ChirpTheme.memberCanvas
        }
    }

    private var chatHeading: some View {
        HStack(spacing: 10) {
            Text("聊天").accessibilityAddTraits(.isHeader)
            Text("离房即清空").font(.callout).foregroundStyle(ChirpTheme.secondary)
        }
    }

    private var rotationButton: some View {
        Button { showingInfo.toggle() } label: {
            MiniRotationRing(call: call, size: 20)
                .frame(width: 34, height: 34)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background { MacHoverHighlight(shape: Circle()) }
        .accessibilityLabel("加密与换钥详情")
        .help("加密与换钥详情")
        .accessibilityIdentifier("room-info")
        .popover(isPresented: $showingInfo) {
            MacRotationPopover(call: call).environment(\.locale, locale)
        }
    }
    #else
    private func layout(_ geometry: GeometryProxy) -> some View {
        let size = geometry.size
        let short = size.height < 420
        let canSplit = size.width >= (typeSize.isAccessibilitySize ? 920 : 640)
        let showChat = chatDestination == nil || (canSplit && wideChat)
        // Keep the same editor mounted when a landscape keyboard takes over the voice pane.
        let expandEditor = showChat && composing && verticalSize == .compact
        let split = chatDestination != nil && showChat && !expandEditor
        let tight = composing && !split
        return HStack(spacing: 0) {
            if let chatDestination, !expandEditor {
                VStack(spacing: 0) {
                    header(height: size.height)
                    waiting(height: size.height)
                    roster
                    controls(compact: short, chat: canSplit ? $wideChat : chatDestination)
                }
                if split { Divider() }
            }
            if showChat {
                VStack(spacing: 0) {
                    if !split {
                        if !tight || call.showsConnectionWarning || hasAdditionalNotice {
                            header(height: size.height)
                        }
                        if !tight { waiting(height: size.height) }
                    }
                    RoomChatPanel(call: call, showsTitle: split && !short, compact: tight, draftFocused: $composing)
                }
                .frame(width: split ? min(500, size.width * 0.46) : size.width)
                .frame(maxHeight: .infinity)
            }
        }
        .navigationTitle(Text(verbatim: title))
        .toolbar {
            if !short && !composing {
                ToolbarItem(placement: .principal) {
                    if chatDestination == nil {
                        HStack(spacing: 8) {
                            RoomArtwork(roomID: call.chat.admission?.roomID ?? title, thumbnail: true)
                                .frame(width: 32, height: 32)
                                .clipShape(.rect(cornerRadius: 9))
                            Text(verbatim: title)
                                .font(.headline).lineLimit(1)
                                .accessibilityAddTraits(.isHeader)
                        }
                    } else {
                        VStack(spacing: 2) {
                            Text(verbatim: title).font(.headline).lineLimit(1)
                                .accessibilityAddTraits(.isHeader)
                            if !call.showsConnectionWarning {
                                HStack(spacing: 4) {
                                    Image(systemName: call.isMuted ? "mic.slash.fill" : "mic.fill")
                                        .imageScale(.small).accessibilityHidden(true)
                                    MessageText(call.microphoneDescription).lineLimit(1)
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(call.isMuted ? ChirpTheme.secondary : ChirpTheme.accent)
                            }
                        }
                    }
                }
            }
            if composing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: openSecurity) {
                        if resuming || invited {
                            Text(resuming ? "继续核验" : "查看邀请")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(invited ? ChirpTheme.warning.foreground : ChirpTheme.link)
                        } else {
                            MessageLabel(call.security.title, systemImage: call.security.symbol)
                                .foregroundStyle(call.security.tone.foreground)
                        }
                    }
                    .accessibilityIdentifier("chat-security")
                }
            }
            if !composing {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingInfo = true } label: {
                        MiniRotationRing(call: call, size: 22)
                    }
                    .accessibilityLabel("加密与换钥详情")
                    .accessibilityIdentifier("room-info")
                }
            }
            if tight, let summary = waitingSummary {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        composing = false
                        waitingExpanded = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "person.2")
                            Text(verbatim: call.requests.count.formatted()).monospacedDigit()
                        }
                    }
                    .messageAccessibilityLabel(summary)
                    .accessibilityIdentifier("chat-waiting")
                }
            }
        }
    }
    #endif

    private func header(height: CGFloat) -> some View {
        // Multiple simultaneous alerts must not displace the call controls.
        ViewThatFits(in: .vertical) {
            heading.fixedSize(horizontal: false, vertical: true)
            ScrollView { heading }
        }
        #if os(iOS)
        .frame(maxHeight: height * (chatDestination != nil && hasAdditionalNotice ? 0.46 : 0.36),
               alignment: .top)
        #else
        .frame(maxHeight: height * 0.36, alignment: .top)
        #endif
        .fixedSize(horizontal: false, vertical: true)
        #if os(macOS)
        .background(ChirpTheme.surface)
        #else
        .background(ChirpTheme.canvas)
        #endif
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            #if os(iOS)
            if chatDestination != nil, verticalSize != .compact {
                phoneStatus
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { connectionStatus }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 5) { connectionStatus }
                }
                .font(.footnote.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(maxWidth: .infinity)
                securityBar.clipShape(.rect(cornerRadius: 14))
            }
            #else
            MacSessionNotices(app: app)
            if !showsSecuritySummary { securityBar }
            #endif
            callNotices
                #if os(macOS)
                .padding(.horizontal, 20)
                #endif
        }
        .font(.body)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(iOS)
        .padding(.horizontal, 16).padding(.vertical, 8)
        #else
        .padding(.vertical, hasAdditionalNotice ? 8 : 0)
        #endif
    }

    private var securityBar: some View {
        RoomSecurityBar(security: call.security, invitation: invited, resume: resuming, open: openSecurity)
    }

    @ViewBuilder private var callNotices: some View {
        if !call.isMuted && call.showsConnectionWarning {
            Label("麦克风开关保持开启，语音恢复后才会发送。现在可以静音。", systemImage: "mic.fill")
                .padding(8).chirpNotice(ChirpTheme.warning)
        } else if !call.listening && !call.isMuted {
            Label("已暂停收听，麦克风仍开启。", systemImage: "mic.fill")
                .padding(8).chirpNotice(ChirpTheme.warning)
        }
        if let interruption = call.audioInterruption {
            let detail: LocalizedMessage = call.canResumeAudio && call.isMuted
                ? "音频已中断。恢复后麦克风仍将保持静音。" : interruption.status
            #if os(iOS)
            MessageLabel(detail, systemImage: "pause.circle.fill")
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .chirpNotice(ChirpTheme.warning, radius: 14)
            if call.canResumeAudio {
                Button("恢复音频", action: call.resumeAudio).chirpPrimaryAction().controlSize(.large)
            }
            #else
            HStack(spacing: 12) {
                MessageLabel(detail, systemImage: "pause.circle.fill")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if call.canResumeAudio {
                    Button("恢复音频", action: call.resumeAudio).macAction(.primary, compact: true)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .chirpNotice(ChirpTheme.warning)
            #endif
        }
        if let error = call.error {
            #if os(macOS)
            HStack(spacing: 10) {
                ChirpFailureNotice(error, dismiss: call.dismissError)
                if error.code == ClientErrorCode.microphonePermissionRequired.rawValue,
                   let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                    Button("打开系统设置", systemImage: "gearshape") { NSWorkspace.shared.open(url) }
                        .macAction(.secondary)
                        .fixedSize()
                        .accessibilityIdentifier("room-microphone-settings")
                }
            }
            #else
            ChirpFailureNotice(error, dismiss: call.dismissError)
            if error.code == ClientErrorCode.microphonePermissionRequired.rawValue {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Label("打开系统设置", systemImage: "gear")
                }
                .phoneAction(.secondary, expand: true)
                .accessibilityIdentifier("room-microphone-settings")
            }
            #endif
        }
    }

    private var hasAdditionalNotice: Bool {
        (!call.isMuted && (call.showsConnectionWarning || !call.listening)) ||
            call.audioInterruption != nil || call.error != nil
    }

    #if os(macOS)
    private func macBanner(width: CGFloat, height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(verbatim: title)
                .font(.system(size: 25, weight: .bold, design: .rounded))
                .lineLimit(1)
                .help(Text(verbatim: title))
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) { bannerStatus }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 5) { bannerStatus }
            }
            .font(.callout.weight(.medium))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24).padding(.vertical, 12)
        .padding(.top, sidebarHidden ? 40 : 0)
        .frame(maxWidth: width * 0.65, alignment: .leading)
        .frame(maxWidth: .infinity, minHeight: min(142, max(98, height * 0.17)), alignment: .leading)
        .background { RoomCallCover(roomID: call.chat.admission?.roomID ?? title) }
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    @ViewBuilder private var bannerStatus: some View {
        MessageLabel(call.status, systemImage: call.isConnected ? "lock.shield.fill" : "lock.rotation")
        if !call.showsConnectionWarning {
            MessageLabel(call.microphoneDescription, systemImage: call.isMuted ? "mic.slash.fill" : "mic.fill")
        }
    }
    #endif

    @ViewBuilder private func waiting(height: CGFloat) -> some View {
        if !call.requests.isEmpty {
            VStack(spacing: 0) {
                WaitingDisclosure(count: call.requests.count, expanded: $waitingExpanded)
                    #if os(iOS)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .accessibilityShowsLargeContentViewer()
                    #endif
                if waitingExpanded {
                    MemberWaitingList(call: call, app: app)
                        #if os(iOS)
                        .frame(maxHeight: min(364, height * 0.48))
                        #else
                        .frame(maxHeight: min(300, height * 0.32))
                        #endif
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16)
            #if os(macOS)
            .padding(.vertical, 10)
            .background(ChirpTheme.memberCanvas)
            #endif
        }
    }

    #if os(iOS)
    /// Show transport and peer verification separately, even when both are ready.
    private var phoneStatus: some View {
        let security = call.security
        return Button(action: openSecurity) {
            PhoneCoastalHeading(scene: CoastScene(roomID: call.chat.admission?.roomID ?? title)) {
                HStack(spacing: 12) {
                    Image(systemName: security.symbol)
                        .font(.system(size: 23, weight: .medium))
                        .foregroundStyle(security.tone.foreground)
                        .frame(width: 44, height: 44)
                        .background(ChirpTheme.surface, in: .circle)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        MessageText(!call.requests.isEmpty && security.level == .verified
                                    ? "房内成员均已核验" : security.title)
                            .font(.system(.headline, design: .rounded, weight: .bold))
                            .foregroundStyle(security.tone.foreground)
                        MessageLabel(call.status, systemImage: call.encryptedHere ? "lock.fill" : "lock.rotation")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(ChirpTheme.secondary)
                            .contentTransition(.opacity)
                        if resuming || invited {
                            MessageLabel(resuming ? "继续核验" : "查看邀请", systemImage: "envelope.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ChirpTheme.invitationInk)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(ChirpTheme.invitationFill, in: .capsule)
                        }
                    }
                    .multilineTextAlignment(.leading)
                }
            }
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(ChirpTheme.ink)
                    .frame(width: 28, height: 28)
                    .background(ChirpTheme.surface.opacity(0.92), in: .circle)
                    .padding(.trailing, 14).accessibilityHidden(true)
            }
            .contentShape(.rect(cornerRadius: 20))
        }
        .buttonStyle(ChirpInteractiveCardStyle(radius: 20))
        .messageAccessibilityHint(resuming ? "继续核验" : invited ? "查看邀请" : "查看安全状态")
        .accessibilityIdentifier("room-security")
    }

    @ViewBuilder private var connectionStatus: some View {
        ZStack(alignment: .leading) {
            if call.isSwitchingKeys {
                MessageLabel("端到端加密已就绪", systemImage: "lock.shield.fill").hidden()
            }
            MessageLabel(call.status, systemImage: call.isConnected ? "lock.shield.fill" : "lock.rotation")
                .foregroundStyle(call.isConnected ? ChirpTheme.success.foreground : ChirpTheme.info.foreground)
                .contentTransition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: call.isSwitchingKeys)
        if !call.showsConnectionWarning && (chatDestination == nil || verticalSize == .compact || composing) {
            MessageLabel(call.microphoneDescription, systemImage: call.isMuted ? "mic.slash.fill" : "mic.fill")
                .foregroundStyle(call.isMuted ? ChirpTheme.secondary : ChirpTheme.accent)
        }
    }

    #endif

    private var duplicateNames: Set<String> {
        var counts: [String: Int] = [:]
        for member in call.members {
            if let label = member.identity.label, !label.isEmpty {
                counts[label, default: 0] += 1
            }
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    #if os(macOS)
    private var roster: some View {
        let duplicates = duplicateNames
        return GeometryReader { space in
            let arrangement = MacMemberLayout.Arrangement.bestFit(in: space.size, count: call.members.count)
            ScrollView {
                MacMemberLayout(arrangement: arrangement) {
                    ForEach(call.members) { member in
                        MacParticipantTile(identity: member.identity, ownName: app.name,
                                           speaking: call.showsSpeech(for: member), audio: member.audio,
                                           audioDelayed: call.audioDelayed(for: member), platform: member.platform,
                                           volume: call.playback.volume(for: member),
                                           duplicateName: isDuplicate(member, in: duplicates), arrangement: arrangement) {
                            panel = .member(member.id)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20).padding(.vertical, 12)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .accessibilityLabel("成员 · \(call.members.count)")
            .overlay {
                if call.members.isEmpty { ProgressView("正在同步房间成员") }
            }
        }
    }
    #else
    private var roster: some View {
        let duplicates = duplicateNames
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("房间成员").font(.system(.headline, design: .rounded, weight: .bold))
                    Text(verbatim: call.members.count.formatted())
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(ChirpTheme.secondary)
                        .padding(.horizontal, 8).frame(minHeight: 23)
                        .background(ChirpTheme.surfaceSubtle, in: .capsule)
                }
                .foregroundStyle(ChirpTheme.ink)
                .padding(.leading, 2)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                PhoneGridLayout(columns: .adaptive(minimum: 152, limit: typeSize >= .xxLarge ? 1 : 3), spacing: 12) {
                    ForEach(call.members) { member in participant(member, duplicateName: isDuplicate(member, in: duplicates)) }
                }
            }
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
        }
        .overlay {
            if call.members.isEmpty { ProgressView("正在同步房间成员") }
        }
    }

    #endif

    private func isDuplicate(_ member: CallMember, in duplicates: Set<String>) -> Bool {
        guard let label = member.identity.label else { return false }
        return duplicates.contains(label)
    }

    #if os(iOS)
    @ViewBuilder private func participant(_ member: CallMember, duplicateName: Bool) -> some View {
        let speaking = call.showsSpeech(for: member)
        let volume = call.playback.volume(for: member)
        let delayed = call.audioDelayed(for: member)
        PhoneParticipantTile(identity: member.identity, speaking: speaking, audio: member.audio,
                             audioDelayed: delayed, platform: member.platform, volume: volume,
                             duplicateName: duplicateName, compact: call.members.count > 4 || verticalSize == .compact) {
            panel = .member(member.id)
        }
    }

    private func controls(compact: Bool, chat: Binding<Bool>) -> some View {
        RoomCallControls(call: call, audio: call.audio, attachments: call.attachments, compact: compact, chat: chat)
            .padding(.horizontal, 16).padding(.vertical, compact ? 4 : 8)
            .frame(maxWidth: .infinity)
    }
    #endif
}

#if os(macOS)
extension VerificationOptions.Conflict: Identifiable {
    var id: VerificationOptions.Request { original }
}

private struct MacInvitationConflict: View {
    let app: ApplicationSession
    let conflict: VerificationOptions.Conflict
    let proceed: (VerificationOptions.Request) -> Void
    let review: () -> Void
    @State private var showReferences = false

    private var title: LocalizedStringKey {
        if conflict.continuation != nil { return "对方也发来了核验邀请" }
        return conflict.matches.isEmpty ? "对方暂时无法接受邀请" : "收到多份核验邀请"
    }

    private func label(_ title: LocalizedStringKey, value: Data) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(ChirpTheme.secondary)
            Text(verbatim: String(value.hexString.prefix(12)) + "…").font(.body.monospaced())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let request = conflict.continuation ?? conflict.original
        MacDecisionSheet(title: title, symbol: "person.2.badge.key", tone: ChirpTheme.info,
                         cancelTitle: "返回房间", prominentDismissal: conflict.matches.isEmpty) {
            HStack(spacing: 12) {
                ProfileAvatar(name: app.profileName(request.account) ?? "?", account: request.account, size: 44)
                FriendProfileHint(app: app, account: request.account)
                Spacer(minLength: 0)
                if let platform = app.call?.platform(request.room.peerEntry) {
                    PlatformBadge(platform: platform)
                }
            }
            .padding(14).macPanel()
            if let id = conflict.continuation?.invitationID {
                Text("请先确认邀请人和设备。\n接受后，请当面或通过其他可信渠道与对方核对三组安全码。")
                    .lineSpacing(3)
                VStack(alignment: .leading, spacing: 8) {
                    if !showReferences {
                        HStack(spacing: 18) {
                            label("邀请编号", value: id)
                            label("设备指纹", value: request.pin.fingerprint)
                        }
                    }
                    DisclosureGroup(isExpanded: $showReferences) {
                        VStack(spacing: 10) {
                            MacReferenceValue(title: "邀请编号", value: id.hexString, compact: true)
                            MacReferenceValue(title: "设备指纹", value: request.pin.fingerprint.hexString, compact: true)
                        }
                    } label: {
                        Text(showReferences ? "收起编号与指纹" : "查看完整编号与指纹")
                    }
                    .disclosureGroupStyle(MacInnerDisclosureStyle())
                }
            } else if conflict.matches.isEmpty {
                Text("对方正忙。可以先返回房间，稍后再发出邀请。").lineSpacing(3)
            } else {
                Text("先查看核验邀请，再和对方核对编号，选择对应的一份。也可以稍后重新邀请。").lineSpacing(3)
            }
        } action: {
            Button(conflict.continuation == nil ? "重新邀请" : "接受邀请") { proceed(request) }
                .macAction(conflict.continuation == nil ? .neutral : .primary)
                .disabled(app.busy || app.call?.canVerify != true)
                .accessibilityIdentifier("continue-room-verification")
            if conflict.matches.count > 1 {
                Button("查看核验邀请", action: review)
                    .macAction(.primary)
                    .accessibilityIdentifier("review-matching-invitations")
            }
        }
    }
}

private struct MacParticipantTile: View {
    let identity: RoomIdentity
    let ownName: String
    let speaking: Bool
    let audio: RoomAudioStatus?
    var audioDelayed = false
    var platform = ""
    var volume: MemberVolume?
    var duplicateName = false
    let arrangement: MacMemberLayout.Arrangement
    let openDetails: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    private var resolvedPlatform: String {
        identity == .own ? "macos" : platform
    }

    private var activity: some View {
        let customLevel = (volume?.percent ?? 100) != 100
        let showLevelWithStatus = audio == nil && arrangement != .portraits && customLevel
        return HStack(spacing: showLevelWithStatus ? 4 : 6) {
            if audio == nil && arrangement != .portraits {
                HStack(spacing: 5) {
                    if !customLevel && !speaking {
                        Image(systemName: "waveform")
                    }
                    Text("音频未知")
                }
                .foregroundStyle(ChirpTheme.secondary)
                .font(.callout)
                .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.86)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("对方的麦克风与收听状态未知")
                .help("对方的麦克风与收听状态未知")
            } else {
                MacMemberAudioStatus(audio: audio)
            }
            if speaking {
                Image(systemName: "waveform")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ChirpTheme.accent)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                    .accessibilityLabel("正在说话")
            }
            if let volume, customLevel {
                if arrangement == .rows { Spacer(minLength: 0) }
                MemberVolumeLabel(volume: volume)
                    .font(.caption.weight(.semibold))
                    .fixedSize()
                    .padding(.horizontal, showLevelWithStatus ? 5 : 7).padding(.vertical, 3)
                    .background(volume.isMuted ? ChirpTheme.warning.background : ChirpTheme.accentSubtle, in: .capsule)
                    .help("本机收听音量")
            }
        }
    }

    @ViewBuilder private var content: some View {
        if arrangement == .rows {
            HStack(spacing: 10) {
                IdentityAvatar(identity: identity, size: 40, isSpeaking: speaking, showVerifiedBadge: true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .top, spacing: 5) {
                        PlatformBadge(platform: resolvedPlatform, compact: true, subtle: true)
                        VStack(alignment: .leading, spacing: 3) { nameBlock }
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.trailing, 25)
                    if audioDelayed { MemberAudioDelay() }
                    activity
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 11).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: arrangement.minimumHeight)
        } else {
            let grid = arrangement == .grid
            VStack(spacing: grid ? 6 : 10) {
                IdentityAvatar(identity: identity, size: grid ? 52 : 66, isSpeaking: speaking, showVerifiedBadge: true)
                VStack(spacing: 3) { nameBlock }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 34, alignment: .top)
                if audioDelayed { MemberAudioDelay() }
                Spacer(minLength: 0)
                activity
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, grid ? 9 : 14)
            .padding(.top, grid ? 17 : 22).padding(.bottom, grid ? 12 : 16)
            .frame(maxWidth: .infinity, minHeight: arrangement.minimumHeight)
            .overlay(alignment: .topLeading) {
                PlatformBadge(platform: resolvedPlatform, compact: true, subtle: true).padding(11)
            }
        }
    }

    var body: some View {
        content
            .foregroundStyle(ChirpTheme.ink)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(speaking ? ChirpTheme.accentSubtle : ChirpTheme.memberTile)
                    .shadow(color: ChirpTheme.shadow.opacity(speaking ? 0.68 : 0.3), radius: 9, y: 3)
            }
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(speaking ? ChirpTheme.accent
                                  : (hovered && volume != nil ? ChirpTheme.accent.opacity(0.45)
                                     : (contrast == .increased ? ChirpTheme.border : ChirpTheme.separator)),
                                  lineWidth: speaking ? 2 : 0.75)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if let volume {
                    Button(action: openDetails) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(ChirpTheme.secondary.opacity(0.85))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .background { MacHoverHighlight(shape: Circle(), fill: ChirpTheme.hover) }
                    .padding(6)
                    .accessibilityLabel("成员详情")
                    .accessibilityValue(Text(volume.gain, format: .percent))
                    .accessibilityIdentifier("member-playback")
                    .help("查看成员详情、调整音量或发起核验")
                }
            }
            .shadow(color: ChirpTheme.shadow.opacity(0.28), radius: 7, y: 2)
            .onHover { hovered = $0 }
            .onTapGesture { if volume != nil { openDetails() } }
            .privacySensitive()
            .contextMenu {
                if volume != nil {
                    if let label = identity.label, !label.isEmpty {
                        let name = String(label.prefix(16)) + (label.count > 16 ? "…" : "")
                        Button(action: openDetails) {
                            MessageText("查看「\(name)」的成员详情")
                        }
                    } else {
                        Button("成员详情", action: openDetails)
                    }
                }
            }
            .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var nameBlock: some View {
        switch identity {
        case .own:
            Text(verbatim: ownName.isEmpty ? "你" : ownName)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .lineLimit(2)
            Text("本机")
                .font(.caption)
                .foregroundStyle(ChirpTheme.secondary)
        case .pending(let account):
            Text("正在确认房间身份")
                .font(.callout.weight(.semibold))
                .foregroundStyle(ChirpTheme.secondary)
            Text(verbatim: String(account.prefix(6).hexString))
                .font(.caption.monospaced())
                .foregroundStyle(ChirpTheme.secondary)
        case .friend(let label, let fingerprint, _):
            Text(verbatim: label)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .lineLimit(2)
            if duplicateName {
                Text(verbatim: String(fingerprint.prefix(6).hexString))
                    .font(.caption.monospaced())
                    .foregroundStyle(ChirpTheme.secondary)
            }
        case .guest(let name, let fingerprint, _, let isNew):
            if let name, !name.isEmpty {
                Text(verbatim: name)
                    .font(.system(.body, design: .rounded, weight: .semibold))
                    .lineLimit(2)
                Text(isNew ? "新设备 · 未核验" : "未核验")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ChirpTheme.warning.foreground)
                if duplicateName {
                    Text(verbatim: String(fingerprint.prefix(6).hexString))
                        .font(.caption.monospaced())
                        .foregroundStyle(ChirpTheme.secondary)
                }
            } else {
                Text("未核验设备")
                    .font(.system(.body, design: .rounded, weight: .semibold))
                Text(verbatim: String(fingerprint.prefix(6).hexString))
                    .font(.caption.monospaced())
                    .foregroundStyle(ChirpTheme.secondary)
            }
        }
    }
}
#endif

private struct RoomCallControls: View {
    @ObservedObject var call: CallController
    @ObservedObject var audio: CallAudioController
    @ObservedObject var attachments: RoomAttachmentController
    #if os(iOS)
    let compact: Bool
    #endif
    @Binding var chat: Bool
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var confirmLeave = false

    var body: some View {
        #if os(iOS)
        PhoneGridLayout(columns: .singleRow, spacing: 6) {
            microphoneButton
            outputButton
            chatButton
            leaveButton
        }
        .padding(6)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(ChirpTheme.raised)
                .strokeBorder(contrast == .increased ? ChirpTheme.border : ChirpTheme.separator,
                              lineWidth: contrast == .increased ? 1 : 0.5)
                .shadow(color: ChirpTheme.shadow, radius: 8, y: 3)
        }
        .preference(key: PhoneChatCover.self, value: confirmLeave)
        #else
        VStack(spacing: 8) {
            if let notice = audio.volumeNotice {
                MessageLabel(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                HStack(spacing: 0) {
                    microphoneButton
                    separator
                    listeningButton
                    separator
                    chatButton
                }
                .background { groupSurface(ChirpTheme.surfaceSubtle) }

                leaveButton
                    .frame(width: 84)
                    .background { groupSurface(ChirpTheme.danger.background) }
            }
        }
        #endif
    }

    #if os(macOS)
    private func groupSurface(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(color)
            .strokeBorder(contrast == .increased ? ChirpTheme.border : color, lineWidth: 1)
    }

    private var separator: some View {
        ChirpTheme.controlBorder.frame(width: 1, height: 18)
    }

    @ViewBuilder
    private var listeningButton: some View {
        if call.audioInterruption != nil {
            let hint: LocalizedMessage = "音频恢复后，自动播放房间声音。麦克风开关保持不变。"
            Toggle("恢复后收听", isOn: Binding(
                get: { call.listening },
                set: { if $0 != call.listening { call.toggleListening() } }
            ))
            .toggleStyle(.checkbox)
            .font(.body.weight(.medium))
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .messageAccessibilityHint(hint)
            .messageHelp(hint)
            .accessibilityIdentifier("listen-to-call")
        } else {
            let title: LocalizedMessage = call.listening ? "暂停收听" : "恢复收听"
            Button(action: call.toggleListening) {
                control(title, symbol: call.listening ? "speaker.slash" : "speaker.wave.2",
                        shortTitle: call.listening ? "暂停播放" : "继续播放")
            }
            .buttonStyle(MacCallActionStyle(foreground: call.listening ? ChirpTheme.ink : ChirpTheme.warning.foreground))
            .messageAccessibilityLabel(title)
            .messageAccessibilityHint("收听开关只影响本机播放，麦克风静音状态保持不变。")
            .messageHelp(title)
            .accessibilityIdentifier("listen-to-call")
        }
    }

    private var chatButton: some View {
        let title: LocalizedMessage = chat ? "收起聊天" : "展开聊天"
        return Button { chat.toggle() } label: {
            control(title, symbol: chat ? "sidebar.right" : "bubble.left.and.bubble.right")
                .overlay(alignment: .topTrailing) {
                    if !chat && call.chat.unreadCount > 0 {
                        Circle().fill(ChirpTheme.accent).frame(width: 7, height: 7)
                            .padding(7).accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(MacCallActionStyle())
        .messageAccessibilityLabel(title)
        .accessibilityValue(call.chat.unreadCount > 0 ? Text("\(call.chat.unreadCount) 条新消息") : Text(""))
        .messageHelp(title)
        .accessibilityIdentifier("toggle-room-chat")
    }
    #else
    private var chatButton: some View {
        let unreadCount = call.chat.unreadCount
        let title: LocalizedMessage = chat ? "收起聊天" : "聊天"
        return Button { chat.toggle() } label: {
            control(title, symbol: chat ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                .overlay(alignment: .topTrailing) {
                    if unreadCount > 0 && !chat {
                        Text(unreadCount, format: .number)
                            .font(.caption2.bold().monospacedDigit())
                            .dynamicTypeSize(...DynamicTypeSize.large)
                            .foregroundStyle(ChirpTheme.onAccent)
                            .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                            .background(ChirpTheme.accent, in: .capsule)
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(.plain)
        .foregroundStyle(chat ? ChirpTheme.accent : ChirpTheme.ink)
        .messageAccessibilityLabel(title)
        .accessibilityValue(unreadCount > 0 ? Text("\(unreadCount) 条新消息") : Text(""))
        .accessibilityIdentifier("room-chat")
    }
    #endif

    #if os(macOS)
    private var missingPermission: Bool {
        !call.wantsMicrophone && call.error?.code == ClientErrorCode.microphonePermissionRequired.rawValue
    }
    #endif

    private var microphoneButton: some View {
        Button { [wasMuted = !call.wantsMicrophone] in
            // A delayed tap on Mute must never reopen a microphone muted elsewhere.
            if !wasMuted { call.muteIfNeeded() }
            else if !call.wantsMicrophone { call.toggleMicrophone() }
        } label: {
            let caption: LocalizedMessage = call.openingOnEntry ? "取消开麦" : (call.isMuted ? "开麦" : "静音")
            #if os(macOS)
            let symbol = missingPermission ? "mic.badge.xmark" : call.wantsMicrophone ? "mic.slash.fill" : "mic.fill"
            control(missingPermission ? "重试开麦" : caption, symbol: symbol, busy: call.isChangingMicrophone,
                    shortTitle: call.openingOnEntry ? "取消" : nil)
            #else
            let symbol = call.wantsMicrophone ? "mic.fill" : "mic.slash.fill"
            control(caption, symbol: symbol, busy: call.isChangingMicrophone,
                    shortTitle: call.openingOnEntry ? "取消" : nil)
            #endif
        }
        #if os(macOS)
        .buttonStyle(MacCallActionStyle(foreground: missingPermission ? ChirpTheme.warning.foreground :
                                        call.wantsMicrophone ? ChirpTheme.accent : ChirpTheme.ink))
        #else
        .buttonStyle(ChirpButtonStyle(shape: controlShape, tone: call.wantsMicrophone ? .primary : .neutral))
        #endif
        .disabled(!call.canToggleMicrophone)
        #if os(macOS)
        .messageAccessibilityLabel(missingPermission ? "重试开麦" : call.openingOnEntry ? "取消开麦" : call.isMuted ? "开启麦克风" : "关闭麦克风")
        .messageAccessibilityValue(call.microphoneDescription)
        .messageHelp(missingPermission ? "允许 Chirp 使用麦克风后，点此重试。" :
                     call.openingOnEntry ? "取消开麦" : call.isMuted ? "开启麦克风" : "关闭麦克风")
        #else
        .messageAccessibilityLabel(call.openingOnEntry ? "取消开麦" : (call.isMuted ? "开启麦克风" : "关闭麦克风"))
        .messageAccessibilityValue(call.microphoneDescription)
        .messageHelp(call.openingOnEntry ? "取消开麦" : (call.isMuted ? "开启麦克风" : "关闭麦克风"))
        #endif
        .accessibilityIdentifier("room-microphone")
    }

    private var leaveButton: some View {
        Button(role: .destructive) {
            if call.chat.messages.isEmpty && call.chat.draft.isEmpty && !attachments.isSending && attachments.unpublished.isEmpty {
                call.leave()
            } else {
                confirmLeave = true
            }
        } label: {
            control("离开", symbol: "phone.down.fill")
        }
        #if os(macOS)
        .buttonStyle(MacCallActionStyle(foreground: ChirpTheme.danger.foreground))
        #else
        .buttonStyle(ChirpButtonStyle(shape: controlShape, tone: .quietDanger))
        #endif
        .accessibilityLabel("离开房间")
        .messageHelp("离开房间")
        .accessibilityIdentifier("leave-room")
        #if os(macOS)
        .sheet(isPresented: $confirmLeave) {
            MacLeaveRoomSheet { call.leave() }
        }
        #else
        .chirpConfirmation("离开房间", isPresented: $confirmLeave) {
            Button("离开房间", role: .destructive) { call.leave() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("离开会停止传输，清空本机的聊天记录、草稿和附件缓存。\n已另存的文件会保留。")
        }
        #endif
    }

    #if os(iOS)
    private var controlShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
    }

    private var outputButton: some View {
        Group {
            if let next = audio.devices.alternateBuiltInOutput {
                let action: LocalizedMessage = next == .speaker ? "切到扬声器" : "切到听筒"
                Button {
                    Task { await call.switchOutput(to: next) }
                } label: {
                    control(action, symbol: next == .speaker ? "speaker.wave.2.fill" : "iphone",
                            busy: audio.isChangingDevice, shortTitle: next == .speaker ? "扬声器" : "听筒")
                }
                .buttonStyle(.plain)
                .messageAccessibilityLabel(action)
            } else {
                // Give the native picker the whole dock target, using the same
                // icon size and caption as the other controls.
                control("输出设备", symbol: "airplayaudio", shortTitle: "输出")
                    .accessibilityHidden(true)
                    .overlay { CallAudioRoutePicker(showsSystemIcon: false).accessibilityLabel("输出设备") }
            }
        }
        .foregroundStyle(ChirpTheme.ink)
        .disabled(!audio.isAvailable || audio.hasPendingWork || call.isChangingAudioPreset || call.isChangingMicrophone)
        .messageAccessibilityValue(audio.devices.outputTitle)
        .accessibilityIdentifier("room-audio-output")
        .task { await audio.refresh() }
    }
    #endif

    private func control(_ caption: LocalizedMessage, symbol: String, busy: Bool = false,
                         shortTitle: LocalizedMessage? = nil) -> some View {
        #if os(macOS)
        HStack(spacing: 6) {
            if busy { ProgressView().controlSize(.small) }
            else { Image(systemName: symbol).font(.system(size: 15, weight: .medium)) }
            MessageText(shortTitle ?? caption)
                .font(.body.weight(.medium))
        }
        .fixedSize()
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 44)
        #else
        VStack(spacing: compact ? 1 : 3) {
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: symbol) }
            }
            .font(.body.weight(.medium))
            .frame(height: compact ? 20 : 22)
            MessageText(shortTitle ?? caption)
                .font(.caption.weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.85)
        }
        .padding(4)
        .frame(maxWidth: .infinity, minHeight: compact ? 44 : 52, maxHeight: .infinity)
        .contentShape(controlShape)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityShowsLargeContentViewer { MessageLabel(caption, systemImage: symbol) }
        #endif
    }
}

#if os(macOS)
struct MacLeaveRoomSheet: View {
    let leave: () -> Void

    var body: some View {
        MacDecisionSheet(title: "离开房间？", symbol: "phone.down.fill", tone: ChirpTheme.danger) {
            Text("离开会停止传输，清空本机的聊天记录、草稿和附件缓存。")
                .lineSpacing(3)
            Label("已另存的文件会保留。", systemImage: "folder.fill")
                .foregroundStyle(ChirpTheme.secondary)
        } action: {
            Button("离开房间", role: .destructive, action: leave)
                .macAction(.danger)
                .accessibilityIdentifier("confirm-leave-room")
        }
    }
}

private struct MacCallActionStyle: ButtonStyle {
    var foreground = ChirpTheme.ink
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        let opacity = configuration.isPressed ? 0.19 : hovered ? 0.14 : 0
        configuration.label
            .foregroundStyle(enabled ? foreground : ChirpTheme.disabledForeground)
            .background { shape.fill(foreground.opacity(enabled ? opacity : 0)).padding(3) }
            .contentShape([.interaction, .focusEffect], shape)
            .onHover { hovered = $0 }
    }
}
#endif
