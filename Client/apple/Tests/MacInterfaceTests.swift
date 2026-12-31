#if os(macOS) && !SWIFT_PACKAGE
import AppKit
import let Carbon.HIToolbox.kVK_ANSI_KeypadEnter
import let Carbon.HIToolbox.kVK_Return
import ChirpMLS
import SwiftUI
import Testing
@testable import Chirp

/// These checks need the hosted application, which owns the SwiftUI views.
@MainActor @Suite(.serialized) struct MacInterfaceTests {
    @Test func confirmedDecisionOnlyRemovesTheReviewedApplication() throws {
        func application(_ id: String) throws -> AdminApplication {
            try AdminApplication(.map([
                "state": .text("pending"), "kind": .text("recover"), "name": .text("江月"),
                "request": .text(String(repeating: id, count: 64)),
                "account": .bytes(Data(repeating: 1, count: 32)),
                "fingerprint": .text(String(repeating: "a", count: 96))
            ]))
        }
        let reviewed = try application("1")
        let newer = try application("2")
        var pending = [reviewed, newer]
        AdminTarget.registration(open: false).removeConfirmedRequest(from: &pending)
        #expect(pending == [reviewed, newer])
        AdminTarget.application(reviewed).removeConfirmedRequest(from: &pending)
        #expect(pending == [newer])
    }

    @Test func licenseFormattingPreservesTextAndCaseInsensitiveMatches() {
        let text = "aead 1.0 — MIT\nSource: https://example.test/AEAD\n\n包名 2.0\nhttps://example.test/🌊"
        let formatted = LicenseView.macNotice(text, query: "Aead")
        #expect(String(formatted.characters).utf8.elementsEqual(text.utf8))
        let hits = formatted.runs.compactMap { run -> String? in
            guard run.backgroundColor != nil else { return nil }
            return String(formatted[run.range].characters)
        }
        #expect(hits == ["aead", "AEAD"])
        let heading = formatted.runs.first { String(formatted[$0.range].characters) == "包名 2.0" }
        #expect(heading?.inlinePresentationIntent == .stronglyEmphasized)
        let entry = "Package 1.0\nhttps://example.test\n\n"
        #expect(LicenseNotices.pages(entry + entry, size: entry.count + 13) == [entry, entry])
    }

    @Test(arguments: ["zh-Hans", "en"])
    func menuBarPanelRoutesItsFourActions(language: String) throws {
        let app = ApplicationSession(savedInvite: "")
        var actions = [MacMenuAction]()
        let panel = MacMenuBarPanel(app: app) { actions.append($0) }
            .environment(\.locale, Locale(identifier: language))
        let host = NSHostingView(rootView: panel)
        let size = host.fittingSize
        #expect(size.width == 308 && size.height <= 220)
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        try click(CGPoint(x: size.width / 2, y: 66), in: window)
        for x in [55, 154, 253] {
            try click(CGPoint(x: x, y: 24), in: window)
        }
        #expect(actions == [.open, .settings, .about, .quit])
    }

    @Test func menuBarCallSummaryLeavesTheMicrophoneAndListeningAlone() async throws {
        try await withSoloChatRoom { call, _ in
            let app = ApplicationSession(savedInvite: "")
            let summary = MacMenuCallSummary(call: call, app: app).frame(width: 276)
            let host = NSHostingView(rootView: summary)
            let window = showWindow(host, size: host.fittingSize)
            defer { window.orderOut(nil) }
            let status = CGPoint(x: 94, y: 10)
            call.toggleMicrophone()
            try await wait { call.isMicrophoneEnabled && !call.isChangingMicrophone }
            try click(status, in: window)
            #expect(!call.isMuted && call.listening)
            call.muteForWindowClose()
            try await wait { call.isMuted && !call.isChangingMicrophone }
            try click(status, in: window)
            #expect(call.isConnected && call.isMuted && call.listening)
        }
    }

    @Test func menuBarTracksThePendingJoinAcrossWindowClose() async throws {
        let app = ApplicationSession(savedInvite: "")
        #expect(MacMenuAction.primary(in: app) == .open)
        for _ in 0..<2 {
            app.run(joiningRoom: "lobby") { try await Task.sleep(for: .seconds(30)) }
            let attempt = try #require(app.roomJoin)
            #expect(!attempt.startMuted)
            #expect(MacMenuAction.primary(in: app) == .progress)
            app.mainWindowClosed()
            #expect(app.roomJoin?.startMuted == true)
            #expect(app.roomJoin == attempt)
            app.cancelJoin(attempt)
            try await wait { !app.busy }
            #expect(MacMenuAction.primary(in: app) == .open)
        }
    }

    @Test func mainWindowDefaultSize() {
        #expect(MacWorkspace.initial == CGSize(width: 1130, height: 750))
    }

