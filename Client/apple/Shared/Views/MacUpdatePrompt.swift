#if os(macOS) && CHIRP_DIRECT_UPDATES
import AppKit
import SwiftUI

struct MacUpdateButton: View {
    @Environment(MacReleaseChecker.self) private var updates
    @Environment(\.locale) private var locale

    var body: some View {
        Button {
            updates.check()
        } label: {
            // Reserve the idle title's width so the version stays still during a check.
            ZStack {
                Text(verbatim: MacUpdatePrompt.actionTitle(checking: false, locale: locale))
                    .hidden().accessibilityHidden(true)
                Text(verbatim: MacUpdatePrompt.actionTitle(checking: updates.checkingManually, locale: locale))
            }
        }
        .macAction(.secondary, compact: true)
        .fixedSize()
        .disabled(updates.checkingManually)
        .accessibilityIdentifier("check-for-updates")
    }
}

@MainActor struct MacUpdatePrompt {
    let notice: MacReleaseChecker.Notice

    static func actionTitle(checking: Bool, locale: Locale) -> String {
        AppLocalization.bundle(for: locale).localizedString(
            forKey: checking ? "检查中…" : "检查更新", value: nil, table: "MacUpdates")
    }

    func alert(locale: Locale) -> NSAlert {
        let bundle = AppLocalization.bundle(for: locale)
        func title(_ key: String) -> String {
            bundle.localizedString(forKey: key, value: nil, table: "MacUpdates")
        }

        let alert = NSAlert()
        alert.alertStyle = .informational
        switch notice {
        case .available(let version):
            alert.messageText = title("检查到新版本")
            alert.informativeText = String(format: title("Chirp %@ 已发布。\n请下载 macOS 版，退出 Chirp 后替换原来的应用。"), version)
            // A Return intended for the sign-in form must not launch a browser.
            alert.addButton(withTitle: title("前往下载页")).keyEquivalent = ""
            alert.addButton(withTitle: LocalizedMessage("稍后").localized(in: locale)).keyEquivalent = "\u{1b}"
        case .current, .failed:
            alert.messageText = title(notice == .current ? "Chirp 已是最新版本。" : "无法检查更新，请稍后重试。")
            alert.addButton(withTitle: LocalizedMessage("关闭").localized(in: locale))
        }
        return alert
    }

    func present(in window: NSWindow, open: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
                 dismiss: @escaping () -> Void) {
        // Login settings is itself a sheet. Attach above it without dismissing it.
        var parent = window
        while let sheet = parent.attachedSheet { parent = sheet }
        let alert = alert(locale: AppLanguage.load().locale)
        alert.window.appearance = parent.effectiveAppearance
        alert.beginSheetModal(for: parent) { response in
            dismiss()
            if case .available = notice, response == .alertFirstButtonReturn {
                open(MacReleaseFeed.downloadPage)
            }
        }
    }
}
#endif
