import LiveKit
import SwiftUI

#if os(macOS)
import AppKit
import Darwin

enum MacAppInstance {
    static let windowID = "main"
    private static let identifier = Bundle.main.bundleIdentifier ?? "cn.youzifeile.chirp"
    static let reopenNotification = Notification.Name(identifier + ".reopenMainWindow")

    // Keep the descriptor open for the lifetime of the process. Even a crash
    // releases the lock. Never unlink the file while another launch may open it.
    @MainActor static let processLock: FileHandle = {
        do {
            let directory = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            if let lock = try acquire(at: directory.appending(path: identifier + ".lock")) {
                return lock
            }
            reopenExistingInstance()
            exit(EXIT_SUCCESS)
        } catch {
            NSAlert(error: error).runModal()
            exit(EXIT_FAILURE)
        }
    }()

    // Launch Services normally reopens the app. A forced launch or a second
    // copy also needs to restore the window if the user previously closed it.
    @MainActor private static func reopenExistingInstance() {
        let applications = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        if let running = applications.first(where: { $0 != .current && $0.isFinishedLaunching }) {
            NSApplication.shared.yieldActivation(to: running)
            running.activate()
        }
        DistributedNotificationCenter.default().postNotificationName(
            reopenNotification, object: nil, userInfo: nil, deliverImmediately: true
        )
    }

    static func acquire(at url: URL) throws -> FileHandle? {
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_EXLOCK | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd >= 0 { return FileHandle(fileDescriptor: fd, closeOnDealloc: true) }
        let code = errno
        if code == EWOULDBLOCK { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}

private struct MacSettingsCommands: Commands {
    @FocusedBinding(\.macSettingsPresented) private var isPresented
    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.defaultLanguage

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button {
                isPresented = true
            } label: {
                Text(verbatim: LocalizedMessage("设置").localized(in: language.locale) + "…")
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(isPresented == nil)
        }
    }
}

@MainActor
final class ChirpAppDelegate: NSObject, NSApplicationDelegate {
    weak var call: CallController?
    weak var login: LoginSession?
    var openWindow: OpenWindowAction?
    private var terminating = false

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc private func reopenMainWindow(_ note: Notification) {
        openWindow?(id: MacAppInstance.windowID)
        NSApp.activate()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        guard let call, call.hasPendingWork else { return .terminateNow }
        terminating = true
        Task { @MainActor in
            await call.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClientLog.shared.record(.application, "terminate")
        ClientLog.shared.flushAtExit()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(reopenMainWindow), name: MacAppInstance.reopenNotification, object: nil
        )
        let windows = NotificationCenter.default
        windows.addObserver(self, selector: #selector(windowLeaving), name: NSWindow.willCloseNotification, object: nil)
        windows.addObserver(self, selector: #selector(windowLeaving), name: NSWindow.didMiniaturizeNotification, object: nil)
        windows.addObserver(self, selector: #selector(windowAvailable), name: NSWindow.didBecomeKeyNotification, object: nil)
        windows.addObserver(self, selector: #selector(windowAvailable), name: NSWindow.didDeminiaturizeNotification, object: nil)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(leftForeground), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(leftForeground), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(windowAvailable), name: NSWorkspace.screensDidWakeNotification, object: nil)
        workspace.addObserver(self, selector: #selector(windowAvailable), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        workspace.addObserver(self, selector: #selector(otherAppActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: iconURL) else { return }

        // 从当前应用包显式设置运行时图标，刷新 Dock 显示。
        NSApplication.shared.applicationIconImage = icon
    }

    func applicationDidResignActive(_ notification: Notification) {
        // The system authentication panel can temporarily take focus itself.
        if !LocalAuthenticationPrompt.isPresented { login?.leaveForeground() }
    }

    func applicationDidHide(_ notification: Notification) { login?.leaveForeground() }
    func applicationDidBecomeActive(_ notification: Notification) { windowAvailable(notification) }

    @objc private func leftForeground(_ note: Notification) { login?.leaveForeground() }

    @objc private func otherAppActivated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app != .current, app.activationPolicy == .regular else { return }
        login?.leaveForeground()
    }

    @objc func windowAvailable(_ note: Notification? = nil) {
        if NSApp.isActive, NSApp.windows.contains(where: { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }) {
            login?.enterForeground()
        }
    }

    @objc private func windowLeaving(_ note: Notification) {
        guard let leaving = note.object as? NSWindow, leaving.canBecomeMain,
              !NSApp.windows.contains(where: { $0 !== leaving && $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }) else { return }
        login?.leaveForeground()
    }
}
#endif

@main
struct ChirpApp: App {
    @State private var application: ApplicationSession
    #if os(iOS)
    @Environment(\.scenePhase) private var phase
    #else
    @NSApplicationDelegateAdaptor(ChirpAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    #endif

    init() {
        #if os(macOS)
        _ = MacAppInstance.processLock
        #endif
        // SDK messages may contain addresses or identities. Capture only the typed app events.
        LiveKitSDK.disableLogging()
        ClientLog.shared.start()
        _application = State(initialValue: ApplicationSession())
        _ = AttachmentCache.shared
    }

    var body: some Scene {
        #if os(iOS)
        WindowGroup { rootView }
            .onChange(of: phase, initial: true) {
                switch phase {
                case .active: application.login.enterForeground()
                case .background: application.login.leaveForeground()
                default: break
                }
            }
        #else
        Window("Chirp", id: MacAppInstance.windowID) { rootView }
            .defaultSize(width: initialWindowWidth, height: 780)
            .commands { MacSettingsCommands() }
        #endif
    }

    private var rootView: some View {
        launchContent
            .modifier(LoginGate())
            .environmentObject(application.call)
            .environment(application)
            .environment(application.login)
            #if os(macOS)
            .onAppear { attachDelegate() }
            #endif
            .withAppLanguage()
    }

    @ViewBuilder private var launchContent: some View {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--room-information-preview") {
            RoomInformationPreview()
        } else if arguments.contains("--device-verification-preview") {
            SASVerificationPreview()
        } else if arguments.contains("--identity-setup-preview") {
            IdentitySetupPreview(
                step: arguments.contains("--recovery-authorize") ? .authorize :
                    (arguments.contains("--recovery-confirmation") ? .confirmation : .password),
                saved: arguments.contains("--recovery-saved"))
                .preferredColorScheme(arguments.contains("--recovery-dark") ? .dark : .light)
        } else if arguments.contains("--audio-settings-preview") {
            AudioPresetSettingsView(call: application.call)
        } else if arguments.contains("--attachment-transfer-preview") {
            AttachmentTransferReference()
        } else if arguments.contains("--design-preview") {
            ChirpDesignPreviewRoot()
        } else {
            #if os(iOS)
            if arguments.contains("--attachment-picker-preview") {
                ChirpAttachmentPickerReference()
            } else {
                ContentView()
            }
            #else
            ContentView()
            #endif
        }
        #else
        ContentView()
        #endif
    }

    #if os(macOS)
    private var initialWindowWidth: CGFloat {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--identity-setup-preview") { return 640 }
        if arguments.contains("--audio-settings-preview") || arguments.contains("--device-verification-preview") { return 600 }
        return 1120
    }

    private func attachDelegate() {
        appDelegate.openWindow = openWindow
        appDelegate.call = application.call
        appDelegate.login = application.login
        appDelegate.windowAvailable()
    }
    #endif
}