    @Test(arguments: [true, false])
    func quitCancelsPendingRoomWorkAndRepliesOnce(evenIfServerStalls: Bool) async throws {
        let delegate = ChirpAppDelegate()
        let session = ApplicationSession(savedInvite: "")
        delegate.session = session
        var replies = 0
        #expect(delegate.prepareToQuit { replies += 1 } == .terminateNow)

        var release: CheckedContinuation<Void, Never>?
        var cancelled = false
        session.run(joiningRoom: "lobby") {
            await withCheckedContinuation { release = $0 }
            cancelled = Task.isCancelled
        }
        try await wait { release != nil }
        defer { release?.resume() }
        #expect(delegate.prepareToQuit(within: evenIfServerStalls ? .milliseconds(50) : .seconds(5)) {
            replies += 1
        } == .terminateLater)
        #expect(delegate.prepareToQuit { replies += 1 } == .terminateLater)
        if evenIfServerStalls {
            try await wait { replies == 1 }
            #expect(session.busy)
        }
        release?.resume()
        release = nil
        try await wait { !session.busy && replies == 1 }
        #expect(cancelled && session.roomJoin == nil)
    }

    @Test(arguments: ["zh-Hans", "en"])
    func roomCoverSummaryFitsBesideTheIllustration(language: String) throws {
        let room = try LobbyRoom(.map(lobbyRoomFields(admitted: 8, waiting: 2, mine: true)))
        let view = RoomOccupancy(room: room).environment(\.locale, Locale(identifier: language))
        let minimumCover = MacWorkspace.minimum.width - MacWorkspace.sidebar.upperBound - 48
        let column = (minimumCover * 0.61) - 48
        let size = NSHostingView(rootView: view.fixedSize()).fittingSize
        #expect(size.height > 0 && size.width <= column)
    }

    @Test(arguments: ["zh-Hans", "en"])
    func memberVolumeActionsUseTheDisplayedLevel(language: String) throws {
        var volume = MemberVolume()
        for level in [175.0, 0] {
            volume.set(level)
            var changes = [Double]()
            let controls = MemberVolumeControls(volume: volume, listening: level > 0) { changes.append($0) }
                .environment(\.locale, Locale(identifier: language))
            let host = NSHostingView(rootView: controls.frame(width: 420))
            let window = showWindow(host, size: host.fittingSize)
            defer { window.orderOut(nil) }
            // Mute sits beside the heading. Reset follows the slider.
            try click(CGPoint(x: host.bounds.width - 40, y: host.bounds.height - 15), in: window)
            try click(CGPoint(x: host.bounds.width - 36, y: host.bounds.height - 54), in: window)
            #expect(changes == [level == 0 ? 175 : 0, 100])
        }
    }

    @Test(arguments: ["zh-Hans", "en"])
    func roomDetailsFitTheRosterAndKeepVerificationBoundToTheMember(language: String) async throws {
        try await withSoloChatRoom { call, join in
            let app = ApplicationSession(savedInvite: "")
            var actions = [RoomDetail.Next]()
            @MainActor func host(_ detail: RoomDetail) -> NSView {
                let panel = RoomSecurityPanel(app: app, call: call, detail: detail) { actions.append($0) }
                    .environment(app).environment(\.locale, Locale(identifier: language))
                return NSHostingView(rootView: panel)
            }
            let solo = host(.security).fittingSize
            try await join()
            try await wait { call.security.level == .verified }
            let target = try #require(call.verificationTargets.first)
            let overview = host(.security).fittingSize
            let member = host(.member(target.peerEntry.hexString))
            let size = member.fittingSize
            #expect(solo.height < overview.height && overview.height < 500)
            #expect(size.width == overview.width && size.width <= 540 && size.height < 500)
            let window = showWindow(member, size: size)
            defer { window.orderOut(nil) }
            // Verified members have the playback controls above verification.
            // Aim at the first row of the last card, above the device disclosure.
            try click(CGPoint(x: size.width - 78, y: 106), in: window)
            try #require(actions.count == 1)
            guard case .start(let request) = actions[0] else { Issue.record("Expected verification"); return }
            #expect(request.room == target && request.invitationID == nil)
        }
    }

    @Test(arguments: ["zh-Hans", "en"])
    func rotationDetailsWrapInThePopover(language: String) throws {
        let info = try confirmingRotationFixture()
        let panel = RoomRotationDetails(status: .current(info, seconds: 0))
            .environment(\.locale, Locale(identifier: language))
        let changing = NSHostingView(rootView: panel.frame(width: MacRotationPopover.width)).fittingSize
        let scheduled = try scheduledRotationFixture()
        let next = RoomRotationDetails(status: .current(scheduled, seconds: 38))
            .environment(\.locale, Locale(identifier: language))
        let resting = NSHostingView(rootView: next.frame(width: MacRotationPopover.width)).fittingSize
        for (sample, expected) in [(scheduled, resting), (info, changing)] {
            for state in [RoomRotationStatus.updating(sample, seconds: 1), .updating(sample, seconds: nil)] {
                let during = RoomRotationDetails(status: state).environment(\.locale, Locale(identifier: language))
                #expect(NSHostingView(rootView: during.frame(width: MacRotationPopover.width)).fittingSize == expected)
            }
        }
        #expect(resting.height > 0 && resting.height < changing.height)
        #expect(changing.height <= MacRotationPopover.maxHeight && resting.height <= 310)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func sidebarLabelKeepsItsColorsWhenSelectionGainsFocus(scheme: ColorScheme) throws {
        let row = Label {
            VStack {
                Text(verbatim: "Chirp")
                Text(verbatim: "2").foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: "person.2") }
        .labelStyle(MacSidebarLabel())
        .background(ChirpTheme.selectedBackground)
        .environment(\.colorScheme, scheme)

        func rendered(_ prominence: BackgroundProminence) throws -> Data {
            let renderer = ImageRenderer(content: row.environment(\.backgroundProminence, prominence))
            return try #require(renderer.cgImage?.dataProvider?.data as Data?)
        }
        let unfocused = try rendered(.standard)
        let focused = try rendered(.increased)
        #expect(focused == unfocused)
    }

    @Test func callShortcutOnlyAppearsOutsideItsRoom() {
        typealias Placement = MacCallShortcutPlacement
        for columns: NavigationSplitViewVisibility in [.automatic, .all, .detailOnly] {
            #expect(Placement(roomID: nil, selection: .friends, columns: columns) == .hidden)
            #expect(Placement(roomID: "a", selection: .room("a"), columns: columns) == .hidden)
            for selection: MacDestination in [.friends, .account, .admin, .room("b")] {
                let expected: Placement = columns == .detailOnly ? .detail : .sidebar
                #expect(Placement(roomID: "a", selection: selection, columns: columns) == expected)
            }
        }
    }

    @Test func callShortcutWrapsWarningsButKeepsLongRoomNamesOnOneLine() {
        func height(_ title: String, _ status: CallShortcutStatus) -> CGFloat {
            let button = MacCallReturnButton(title: title, status: status, unreadCount: 12) {}
            return NSHostingView(rootView: button.frame(width: 196)).fittingSize.height
        }
        let joined = CallShortcutStatus.connected(muted: false)
        let longName = String(repeating: "Reading group ", count: 8)
        #expect(height(longName, joined) == height("Lobby", joined))
        #expect(height(longName, .attention("Listening is paused. Your microphone is still on.")) > height(longName, joined))
    }

    @Test func fieldsAndActionsHaveRoomForKeyboardAndPointerUse() {
        let field = NSHostingView(rootView: SecureField("Password", text: .constant(""))
            .chirpInput(isFocused: false) {}.frame(width: 240))
        let button = NSHostingView(rootView: Button("Join") {}.chirpPrimaryAction())
        #expect(field.fittingSize.height >= 38)
        let secondary = NSHostingView(rootView: Button("Edit") {}.macSecondaryAction())
        let destructive = NSHostingView(rootView: Button("Clear") {}.macDestructiveAction())
        let cancel = NSHostingView(rootView: Button("Cancel", role: .cancel) {}.macStandardAction())
        let compact = NSHostingView(rootView: Button("Copy") {}.macAction(.neutral, compact: true))
        let disabled = NSHostingView(rootView: Button("Save") {}.chirpPrimaryAction().disabled(true))
        #expect(button.fittingSize.height >= 36)
        for height in [cancel.fittingSize.height, secondary.fittingSize.height,
                       destructive.fittingSize.height, disabled.fittingSize.height] {
            #expect(height == button.fittingSize.height)
        }
        #expect(compact.fittingSize.height >= 28)
        #expect(compact.fittingSize.height < button.fittingSize.height)
    }

    @Test(arguments: ["zh-Hans", "en"])
    func friendCategoriesHaveEqualClickAreas(language: String) throws {
        var blocked = false
        let tabs = FriendCategories(blacklist: Binding(get: { blocked }, set: { blocked = $0 }))
            .environment(\.locale, Locale(identifier: language))
            .frame(width: 336)
        let host = NSHostingView(rootView: tabs)
        let size = host.fittingSize
        #expect(size.height == 44)
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        for inset in [20.0, 130.0] {
            try click(CGPoint(x: size.width - inset, y: size.height / 2), in: window)
            #expect(blocked)
            try click(CGPoint(x: inset, y: size.height / 2), in: window)
            #expect(!blocked)
        }
    }

    @Test(arguments: ["zh-Hans", "en"], [false, true])
    func adminCategoriesFitTheFormAndRespectBusyState(language: String, busy: Bool) throws {
        for width in [MacWorkspace.minimum.width - MacWorkspace.sidebar.upperBound - 80, 840] {
            var selection = AdminTab.requests
            let picker = AdminCategories(tab: Binding(get: { selection }, set: { selection = $0 }), pendingCount: 12)
                .environment(\.locale, Locale(identifier: language))
                .disabled(busy)
                .frame(width: width)
            let host = NSHostingView(rootView: picker)
            let size = host.fittingSize
            #expect(size.height == 44)
            let window = showWindow(host, size: size)
            defer { window.orderOut(nil) }
            let tabs: [AdminTab] = [.requests, .rooms, .members, .maintenance]
            for index in [1, 2, 3, 0] {
                let x = width * (CGFloat(index) + 0.5) / CGFloat(tabs.count)
                try click(CGPoint(x: x, y: size.height / 2), in: window)
                #expect(selection == (busy ? .requests : tabs[index]))
            }
        }
    }

    @Test(arguments: ["zh-Hans", "en"], [false, true])
    func emptyFriendDirectoryStaysCentered(language: String, blocked: Bool) async throws {
        for width in [400.0, 864.0] {
            let size = CGSize(width: width, height: 420)
            let empty = FriendsEmptyState(blacklist: blocked, inRoom: false, browseRooms: {}, manageDevices: {})
                .environment(\.locale, Locale(identifier: language))
                .environment(\.colorScheme, .light)
                .scrollIndicators(.hidden)
                .foregroundStyle(.black)
                .background(.white)
            let host = NSHostingView(rootView: empty)
            let window = showWindow(host, size: size)
            defer { window.orderOut(nil) }
            await Task.yield()
            host.displayIfNeeded()

            // Measure the rendered content, not the expanding ScrollView's frame.
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            let scale = CGFloat(image.pixelsWide) / width
            var left = image.pixelsWide, right = 0
            for y in stride(from: 0, to: image.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: image.pixelsWide, by: 4) {
                    if let color = image.colorAt(x: x, y: y), color.greenComponent < 0.75 {
                        left = min(left, x)
                        right = max(right, x)
                    }
                }
            }
            let contentWidth = CGFloat(right - left) / scale
            let midpoint = CGFloat(left + right) / (2 * scale)
            #expect(contentWidth > 100 && contentWidth < 350)
            #expect(abs(midpoint - width / 2) <= 5)
        }
    }

    @Test(arguments: ["gearshape", "arrow.clockwise", "info.circle", "externaldrive"])
    func toolbarIconsKeepOneSquareAndACircularTarget(symbol: String) throws {
        var presses = 0
        let button = Button("Settings", systemImage: symbol) { presses += 1 }
            .buttonStyle(MacToolbarIconStyle())
        let host = NSHostingView(rootView: button)
        let size = host.fittingSize
        #expect(size == CGSize(width: 36, height: 36))
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        for x in [1, size.width - 1] {
            for y in [1, size.height - 1] {
                try click(CGPoint(x: x, y: y), in: window)
                #expect(presses == 0)
            }
        }
        try click(CGPoint(x: size.width / 2, y: size.height / 2), in: window)
        #expect(presses == 1)
    }

    @Test(arguments: [true, false])
    func formDisclosureTracksTheEntireHeaderAndRespectsDisabledState(enabled: Bool) throws {
        var expanded = false
        var invoked = false
        let host = NSHostingView(rootView: ChirpForm {
            Section {
                DisclosureGroup("Account ID", isExpanded: Binding(get: { expanded }, set: { expanded = $0 })) {
                    Button("Remove", role: .destructive) { invoked = true }.macDestructiveAction()
                }
            }
        }.disabled(!enabled))
        let window = showWindow(host, size: CGSize(width: 400, height: 250))
        defer { window.orderOut(nil) }
        for x in [65, 220, 355] {
            let before = expanded
            try click(CGPoint(x: x, y: 201), in: window)
            #expect(expanded == (enabled ? !before : before))
            #expect(!invoked)
        }
    }

    @Test func invitePasteOnlyAcceptsAnEntireConnectionCode() {
        let invite = v6Invite()
        #expect(MacConnectionEditor.pastedInvite(" \n\(invite)\t") == invite)
        #expect(MacConnectionEditor.pastedInvite(nil) == nil)
        #expect(MacConnectionEditor.pastedInvite("https://example.org") == nil)
        #expect(MacConnectionEditor.pastedInvite("\(invite)\n\(invite)") == nil)
    }

    @Test(arguments: ["zh-Hans", "en"])
    func accountDeletionRequiresAcknowledgement(language: String) async throws {
        var submissions = 0
        let view = AccountDeletionSheet(name: "Robin", server: "https://friends.example",
                                        account: String(repeating: "cab3", count: 16)) {
            submissions += 1
            throw ClientFailure(.lastAdministrator)
        }
        .environment(\.locale, Locale(identifier: language))
        .environment(\.colorScheme, language == "en" ? .dark : .light)
        .background(ChirpTheme.raised)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        #expect(size.width == 470)
        #expect(size.height <= 560)
        let window = showWindow(host, size: size)
        window.appearance = NSAppearance(named: language == "en" ? .darkAqua : .aqua)
        defer { window.orderOut(nil) }
        await Task.yield()
        host.displayIfNeeded()
        let confirm = CGPoint(x: size.width - 84, y: 31)
        try click(confirm, in: window)
        await Task.yield()
        #expect(submissions == 0)
        // A failed deletion requires a fresh acknowledgement.
        try click(CGPoint(x: 32, y: 96), in: window)
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        try click(confirm, in: window)
        try await Task.sleep(for: .milliseconds(80))
        #expect(submissions == 1)
        try click(confirm, in: window)
        await Task.yield()
        #expect(submissions == 1)
    }

    #if CHIRP_DIRECT_UPDATES
    @Test(arguments: ["zh-Hans", "en"], [400.0, 564.0, 760.0])
    func checkForUpdatesBesideTheVersion(language: String, width: CGFloat) async throws {
        let updates = MacReleaseChecker { ClientVersion() }
        let form = ChirpForm { AboutChirpSection() }
            .environment(updates)
            .environment(\.locale, Locale(identifier: language))
            .environment(\.colorScheme, language == "en" ? .dark : .light)
        let host = NSHostingView(rootView: form)
        let window = showWindow(host, size: CGSize(width: width, height: 260))
        defer { window.orderOut(nil) }
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        // The compact button sits in the same row as the app icon.
        try click(CGPoint(x: width - 68, y: 212), in: window)
        try #require(updates.checkingManually)
        await updates.pending?.value
        #expect(updates.notice == .current)
    }

    @Test(arguments: ["zh-Hans", "en"])
    func onlyNewerVersionsOfferAnExplicitDownload(language: String) throws {
        let locale = Locale(identifier: language)
        let english = language == "en"
        #expect(MacUpdatePrompt.actionTitle(checking: false, locale: locale) == (english ? "Check for Updates" : "检查更新"))
        let prompt = MacUpdatePrompt(notice: .available("2027.1.1 (12)"))
        let alert = prompt.alert(locale: locale)
        #expect(alert.messageText == (english ? "Update Available" : "检查到新版本"))
        #expect(alert.informativeText.hasPrefix("Chirp 2027.1.1 (12)"))
        #expect(alert.informativeText.contains("macOS"))
        try #require(alert.buttons.count == 2)
        #expect(alert.buttons[0].title == (english ? "Open Download Page" : "前往下载页"))
        #expect(alert.buttons[0].keyEquivalent.isEmpty)
        #expect(alert.buttons[1].keyEquivalent == "\u{1b}")
        for notice in [MacReleaseChecker.Notice.current, .failed] {
            let other = MacUpdatePrompt(notice: notice).alert(locale: locale)
            #expect(other.buttons.map(\.title) == [english ? "Close" : "关闭"])
        }
    }

    @Test func checkForUpdatesIsInTheAppMenu() throws {
        let appMenu = try #require(NSApp.mainMenu?.items.first?.submenu)
        let locale = AppLanguage.load().locale
        let about: LocalizedMessage = "关于 Chirp"
        let index = try #require(appMenu.items.firstIndex { $0.title == about.localized(in: locale) })
        try #require(index + 1 < appMenu.items.count)
        #expect(appMenu.items[index + 1].title == MacUpdatePrompt.actionTitle(checking: false, locale: locale))
    }

    @Test func updatePromptPreservesLoginSettingsAndOnlyOpensThePageOnRequest() async throws {
        let window = showWindow(NSView(), size: MacWorkspace.initial)
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 564, height: 590),
                                styleMask: [.titled], backing: .buffered, defer: false)
        window.beginSheet(settings, completionHandler: nil)
        defer { window.endSheet(settings); window.orderOut(nil) }
        var opened = [URL]()
        for response in [NSApplication.ModalResponse.alertSecondButtonReturn, .alertFirstButtonReturn] {
            var dismissed = false
            MacUpdatePrompt(notice: .available("2027.1.1 (12)")).present(in: window, open: { opened.append($0) }) {
                dismissed = true
            }
            try await wait { settings.attachedSheet != nil }
            let prompt = try #require(settings.attachedSheet)
            #expect(opened.isEmpty)
            settings.endSheet(prompt, returnCode: response)
            try await wait { dismissed && settings.attachedSheet == nil }
            #expect(window.attachedSheet === settings)
        }
        #expect(opened == [MacReleaseFeed.downloadPage])
    }
    #endif

    @Test(arguments: ["zh-Hans", "en"], [400.0, 564.0, 760.0])
    func projectAndPrivacyLinksOpenOnGitHub(language: String, width: CGFloat) throws {
        var opened = [URL]()
        let host = NSHostingView(rootView: ChirpForm { AboutChirpSection() }
            #if CHIRP_DIRECT_UPDATES
            .environment(MacReleaseChecker())
            #endif
            .environment(\.locale, Locale(identifier: language))
            .environment(\.colorScheme, language == "en" ? .dark : .light)
            .environment(\.openURL, OpenURLAction { url in
                opened.append(url)
                return .handled
            }))
        let window = showWindow(host, size: CGSize(width: width, height: 260))
        defer { window.orderOut(nil) }
        // Clicking the space between the label and the trailing icon should open each link.
        try click(CGPoint(x: width / 2, y: 140), in: window)
        try click(CGPoint(x: width - 100, y: 91), in: window)
        #expect(opened.map(\.absoluteString) == [
            "https://github.com/YouZiFeiLe/Chirp",
            "https://github.com/YouZiFeiLe/Chirp/blob/main/PRIVACY.md",
        ])
    }

    @Test(arguments: ["zh-Hans", "en"])
    func aboutWindowOpensTheSameLinksAsSettings(language: String) throws {
        var opened = [URL]()
        let host = NSHostingView(rootView: MacAboutView()
            .environment(\.locale, Locale(identifier: language))
            .environment(\.openURL, OpenURLAction { url in
                opened.append(url)
                return .handled
            }))
        let size = host.fittingSize
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        try click(CGPoint(x: size.width / 2, y: 115), in: window)
        try click(CGPoint(x: size.width / 2, y: 57), in: window)
        #expect(opened == [ChirpProject.repositoryURL, ChirpProject.privacyURL])
    }

    @Test(arguments: ["zh-Hans", "en"])
    func joiningKeepsTheCancelActionBelowProgressAtNarrowWidths(language: String) {
        let joining = RoomJoinControls(call: nil, cancelling: false, cancel: {})
            .environment(\.locale, Locale(identifier: language))
        let wide = NSHostingView(rootView: joining.frame(width: 580))
        let narrow = NSHostingView(rootView: joining.frame(width: 202))
        #expect(narrow.fittingSize.height > wide.fittingSize.height + 15)
    }

    @Test(arguments: [kVK_Return, kVK_ANSI_KeypadEnter])
    func chatReturnSendsOnceAndLeavesCompositionToTheInputMethod(keyCode: Int) throws {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true))
        let character = try #require(NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.first)
        try #require(RoomChatComposer.returnKeys.contains(KeyEquivalent(character)))
        let keyModifiers: EventModifiers = event.flags.contains(.maskNumericPad) ? .numericPad : []

        let editor = NSTextView()
        editor.string = "等你"
        var sent = [String]()
        func press(_ modifiers: EventModifiers = []) {
            _ = RoomChatComposer.handleReturn(modifiers: keyModifiers.union(modifiers), editor: editor) {
                sent.append(editor.string)
            }
        }

        editor.setMarkedText("lai", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 2, length: 0))
        try #require(editor.hasMarkedText())
        press()
        press(.shift)
        #expect(sent.isEmpty && editor.hasMarkedText() && editor.string == "等你lai")
        editor.insertText("来", replacementRange: editor.markedRange())
        try #require(!editor.hasMarkedText())
        press(.command)
        press(.option)
        press(.control)
        #expect(sent.isEmpty && editor.string == "等你来")
        press(.shift)
        #expect(sent.isEmpty && editor.string == "等你来\n")
        press()
        #expect(sent == ["等你来\n"])
    }

    #if DEBUG
    private func findEditor(in view: NSView) -> NSView? {
        if let text = view as? NSTextView, text.isEditable { return text }
        if let field = view as? NSTextField, field.isEditable { return field }
        for child in view.subviews {
            if let editor = findEditor(in: child) { return editor }
        }
        return nil
    }

    @Test(arguments: ["zh-Hans", "en"])
    func inviteActionsKeepTheirPositionWhileEditing(language: String) async throws {
        var invite = ""
        var scanHits = 0
        var imageHits = 0
        let view = MacConnectionEditor(invite: Binding(get: { invite }, set: { invite = $0 }),
                                       scan: { scanHits += 1 }, chooseImage: { imageHits += 1 })
            .environment(\.locale, Locale(identifier: language))
            .frame(width: 380)
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        let scan = CGPoint(x: size.width / 4, y: 19)
        let image = CGPoint(x: 3 * size.width / 4, y: 19)
        try click(scan, in: window)
        try click(image, in: window)
        #expect(scanHits == 1 && imageHits == 1)
        let input = try #require(findEditor(in: host))
        try #require(window.makeFirstResponder(input))
        let editor = try #require(window.firstResponder as? NSTextView)
        let code = v6Invite()
        for value in ["x", "   ", "", code] {
            editor.selectAll(nil)
            editor.insertText(value, replacementRange: editor.selectedRange())
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize == size)
            #expect(invite.isEmpty)
        }
        try click(scan, in: window)
        try click(image, in: window)
        #expect(scanHits == 2 && imageHits == 2)
        let field = input.convert(input.bounds, to: nil)
        try click(CGPoint(x: size.width - 21, y: field.midY), in: window)
        try await wait { invite == code }
    }

    @Test(arguments: [true, false])
    func loginActionsKeepSeparateTargetsWhenStacked(stacked: Bool) throws {
        let width: CGFloat = stacked ? 160 : 380
        var clicks = [String]()
        let actions = LoginActions {
            Button { clicks.append("cancel") } label: { Text("Cancel").frame(width: 84) }.macStandardAction()
            Button { clicks.append("continue") } label: { Text("Continue").frame(width: 84) }.macAction(.teal)
        }
        let host = NSHostingView(rootView: actions.frame(width: width))
        let size = host.fittingSize
        #expect(stacked ? size.height >= 82 : size.height == 36)
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        try click(CGPoint(x: width - 50, y: 18), in: window)
        try click(CGPoint(x: width - (stacked ? 50 : 174), y: size.height - 18), in: window)
        #expect(clicks == ["continue", "cancel"])
    }

    @Test(arguments: ["zh-Hans", "en"])
    func applicationStatusLeavesRoomForIdentityDetails(language: String) throws {
        let core = try v6Core()
        var device = try v6Device(core)
        device.application = .init(id: String(repeating: "ab", count: 32), name: String(repeating: "Robin ", count: 12) + "River")
        let identity = try LoginIdentity(device, core: core, pending: true)
        var opened = false
        let row = PendingIdentityRow(identity: identity, state: .pending) {
            Button { opened = true } label: {
                Image(systemName: "info.circle").frame(width: 28, height: 28).contentShape(.circle)
            }.buttonStyle(.plain)
        }
        .environment(\.locale, Locale(identifier: language))
        .frame(width: 348)
        let host = NSHostingView(rootView: row)
        let size = host.fittingSize
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        #expect(size.height == 46)
        try click(CGPoint(x: size.width - 14, y: size.height / 2), in: window)
        #expect(opened)
    }

    @Test(arguments: [Enrollment.Receipt.State.pending, .approved, .rejected])
    func applicationLookupPresentsTheFreshResult(state: Enrollment.Receipt.State) async throws {
        struct Picker: View {
            let app: ApplicationSession
            let target: LoginTarget
            let check: @MainActor (LoginTarget?) async throws -> ApplicationSession.ApplicationStatus
            @State private var request: ApplicationProgressSheet.Request?

            var body: some View {
                Button { request = .init(target: target) } label: {
                    Text("Check").frame(width: 200, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .modifier(ApplicationProgressSheet(request: $request, app: app, check: check))
            }
        }

        let core = try v6Core()
        var device = try v6Device(core)
        device.application = .init(id: String(repeating: "ab", count: 32), name: "Robin")
        let identity = try LoginIdentity(device, core: core, pending: true)
        let target = try LoginTarget(site: ServerConnection(invite: v6Invite()), identity: identity, active: nil)
        let app = ApplicationSession(savedInvite: "")
        var checks = 0
        let picker = Picker(app: app, target: target) { selected in
            #expect(selected == target)
            checks += 1
            if checks == 1 { throw URLError(.timedOut) }
            return (target, state)
        }
        let host = NSHostingView(rootView: picker)
        let window = showWindow(host, size: CGSize(width: 720, height: 560))
        defer { window.orderOut(nil) }
        try click(CGPoint(x: 360, y: 280), in: window)
        try await wait { window.attachedSheet != nil && checks == 1 && !app.busy }
        let progress = try #require(window.attachedSheet)
        let size = try #require(progress.contentView?.bounds.size)
        // An error must leave the query open, with a working Retry button.
        try await Task.sleep(for: .milliseconds(350))
        // The two localized buttons are centered as a group. The right
        // edge of the shorter Retry title can end before 70% of the sheet.
        try click(CGPoint(x: size.width / 2 + 44, y: 55), in: progress)
        try await wait { checks == 2 && !app.busy }
        if state == .approved {
            // The confirmation must have room for both the title and footer.
            try await wait { (window.attachedSheet?.contentView?.bounds.height ?? 0) > size.height }
            let login = try #require(window.attachedSheet)
            let bounds = try #require(login.contentView?.bounds)
            try await Task.sleep(for: .milliseconds(450))
            // Sign in later is now immediately to the left of Activate and Sign In.
            try click(CGPoint(x: bounds.maxX - 220, y: 32), in: login)
        } else {
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.attachedSheet === progress)
            try click(CGPoint(x: size.width / 2, y: 55), in: progress)
        }
        try await wait { window.attachedSheet == nil }
        #expect(checks == 2 && !app.signedIn && app.failure == nil)
    }

    @Test func reopeningCheckedRegistrationDoesNotAskForOrRetainPassword() async throws {
        let api = try APIClient(testSite: ServerConnection(invite: v6Invite())) { _, _, _ in throw URLError(.badURL) }
        defer { api.close() }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = ApplicationSession(savedInvite: "")
        app.draft = try await RecoveryFile.register(api.native, name: "Robin", folder: folder)
        let form = IdentitySetupView(app: app, api: api, mode: .register, checkProgress: {}) {}
        let host = NSHostingView(rootView: form.frame(width: 420))
        let window = showWindow(host, size: host.fittingSize)
        defer { window.orderOut(nil) }
        #expect(app.draft?.checked == true)
        #expect(findEditor(in: host) == nil)
    }

    @Test func desktopLayoutKeepsBothPanesAndCentersTheLastRow() {
        #expect(MacWorkspace.sidebarIdeal == MacWorkspace.sidebar.upperBound)
        let detail = MacWorkspace.minimum.width - MacWorkspace.sidebar.upperBound - 1
        let layout = MacRoomLayout(width: detail)
        #expect(layout.chatWidth >= 320)
        #expect(detail - layout.chatWidth - 2 * layout.inset >= 410)
        #expect(MacRoomLayout(width: 1920).chatWidth <= 520)
        let wide = MacRoomLayout(width: 1440 - MacWorkspace.sidebar.upperBound - 1)
        let grid = wide.width - wide.chatWidth - wide.inset * 2 - 18
        #expect(MacMemberLayout.Tracks(width: grid, count: 10, arrangement: .grid).rows == 3)
        #expect(MacMemberLayout.Tracks(width: grid, count: 5, arrangement: .grid).columns == 3)
        for count in 1...10 {
            for width: CGFloat in [416, 500, 640, 770, 1120] {
                let tracks = MacMemberLayout.Tracks(width: width, count: count, arrangement: count > 4 ? .grid : .portraits)
                #expect(tracks.width >= (count > 4 ? 144 : 174) && tracks.width <= 236)
                let first = (tracks.rows - 1) * tracks.columns
                let start = tracks.position(first, rowHeight: 170)
                let end = tracks.position(count - 1, rowHeight: 170)
                #expect(start.x == -end.x && start.y == end.y)
                #expect(end.x + tracks.width / 2 <= width / 2)
            }
        }
    }

    @Test func fullCallShowsTheLastParticipantAlongsideChat() {
        for size in [CGSize(width: 454, height: 425), CGSize(width: 518, height: 459), CGSize(width: 690, height: 636)] {
            for count in 1...10 {
                let arrangement = MacMemberLayout.Arrangement.bestFit(in: size, count: count)
                let tracks = MacMemberLayout.Tracks(width: size.width - 40, count: count, arrangement: arrangement)
                #expect(tracks.height(rowHeight: arrangement.minimumHeight) + 24 <= size.height)
                #expect(tracks.width >= arrangement.minimumWidth)
                if count <= 4 { #expect(arrangement == .portraits) }
                if count == 10 { #expect(arrangement == (size.height > 500 ? .grid : .rows)) }
            }
        }
    }

    @Test(arguments: [791.0, 920.0, 1190.0])
    func bottomChatTogglePreservesDraftAndKeepsEditorBesideControls(width: CGFloat) async throws {
        try await withSoloChatRoom { call, _ in
            let app = ApplicationSession(savedInvite: "")
            let host = NSHostingView(rootView: RoomStageView(call: call, title: "Room", app: app).environment(app))
            let window = showWindow(host, size: CGSize(width: width, height: 620))
            defer { window.orderOut(nil) }
            let entry = try #require(call.chat.admission?.entryID)
            call.setChatDraft("未发送", entryID: entry)
            let layout = MacRoomLayout(width: width)
            let left = width - layout.chatWidth
            let open = CGPoint(x: width / 2 + 84, y: 38)
            let close = CGPoint(x: left / 2 + 76, y: 38)
            try await wait { self.findEditor(in: host) != nil }
            host.layoutSubtreeIfNeeded()
            let editor = try #require(findEditor(in: host))
            let rect = editor.convert(editor.bounds, to: nil)
            #expect(rect.minX > width / 2 && abs(rect.midY - open.y) < 4)
            try click(close, in: window)
            try await wait { self.findEditor(in: host) == nil }
            try click(open, in: window)
            try await wait { self.findEditor(in: host) != nil }
            #expect(call.chat.draft == "未发送" && call.chat.messages.isEmpty)
            #expect(call.listening && call.isConnected)
        }
    }

    @Test(arguments: [true, false])
    func rotatingKeysKeepsTheChatEditorAndMarkedText(continuous: Bool) async throws {
        try await withRotatingChatRoom(continuous: continuous) { call, rotate in
            let app = ApplicationSession(savedInvite: "")
            let host = NSHostingView(rootView: RoomStageView(call: call, title: "Room", app: app).environment(app))
            let window = showWindow(host, size: CGSize(width: 920, height: 720))
            defer { window.orderOut(nil) }
            let input = try #require(findEditor(in: host))
            try #require(window.makeFirstResponder(input))
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.insertText("等你", replacementRange: editor.selectedRange())
            try await wait { call.chat.draft == "等你" }
            editor.setMarkedText("lai", selectedRange: NSRange(location: 3, length: 0),
                                 replacementRange: editor.selectedRange())
            host.layoutSubtreeIfNeeded()
            let original = editor.convert(editor.bounds, to: nil)
            try await rotate {
                try await Task.sleep(for: .milliseconds(250))
                host.layoutSubtreeIfNeeded()
                try #require(window.firstResponder === editor && editor.isEditable && editor.hasMarkedText())
                #expect(editor.convert(editor.bounds, to: nil) == original)
                editor.insertText("来", replacementRange: editor.markedRange())
                try await wait { call.chat.draft == "等你来" }
                #expect(call.canSendChat == continuous)
            }
            host.layoutSubtreeIfNeeded()
            #expect(window.firstResponder === editor && editor.string == "等你来")
            #expect(editor.convert(editor.bounds, to: nil) == original)
            #expect(call.canSendChat && call.chat.messages.isEmpty)
        }
    }
    #endif

    @Test(arguments: [AppLanguage.simplifiedChinese, .english])
    func soundSettingsKeepLocalPlaybackReachableAcrossTabs(language: AppLanguage) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(language.rawValue, forKey: AppLanguage.preferenceKey)
        let hardware = TestAudioHardware()
        let audio = CallAudioController(hardware: hardware, defaults: defaults)
        var requests = 0
        let panel = MicrophoneTestView(audio: audio) { requests += 1; return true }
            .defaultAppStorage(defaults)
        let host = NSHostingView(rootView: panel)
        let size = host.fittingSize
        #expect(size.width <= 620 && size.height <= 552)
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil); audio.cancelTest() }
        let processing = CGPoint(x: language == .english ? 247 : 177, y: size.height - 91)
        try click(processing, in: window)
        try await Task.sleep(for: .milliseconds(90))
        try click(CGPoint(x: 123, y: size.height - 235), in: window)
        try await wait { AudioPreset.load(from: defaults) == .appleOnly }
        #expect(requests == 0 && !hardware.recording)
        try click(CGPoint(x: 80, y: size.height - 91), in: window)
        try await Task.sleep(for: .milliseconds(90))
        try click(CGPoint(x: size.width - 76, y: size.height - 250), in: window)
        try await wait { audio.testPhase == .measuring }
        #expect(requests == 1 && hardware.recordingPreset == .appleOnly)
        try click(processing, in: window)
        try await Task.sleep(for: .milliseconds(90))
        try click(CGPoint(x: size.width - 68, y: 27), in: window)
        try await wait { audio.testPhase == .playing }
        #expect(!hardware.recording && hardware.isTestPlaying)
        try click(CGPoint(x: size.width - 68, y: 27), in: window)
        try await wait { audio.testPhase == .idle }
        #expect(!hardware.isTestPlaying && !hardware.recording && requests == 1)
    }

    @Test func audioSettingsChangeListeningWithoutMutingTheRoomMicrophone() async throws {
        try await withSoloChatRoom { call, _ in
            call.toggleMicrophone()
            try await wait { call.isMicrophoneEnabled && !call.isMuted }
            let host = NSHostingView(rootView: AudioPresetSettingsView(call: call))
            let size = host.fittingSize
            let window = showWindow(host, size: size)
            defer { window.orderOut(nil) }
            let listening = CGPoint(x: size.width - 62, y: size.height - 376)
            try click(listening, in: window)
            try await wait { !call.listening }
            #expect(!call.isMuted && call.isMicrophoneEnabled)
            try click(listening, in: window)
            try await wait { call.listening }
            #expect(!call.isMuted && call.isMicrophoneEnabled)
        }
    }

    @Test func bottomAudioControlsIndependentlyUpdateTheLocalMember() async throws {
        try await withSoloChatRoom { call, _ in
            let app = ApplicationSession(savedInvite: "")
            let host = NSHostingView(rootView: RoomStageView(call: call, title: "Room", app: app).environment(app))
            let window = showWindow(host, size: CGSize(width: 920, height: 620))
            defer { window.orderOut(nil) }
            let mic = CGPoint(x: 80, y: 38)
            let speaker = CGPoint(x: 205, y: 38)
            @MainActor func switches(mic: Bool, listening: Bool) -> Bool {
                call.members.first?.audio == RoomAudioStatus(microphone: mic, listening: listening)
                    && call.isMuted == !mic && call.listening == listening
            }
            try #require(switches(mic: false, listening: true))
            try click(mic, in: window)
            try await wait { switches(mic: true, listening: true) }
            try click(speaker, in: window)
            #expect(switches(mic: true, listening: false))
            try click(mic, in: window)
            try await wait { switches(mic: false, listening: false) }
            try click(speaker, in: window)
            #expect(switches(mic: false, listening: true))
        }
    }

    @Test(arguments: ["zh-Hans", "en"])
    func attachmentHintGivesWayToFilePickerWhenAnotherMemberJoins(language: String) async throws {
        struct Composer: View {
            let call: CallController
            @FocusState var focused: Bool
            var body: some View {
                RoomChatComposer(call: call, draftFocused: $focused)
            }
        }
        try await withSoloChatRoom { call, join in
            try #require(call.members.count == 1 && !call.canSendAttachment)
            let host = NSHostingView(rootView: Composer(call: call).frame(width: 480)
                .environment(\.locale, Locale(identifier: language)))
            let window = showWindow(host, size: host.fittingSize)
            defer { window.orderOut(nil) }
            let clip = CGPoint(x: 22, y: 22)
            let initialHeight = host.fittingSize.height
            let existing = Set(NSApp.windows.map(ObjectIdentifier.init))
            try click(clip, in: window)
            try await wait { NSApp.windows.contains { $0.isVisible && !existing.contains(ObjectIdentifier($0)) } }
            let hint = try #require(NSApp.windows.first { $0.isVisible && !existing.contains(ObjectIdentifier($0)) })
            #expect(window.attachedSheet == nil && !(hint is NSOpenPanel))
            #expect(host.fittingSize.height == initialHeight)

            try await join()
            // Dismissing the popover and clearing the temporary connection notice
            // during a membership change can happen in separate layout passes.
            try await wait { !hint.isVisible && host.fittingSize.height == initialHeight }
            for _ in 0..<2 {
                try click(clip, in: window)
                try await wait { window.attachedSheet != nil }
                let picker = try #require(window.attachedSheet as? NSOpenPanel)
                let expected = language == "zh-Hans" ? "发送" : "Send"
                #expect(picker.prompt == expected)
                picker.cancel(nil)
                try await wait { window.attachedSheet == nil }
            }
            #expect(call.chat.messages.isEmpty && !call.attachments.isSending && call.attachments.error == nil)
        }
    }

    @Test func waitingActionsRemainReachableAlongsideChat() async throws {
        try await withWaitingRoom { member, visitor in
            let app = ApplicationSession(savedInvite: "")
            let size = CGSize(width: 920, height: 980)
            @MainActor func show(_ view: some View) -> NSWindow {
                let host = NSHostingView(rootView: view.environment(app).environment(\.locale, Locale(identifier: "en")))
                return showWindow(host, size: size)
            }
            let call = show(RoomStageView(call: member, title: "Room", app: app))
            defer { call.orderOut(nil) }
            let request = try #require(visitor.ownRequest)
            #expect(request.status == .checking && request.pairs.count == 3)
            #expect(visitor.verificationTargets.isEmpty && !visitor.canToggleMicrophone)
            #expect(member.verificationTargets.count == 2)
            // The original call remains usable while a third device waits.
            try click(CGPoint(x: 180, y: 32), in: call)
            #expect(!member.listening && member.isConnected && member.canToggleMicrophone)
            try click(CGPoint(x: 180, y: 32), in: call)
            #expect(member.listening && member.chat.isReady && member.canSendAttachment)

            let waiting = show(RoomJoinControls(call: visitor, cancelling: false) { visitor.leave() }
                .frame(width: size.width, height: size.height, alignment: .bottom))
            defer { waiting.orderOut(nil) }
            try click(CGPoint(x: size.width - 54, y: 16), in: waiting)
            #expect(visitor.phase == .idle && member.isConnected)
        }
    }

    @Test func waitingOpensAndClosesAcrossTheWholeRow() throws {
        for count in [1, 2, 9] {
            var expanded = false
            let notice = WaitingDisclosure(count: count, expanded: Binding(get: { expanded }, set: { expanded = $0 }))
            let host = NSHostingView(rootView: notice.frame(width: 760, alignment: .leading))
            let size = host.fittingSize
            let window = showWindow(host, size: size)
            defer { window.orderOut(nil) }
            for x in [95, size.width / 2, size.width - 60] {
                let before = expanded
                try click(CGPoint(x: x, y: size.height / 2), in: window)
                #expect(expanded != before)
            }
        }
    }

    @Test(arguments: ["zh-Hans", "en"])
    func securitySummaryWrapsWhenSpaceIsTight(language: String) {
        let notice = RoomSecurityBar(security: .init(level: .pending), invitation: true, resume: false) {}
            .environment(\.locale, Locale(identifier: language))
        let wide = NSHostingView(rootView: notice.frame(width: 760, alignment: .leading)).fittingSize
        let narrow = NSHostingView(rootView: notice.frame(width: 145, alignment: .leading)).fittingSize
        #expect(narrow.height > wide.height)
    }

    @Test func aLongRoomHeadingGetsTheEntireColumn() {
        let text = Text(verbatim: String(repeating: "Reading group ", count: 15))
            .font(.system(size: 30, weight: .bold, design: .rounded))
            .fixedSize(horizontal: false, vertical: true).padding(24)
        let full = NSHostingView(rootView: text.frame(width: 744))
        let banner = NSHostingView(rootView: RoomHeadingLayout {
            text
            TidePanorama(placement: .roomCover)
        }.frame(width: 744))
        #expect(abs(full.fittingSize.height - banner.fittingSize.height) < 1)
    }

    @Test(arguments: [false, true])
    func securityCodeFitsOnOneLineAtSheetWidth(roomStyle: Bool) {
        let groups = SASDecimalGroups(decimals: ["00017", "23456", "78901"], roomStyle: roomStyle)
        let ideal = NSHostingView(rootView: groups.fixedSize())
        let sheet = NSHostingView(rootView: groups.frame(width: 392))
        #expect(ideal.fittingSize.width <= 392)
        #expect(ideal.fittingSize.height == sheet.fittingSize.height)
    }

    @Test(arguments: ["zh-Hans", "en"])
    func roomVerificationFitsBothChoicesAndShrinksAfterConfirmation(language: String) async throws {
        let peer = TrustedDevice(account: Data(count: 32), root: Data(), id: Data(count: 32), fingerprint: Data(count: 48))
        let deadline = ContinuousClock.now + .seconds(600)
        var confirmed: String?
        var rejected = false, cancelled = false, collapsed = false
        @MainActor func panel(_ phase: DevicePairingSession.Phase, label: String = "  Alex  ") -> some View {
            MacRoomVerification(
                phase: phase, incoming: false, invitationID: Data(count: 32),
                code: phase == .waiting ? nil : "0123-0000-4506", deadline: deadline,
                peer: peer, nickname: String(repeating: "Alex", count: 20), platform: "android",
                label: .constant(label), busy: phase == .confirming,
                confirm: { confirmed = $0 }, reject: { rejected = true },
                collapse: { collapsed = true }, cancel: { cancelled = true }
            )
            .macVerificationSheet()
            .environment(\.locale, Locale(identifier: language))
        }
        let host = NSHostingView(rootView: panel(.waiting))
        let initial = host.fittingSize
        let window = showWindow(NSView(), size: MacWorkspace.initial)
        let sheet = NSWindow(contentRect: CGRect(origin: .zero, size: initial),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        sheet.contentView = host
        window.beginSheet(sheet, completionHandler: nil)
        defer { window.endSheet(sheet); window.orderOut(nil) }
        try await wait { sheet.isVisible }

        host.rootView = panel(.comparing, label: " ")
        try await wait { host.bounds.height > initial.height }
        // Both choices must be clickable on the same row without scrolling.
        let match = CGPoint(x: initial.width * 0.75, y: 96)
        try click(match, in: sheet)
        #expect(confirmed == nil)
        host.rootView = panel(.comparing)
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.width <= 470 && host.bounds.height <= 580)
        try click(CGPoint(x: initial.width * 0.25, y: match.y), in: sheet)
        #expect(rejected && confirmed == nil)
        try click(match, in: sheet)
        #expect(confirmed == "Alex")

        // The session still holds its digits while waiting for the other device.
        host.rootView = panel(.confirming)
        try await wait { host.bounds.height < initial.height }
        try click(CGPoint(x: initial.width - 160, y: 27), in: sheet)
        #expect(cancelled && !collapsed)
        cancelled = false
        host.rootView = panel(.finalizing)
        host.layoutSubtreeIfNeeded()
        try click(CGPoint(x: initial.width - 160, y: 27), in: sheet)
        try click(CGPoint(x: initial.width - 65, y: 27), in: sheet)
        #expect(!cancelled && collapsed)
        #expect(!DevicePairingSession.Phase.finished.canCancelRoomVerification)
    }

    @Test func spacingPreservesTheExactIdentifierForSelection() {
        let fingerprint = String(repeating: "0123abcd", count: 12)
        let grouped = MacReferenceValue(title: "完整指纹", value: fingerprint).displayValue
        #expect(String(grouped.characters) == fingerprint)
        #expect(grouped.runs.count > 1)
        let pin = String(repeating: "_Az-0123", count: 8)
        #expect(MacReferenceValue(title: "服务器根指纹", value: pin).displayValue == AttributedString(pin))
    }

    @Test func loginFeedbackUsesFreeSpaceBeforeExtendingTheScrollView() {
        let form: CGFloat = 312
        func layout(height: CGFloat, feedback: CGFloat) -> (start: CGFloat, total: CGFloat) {
            let view = MacLoginLayout(availableHeight: height) {
                Color.clear.frame(height: form)
                Color.clear.frame(height: feedback)
            }.frame(width: 452)
            let total = NSHostingView(rootView: view).fittingSize.height
            return (MacLoginLayout.formOffset(height: total, form: form, feedback: feedback), total)
        }
        let plain = layout(height: 600, feedback: 0)
        let failure = layout(height: 600, feedback: 88)
        #expect(plain.start == 144 && failure.start == plain.start && failure.total == plain.total)
        let short = layout(height: 430, feedback: 88)
        #expect(short.start == 30 && short.total == 430)
        let long = layout(height: 430, feedback: 240)
        #expect(long.start == 0 && long.total == 552)
    }

    @Test func inlineFailureKeepsRefreshAndDismissIndependent() throws {
        var refreshed = false, dismissed = false
        let notice = ChirpFailureNotice(ClientFailure(.localUnlockFailed), refresh: { refreshed = true }) {
            dismissed = true
        }
        .environment(\.locale, Locale(identifier: "zh-Hans"))
        .frame(width: 700)
        let host = NSHostingView(rootView: notice)
        let size = host.fittingSize
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        try click(CGPoint(x: size.width - 62, y: size.height / 2), in: window)
        #expect(refreshed && !dismissed)
        try click(CGPoint(x: size.width - 19, y: size.height / 2), in: window)
        #expect(dismissed)
    }

    @Test func longIdentifiersWrapAndNoticesLeaveRoomForControls() {
        let value = MacReferenceValue(title: "完整指纹", value: String(repeating: "0a", count: 48), share: true)
            .environment(\.locale, Locale(identifier: "en"))
        let narrow = NSHostingView(rootView: value.frame(width: 300))
        let wide = NSHostingView(rootView: value.frame(width: 540))
        #expect(narrow.fittingSize.height > wide.fittingSize.height)
        let notice = NSHostingView(rootView: MacInlineNotice {
            Text(verbatim: String(repeating: "Long recoverable error\n", count: 60))
        }.frame(width: 380))
        #expect(notice.fittingSize.height > 0 && notice.fittingSize.height <= 160)
    }

    private func incoming(_ text: String) -> ChatMessage {
        ChatMessage(messageID: UUID(), sender: "peer", identity: .friend(label: "Alex", fingerprint: Data(count: 48), account: Data(count: 32)),
                    text: text, time: .now, delivery: .received)
    }

    private func showWindow(_ host: NSView, size: CGSize = CGSize(width: 360, height: 280)) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -4000, y: -4000), size: size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
        return window
    }

    private func click(_ point: CGPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    @Test func sidebarSelectionShowsTheFormWithItsNavigationLink() async throws {
        struct Directory: View {
            @State private var selection: MacDestination? = .room("a")
            let shown: () -> Void

            var body: some View {
                HStack {
                    List(selection: $selection) {
                        Label("Friends", systemImage: "person.2").badge(2)
                            .macSidebarItem(.friends, selection: selection)
                        Text("Room").macSidebarItem(.room("a"), selection: selection)
                    }
                    .listStyle(.sidebar).frame(width: 200)
                    if selection == .friends {
                        NavigationStack {
                            ChirpForm {
                                NavigationLink("Device") { Text("Details") }
                                    .chirpNavigationRow().onAppear(perform: shown)
                            }
                        }
                    } else {
                        Spacer()
                    }
                }
            }
        }
        func sidebar(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap(sidebar).first
        }
        var shown = false
        let view = Directory { shown = true }
        let host = NSHostingView(rootView: view)
        let window = showWindow(host, size: CGSize(width: 600, height: 300))
        defer { window.orderOut(nil) }
        let table = try #require(sidebar(in: host))
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        for _ in 0..<40 where !shown { try await Task.sleep(for: .milliseconds(25)) }
        #expect(shown)
    }

    @Test(arguments: [true, false])
    func hoverDecorationPreservesButtonActivation(enabled: Bool) throws {
        var presses = 0
        let button = Button { presses += 1 } label: {
            Text("Copy").frame(width: 120, height: 36).contentShape(.rect)
        }
        .buttonStyle(.plain).chirpPlainHover()
        .disabled(!enabled)
        let window = showWindow(NSHostingView(rootView: button), size: CGSize(width: 120, height: 36))
        defer { window.orderOut(nil) }
        try click(CGPoint(x: 60, y: 18), in: window)
        #expect(presses == (enabled ? 1 : 0))
    }

    @Test func navigationCardHitAreaFollowsItsRoundedCorners() throws {
        var selected = false
        let button = Button { selected = true } label: {
            Text("Account").frame(width: 200, height: 56)
        }
        .buttonStyle(MacCardButtonStyle(surface: .navigation(selected: false)))
        let window = showWindow(NSHostingView(rootView: button), size: CGSize(width: 200, height: 56))
        defer { window.orderOut(nil) }
        try click(CGPoint(x: 1, y: 1), in: window)
        #expect(!selected)
        try click(CGPoint(x: 8, y: 28), in: window)
        #expect(selected)
    }

    @Test func thumbnailOnlyOpensInsideTheFittedImage() throws {
        for (width, height, margin) in [(100, 100, CGPoint(x: 16, y: 92)),
                                        (50, 100, CGPoint(x: 48, y: 92)),
                                        (300, 100, CGPoint(x: 128, y: 16))] {
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let image = try #require(context.makeImage())
            var opened = false
            let button = AttachmentThumbnailButton(image: image, canOpen: true) { opened = true }
            let window = showWindow(NSHostingView(rootView: button), size: CGSize(width: 256, height: 184))
            defer { window.orderOut(nil) }
            try click(margin, in: window)
            #expect(!opened)
            try click(CGPoint(x: 128, y: 92), in: window)
            #expect(opened)
        }
    }

    @Test func inactiveChatStaysUnreadUntilItsEndIsVisibleInTheActiveWindow() async throws {
        let first = incoming("Hello"), next = incoming("Hello again")
        var readID: String?
        func transcript(_ messages: [ChatMessage], active: Bool) -> some View {
            chatTranscriptForTesting(messages, markRead: { readID = $0 })
                .frame(width: 360, height: 280).environment(\.appearsActive, active)
        }
        let host = NSHostingView(rootView: transcript([first], active: false))
        let window = showWindow(host)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        #expect(readID == nil)
        host.rootView = transcript([first], active: true)
        for _ in 0..<40 where readID == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(readID == first.id)
        host.rootView = transcript([first, next], active: true)
        for _ in 0..<40 where readID != next.id { try await Task.sleep(for: .milliseconds(50)) }
        #expect(readID == next.id)
    }

    @Test func chatFollowsNewMessagesWhileReadingAtTheBottom() async throws {
        let first = incoming("Hello"), next = incoming(String(repeating: "Another line\n", count: 60))
        var readID: String?
        func transcript(_ messages: [ChatMessage]) -> some View {
            chatTranscriptForTesting(messages, markRead: { readID = $0 })
                .frame(width: 360, height: 280).environment(\.appearsActive, true)
        }
        let host = NSHostingView(rootView: transcript([first]))
        let window = showWindow(host)
        defer { window.orderOut(nil) }
        for _ in 0..<40 where readID == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(readID == first.id)
        host.rootView = transcript([first, next])
        for _ in 0..<40 where readID != next.id { try await Task.sleep(for: .milliseconds(50)) }
        #expect(readID == next.id)
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = scrollView(in: child) { return scroll }
        }
        return nil
    }

    @Test(arguments: [0, 3])
    func latestActionPreservesTheReadingPositionUntilClicked(unread: Int) async throws {
        let messages = (1...15).map { incoming("Message \($0)") }
        let host = NSHostingView(rootView: chatTranscriptForTesting(messages, unreadCount: unread))
        let window = showWindow(host)
        defer { window.orderOut(nil) }
        let scroll = try #require(scrollView(in: host))
        let document = try #require(scroll.documentView)
        // Allow the initial scroll to finish before simulating a user gesture.
        try await Task.sleep(for: .milliseconds(200))
        try await wait {
            scroll.contentSize.height == 280 && document.bounds.height > 280 &&
                document.bounds.maxY - document.visibleRect.maxY <= 18
        }
        let fullHeight = scroll.contentSize.height
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await wait { scroll.contentSize.height <= fullHeight - 30 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(document.visibleRect.minY == 0)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 160))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(150))
        #expect(abs(document.visibleRect.minY - 160) < 2)
        try click(CGPoint(x: 180, y: 21), in: window)
        try await wait { scroll.contentSize.height == fullHeight && document.bounds.maxY - document.visibleRect.maxY <= 18 }
    }

    @Test func longRunsRepeatTheSenderWithoutSplittingShortExchanges() {
        var rows = (1...11).map { incoming("第 \($0) 条") }
        let positions = rows.indices.map { ChatBubblePosition(in: rows, at: $0) }
        #expect(rows.indices.filter { positions[$0].startsGroup } == [0, 5, 10])
        #expect(rows.indices.dropLast().allSatisfy { positions[$0].joinsNext == positions[$0 + 1].joinsPrevious })
        rows[3].delivery = .failed
        #expect(ChatBubblePosition(in: rows, at: 4).startsGroup)
        #expect(ChatBubblePosition(in: rows, at: 5).joinsPrevious)
    }

    @Test(arguments: [3, 22])
    func incomingRunStaysUnreadWhileReviewingHistory(batchSize: Int) async throws {
        let history = (0..<22).map { incoming("旧消息 \($0)") }
        let newer = (1...batchSize).map { incoming("新消息 \($0)") }
        var readID: String?
        func transcript(_ rows: [ChatMessage], unread: Int) -> some View {
            chatTranscriptForTesting(rows, unreadCount: unread, markRead: { readID = $0 })
                .frame(width: 375, height: 453).environment(\.appearsActive, true)
        }
        let host = NSHostingView(rootView: transcript(history, unread: 0))
        let window = showWindow(host, size: CGSize(width: 375, height: 453))
        defer { window.orderOut(nil) }
        let scroll = try #require(scrollView(in: host))
        let document = try #require(scroll.documentView)
        // The first layout can still have a pending scroll-to-end request.
        try await Task.sleep(for: .milliseconds(200))
        try await wait { readID == history.last?.id && document.bounds.height > 700
            && document.bounds.maxY - document.visibleRect.maxY <= 18 }
        let fullHeight = scroll.contentSize.height
        let middle = (document.bounds.height - scroll.contentSize.height) / 2
        scroll.contentView.scroll(to: CGPoint(x: 0, y: middle))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await wait { scroll.contentSize.height < 430 && document.bounds.maxY - document.visibleRect.maxY > 100 }
        try await Task.sleep(for: .milliseconds(150))
        let reading = document.visibleRect.minY
        host.rootView = transcript(history + newer, unread: batchSize)
        try await Task.sleep(for: .milliseconds(200))
        #expect(abs(document.visibleRect.minY - reading) < 3)
        #expect(readID == history.last?.id)
        #expect(scroll.contentSize.height + 36 < fullHeight)
        try click(CGPoint(x: 188, y: 21), in: window)
        try await wait {
            readID == newer.last?.id && scroll.contentSize.height == fullHeight &&
                document.bounds.maxY - document.visibleRect.maxY <= 18
        }
    }

    @Test func chatWaitsForAVisibleLayoutBeforeReadingTheLastMessage() async throws {
        let history = (1...22).map { incoming("第 \($0) 条消息，周六在白色灯塔下集合，一起去看海。") }
        var readID: String?
        func transcript(_ size: CGSize) -> some View {
            chatTranscriptForTesting(history, unreadCount: history.count, markRead: { readID = $0 })
                .frame(width: size.width, height: size.height).environment(\.appearsActive, true)
        }
        let size = CGSize(width: 375, height: 453)
        let host = NSHostingView(rootView: transcript(.zero))
        let window = showWindow(host, size: size)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(readID == nil)
        host.rootView = transcript(size)
        try await wait { readID == history.last?.id }
        let scroll = try #require(scrollView(in: host))
        let document = try #require(scroll.documentView)
        try await wait {
            scroll.contentSize.height == size.height && document.bounds.height > size.height &&
                document.bounds.maxY - document.visibleRect.maxY <= 18
        }
    }

    @Test func longChatOpensAtLatestAndKeepsHistoryStillOnArrival() async throws {
        let history = (1...300).map { index in
            incoming("Message \(index)\n" + String(repeating: "海边的灯塔\n", count: index % 4))
        }
        var readID: String?
        func transcript(_ messages: [ChatMessage]) -> some View {
            chatTranscriptForTesting(messages, markRead: { readID = $0 })
                .frame(width: 366, height: 420).environment(\.appearsActive, true)
        }
        let host = NSHostingView(rootView: transcript(history))
        let window = showWindow(host, size: CGSize(width: 366, height: 420))
        defer { window.orderOut(nil) }
        let scroll = try #require(scrollView(in: host))
        let document = try #require(scroll.documentView)
        try await wait {
            readID == history.last?.id && scroll.contentSize.height == 420 &&
                document.bounds.height > 10000 && document.bounds.maxY - document.visibleRect.maxY <= 18
        }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: document.bounds.height * 0.6))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await wait { scroll.contentSize.height < 395 && document.bounds.maxY - document.visibleRect.maxY > 100 }
        try await Task.sleep(for: .milliseconds(150))
        let position = document.visibleRect.minY
        let next = incoming("在吗？")
        host.rootView = transcript(history + [next])
        try await Task.sleep(for: .milliseconds(180))
        #expect(abs(document.visibleRect.minY - position) < 3)
        #expect(readID == history.last?.id)
        try click(CGPoint(x: 183, y: 21), in: window)
        try await wait { readID == next.id && document.bounds.maxY - document.visibleRect.maxY <= 18 }
    }

    @Test func shrinkingChatFollowsTheEndOnlyWhenAlreadyThere() async throws {
        let message = incoming(String(repeating: "Long message\n", count: 50))
        let host = NSHostingView(rootView: chatTranscriptForTesting([message]))
        let window = showWindow(host, size: CGSize(width: 420, height: 460))
        defer { window.orderOut(nil) }
        let scroll = try #require(scrollView(in: host))
        let document = try #require(scroll.documentView)
        try await wait { document.bounds.height > 460 && document.bounds.maxY - document.visibleRect.maxY <= 18 }
        window.setContentSize(CGSize(width: 420, height: 320))
        try await wait { scroll.contentSize.height <= 320 && document.bounds.maxY - document.visibleRect.maxY <= 18 }
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        try await Task.sleep(for: .milliseconds(150))
        window.setContentSize(CGSize(width: 420, height: 220))
        try await Task.sleep(for: .milliseconds(150))
        #expect(scroll.contentSize.height <= 220)
        #expect(document.visibleRect.minY == 0)
    }

    @Test func seeingOnlyTheStartOfALongMessageKeepsItUnread() async throws {
        let message = incoming(String(repeating: "Long message\n", count: 80))
        var readID: String?
        let transcript = chatTranscriptForTesting([message], markRead: { readID = $0 })
            .frame(width: 360, height: 280)
        let host = NSHostingView(rootView: transcript.environment(\.appearsActive, false))
        let window = showWindow(host)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))
        let scroll = try #require(scrollView(in: host))
        let document = try #require(scroll.documentView)
        #expect(document.bounds.height > scroll.contentSize.height)
        #expect(document.bounds.maxY - document.visibleRect.maxY <= 18)
        func scrollTo(bottom: Bool) {
            let y = bottom == document.isFlipped ? document.bounds.height - scroll.contentSize.height : 0
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        scrollTo(bottom: false)
        try await Task.sleep(for: .milliseconds(150))
        host.rootView = transcript.environment(\.appearsActive, true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(readID == nil)
        #expect(document.visibleRect.maxY < document.bounds.maxY)
        let next = incoming("Still here?")
        host.rootView = chatTranscriptForTesting([message, next], markRead: { readID = $0 })
            .frame(width: 360, height: 280).environment(\.appearsActive, true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(document.visibleRect.minY == 0)
        #expect(readID == nil)
        scrollTo(bottom: true)
        for _ in 0..<40 where readID == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(readID == next.id)
    }
}
#endif
