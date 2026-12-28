#if os(macOS)
import AppKit
import SwiftUI

/// Make the entire acknowledgement clickable and keep the native checkbox
/// semantics for keyboard and VoiceOver users.
struct MacAcknowledgementStyle: ToggleStyle {
    var inList = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(configuration.isOn ? ChirpTheme.accent : ChirpTheme.secondary)
                    .accessibilityHidden(true)
                configuration.label
                    .foregroundStyle(ChirpTheme.ink)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(inList ? 8 : 12)
            .background(configuration.isOn ? ChirpTheme.accentSubtle : ChirpTheme.surface,
                        in: .rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(configuration.isOn ? ChirpTheme.accent : inList ? .clear : ChirpTheme.controlBorder)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.6)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }
}

/// A single desktop layout keeps the roster and conversation usable together
/// even with the sidebar at its widest. The title bar is outside this content area.
enum MacWorkspace {
    // With the 52 pt toolbar, the minimum window height is 660 pt.
    static let minimum = CGSize(width: 1040, height: 608)
    static let initial = CGSize(width: 1130, height: 750)
    static let sidebar: ClosedRange<CGFloat> = 212...248
    // The native split view restores the user's divider position on later launches.
    static let sidebarIdeal = sidebar.upperBound
}

/// macOS sizes a shared toolbar background from the item's intrinsic width.
/// Keep the glass on the button itself and reserve the toolbar inset outside it.
struct MacToolbarIconItem<Content: View>: ToolbarContent {
    @ViewBuilder let content: () -> Content

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            content().buttonStyle(MacToolbarIconStyle()).padding(.horizontal, 4)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

struct MacRefreshItem: ToolbarContent {
    let busy: Bool
    let refresh: () -> Void

    var body: some ToolbarContent {
        MacToolbarIconItem {
            Button("刷新", systemImage: "arrow.clockwise", action: refresh)
                .fontWeight(.regular)
                .help("刷新").disabled(busy)
        }
    }
}

/// The symbol, glass and pointer target share one square in every state.
struct MacToolbarIconStyle: ButtonStyle {
    static let side: CGFloat = 36
    @Environment(\.isEnabled) private var enabled
    @Environment(\.appearsActive) private var active
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let highlight = enabled && active && (hovered || configuration.isPressed)
        let tint = highlight ? ChirpTheme.accent.opacity(configuration.isPressed ? 0.36 : 0.13) : nil
        configuration.label
            .labelStyle(.iconOnly)
            .font(.system(size: 17, weight: .medium))
            .imageScale(.medium)
            .foregroundStyle(enabled && active ? ChirpTheme.ink : ChirpTheme.muted)
            .frame(width: Self.side, height: Self.side, alignment: .center)
            .glassEffect(.regular.tint(tint), in: .circle)
            .overlay {
                if highlight {
                    Circle().fill(ChirpTheme.accent.opacity(configuration.isPressed ? 0.14 : 0.065))
                        .allowsHitTesting(false)
                }
                if contrast == .increased {
                    Circle().strokeBorder(ChirpTheme.border).allowsHitTesting(false)
                }
            }
            .contentShape([.interaction, .focusEffect], Circle())
            .onHover { hovered = $0 }
    }
}

struct MacSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    @FocusState.Binding var focused: Bool
    let identifier: String
    var shortcut: KeyboardShortcut? = KeyboardShortcut("f", modifiers: .command)

    var body: some View {
        HStack(spacing: 8) {
            Button { focused = true } label: {
                Image(systemName: "magnifyingglass").foregroundStyle(ChirpTheme.secondary)
                    .frame(width: 18, height: 18).contentShape(.rect)
            }
            .buttonStyle(.plain).keyboardShortcut(shortcut)
            .accessibilityLabel(prompt).help(prompt)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundColor(ChirpTheme.muted))
                .focused($focused)
                .autocorrectionDisabled()
                .accessibilityIdentifier(identifier)
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15)).foregroundStyle(ChirpTheme.secondary)
                        .frame(width: 26, height: 26)
                        .background { MacHoverHighlight(shape: Circle()) }
                        .contentShape(.circle)
                }
                .padding(.vertical, -5).padding(.trailing, -6)
                .buttonStyle(.plain).accessibilityLabel("清除搜索").help("清除搜索")
                .accessibilityIdentifier("\(identifier)-clear")
            }
        }
        .chirpInput(isFocused: focused) { focused = true }
    }
}

struct MacCloseButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .background { MacHoverHighlight(shape: Circle()) }
                .background(ChirpTheme.surface.opacity(0.9), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain).accessibilityLabel("关闭").help("关闭")
        .keyboardShortcut(.cancelAction)
    }
}

struct MacPermissionHelp: View {
    let message: LocalizedStringKey

    var body: some View {
        VStack(spacing: 12) {
            Text(message).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                Button("打开系统设置") { NSWorkspace.shared.open(url) }
                    .chirpPrimaryAction()
            }
        }
    }
}

struct MacSectionIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 11) {
            configuration.icon
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(ChirpTheme.accent)
                .frame(width: 26, height: 26)
            configuration.title
                .foregroundStyle(ChirpTheme.ink)
        }
        .padding(.vertical, 2)
    }
}

enum MacCallShortcutPlacement {
    case hidden, sidebar, detail

    init(roomID: String?, selection: MacDestination?, columns: NavigationSplitViewVisibility) {
        guard let roomID, selection != .room(roomID) else {
            self = .hidden
            return
        }
        self = columns == .detailOnly ? .detail : .sidebar
    }
}

/// Keep the chat heading, transcript, input and background on the same column.
struct MacRoomLayout {
    let width: CGFloat
    let inset: CGFloat = 20

    var chatWidth: CGFloat { min(520, (width * 0.42).rounded()) }
}

/// Center the last row, too. An adaptive LazyVGrid reserves unused tracks
/// when the sidebar or chat is hidden, pushing a pair of people to the left.
struct MacMemberLayout: Layout {
    let arrangement: Arrangement

    /// Keep people visible when a growing call would otherwise put the last
    /// rows below the fold. The surrounding room and chat never change modes.
    enum Arrangement {
        case portraits, grid, rows

        static func bestFit(in size: CGSize, count: Int) -> Self {
            guard count > 4 else { return .portraits }
            let grid = Tracks(width: size.width - 40, count: count, arrangement: .grid)
            return grid.height(rowHeight: Self.grid.minimumHeight) + 24 <= size.height ? .grid : .rows
        }

        var minimumHeight: CGFloat {
            switch self {
            case .portraits: 178
            case .grid: 150
            case .rows: 70
            }
        }

        var minimumWidth: CGFloat {
            switch self {
            case .portraits: 174
            case .grid: 144
            case .rows: 184
            }
        }
    }

    struct Tracks {
        let count: Int
        let columns: Int
        let width: CGFloat

        let gap: CGFloat

        init(width available: CGFloat, count: Int, arrangement: Arrangement) {
            self.count = count
            gap = arrangement == .rows ? 10 : 14
            let capacity = max(1, Int((available + gap) / (arrangement.minimumWidth + gap)))
            let rows = max(1, (count + capacity - 1) / capacity)
            // Five people look better as 3 + 2 than as 4 + 1.
            columns = max(1, (count + rows - 1) / rows)
            width = max(0, min(arrangement == .rows ? 288 : 236, (available + gap) / CGFloat(columns) - gap))
        }

        var rows: Int { (count + columns - 1) / columns }

        func height(rowHeight: CGFloat) -> CGFloat {
            max(0, CGFloat(rows) * (rowHeight + gap) - gap)
        }

        func position(_ index: Int, rowHeight: CGFloat) -> CGPoint {
            let row = index / columns
            let people = min(columns, count - row * columns)
            let offset = CGFloat(index % columns) - CGFloat(people - 1) / 2
            return CGPoint(x: offset * (width + gap), y: CGFloat(row) * (rowHeight + gap))
        }
    }

    private func rowHeight(_ tracks: Tracks, _ subviews: Subviews) -> CGFloat {
        let size = ProposedViewSize(width: tracks.width, height: nil)
        return subviews.map { $0.sizeThatFits(size).height }.max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 236
        let tracks = Tracks(width: width, count: subviews.count, arrangement: arrangement)
        return CGSize(width: width, height: tracks.height(rowHeight: rowHeight(tracks, subviews)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let tracks = Tracks(width: bounds.width, count: subviews.count, arrangement: arrangement)
        let height = rowHeight(tracks, subviews)
        for (index, view) in subviews.enumerated() {
            let offset = tracks.position(index, rowHeight: height)
            view.place(at: CGPoint(x: bounds.midX + offset.x, y: bounds.minY + offset.y), anchor: .top,
                       proposal: ProposedViewSize(width: tracks.width, height: height))
        }
    }
}

/// The sidebar draws its own tinted selection even when the native list has focus.
struct MacSidebarLabel: LabelStyle {
    var iconWidth: CGFloat = 22

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 11) {
            configuration.icon.font(.system(size: 16, weight: .medium)).frame(width: iconWidth)
                .foregroundStyle(ChirpTheme.icon)
            configuration.title
                .foregroundStyle(ChirpTheme.ink, ChirpTheme.secondary)
        }
        .padding(.leading, 3)
    }
}

/// Keep a single editor in the tab order and conceal the value when leaving the app.
struct MacPasswordInput: View {
    let title: LocalizedStringKey
    let hint: LocalizedStringKey
    @Binding var text: String
    @Binding var revealed: Bool
    var suggestsPasswords = false
    var show: LocalizedStringKey = "显示密码"
    var hide: LocalizedStringKey = "隐藏密码"

    var body: some View {
        let prompt = Text(hint).foregroundColor(ChirpTheme.muted)
        HStack(spacing: 8) {
            Group {
                if revealed {
                    TextField(title, text: $text, prompt: prompt)
                } else {
                    SecureField(title, text: $text, prompt: prompt)
                }
            }
            .textContentType(suggestsPasswords ? .password : nil)
            .autocorrectionDisabled()
            .privacySensitive()
            .accessibilityLabel(title)
            Button {
                revealed.toggle()
            } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
                    .frame(width: 24, height: 20).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(revealed ? ChirpTheme.link : ChirpTheme.secondary)
            .accessibilityLabel(revealed ? hide : show)
            .help(revealed ? hide : show)
            .disabled(text.isEmpty)
        }
        .onChange(of: text.isEmpty) { if text.isEmpty { revealed = false } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            revealed = false
        }
    }
}

/// A short account hint for unnamed identities. Full values remain in details.
struct MacAccountCode: View {
    let account: Data
    var showsTitle = true

    var body: some View {
        let raw = account.hexString
        let code = String(raw.prefix(6)) + "…" + String(raw.suffix(6))
        Group {
            if showsTitle { MessageText("账号 \(code)") }
            else { Text(verbatim: code) }
        }
        .font(.callout.monospaced())
        .foregroundStyle(ChirpTheme.secondary)
        .lineLimit(1)
        .privacySensitive()
    }
}

/// Only for public identifiers. Copy the exact bytes on explicit request and
/// keep this pasteboard write local to the Mac.
struct MacReferenceValue: View {
    let title: LocalizedStringKey
    let value: String
    var share = false
    var showsHeading = true
    var groupBase64URL = false
    var compact = false
    @State private var copied: Bool?
    @Environment(\.locale) private var locale

    private var reference: ReferenceIdentifier {
        ReferenceIdentifier(value: value, groupBase64URL: groupBase64URL)
    }

    var displayValue: AttributedString { reference.displayValue }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(action: copy) {
                Group {
                    if copied == true {
                        Label("已复制", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(ChirpTheme.success.foreground)
                    } else {
                        Label("复制", systemImage: "doc.on.doc")
                    }
                }
                .labelStyle(.titleAndIcon)
                .frame(minWidth: compact ? 58 : nil)
            }
            .accessibilityHint(Text(title))
            .help("复制到这台 Mac")
            if share {
                ShareLink(item: value) { Label("分享", systemImage: "square.and.arrow.up") }
                    .labelStyle(.titleAndIcon).accessibilityHint(Text(title)).help("分享")
            }
        }
        .macAction(.neutral, compact: true)
    }

    private var identifier: some View {
        IdentifierLayout(groups: reference.groups, characterCount: value.utf8.count) {
            Text(displayValue)
                .font(compact ? .callout.monospaced() : .body.monospaced()).lineSpacing(compact ? 3 : 5)
                .foregroundStyle(ChirpTheme.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, compact ? 6 : 12)
        .background(ChirpTheme.surfaceSubtle, in: .rect(cornerRadius: 9))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            if showsHeading {
                HStack(spacing: 8) {
                    Text(title).font(.body.weight(.medium))
                    Spacer(minLength: 4)
                    actions
                }
                identifier
            } else {
                HStack(alignment: .center, spacing: 10) {
                    identifier
                    actions.fixedSize()
                }
            }
            if copied == false {
                Text("复制失败，请选中文字后复制。").foregroundStyle(ChirpTheme.danger.foreground)
            }
        }
        .padding(.vertical, compact ? 0 : 4).privacySensitive()
        .onChange(of: value) { copied = nil }
        .task(id: copied) {
            guard copied == true else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
        }
    }

    private func copy() {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        let success = board.setString(value, forType: .string)
        copied = success
        let result: LocalizedMessage = success ? "已复制" : "复制失败，请选中文字后复制。"
        AccessibilityNotification.Announcement(result.localized(in: locale)).post()
    }
}

enum MacFormRole { case row, heading, link, plain }

extension ContainerValues {
    @Entry var macFormRole: MacFormRole = .row
}

/// Each section owns one surface. Let headings and action groups sit directly
/// on the canvas, without a second rounded background behind their controls.
struct MacForm<Content: View>: View {
    let content: Content
    var sectionSpacing: CGFloat = 20
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: sectionSpacing) {
                ForEach(sections: content) { section in
                    if !section.content.isEmpty {
                        group(section)
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .clipped()
        .controlSize(.regular)
        .toggleStyle(.switch)
        .labeledContentStyle(MacFormValueStyle())
        .disclosureGroupStyle(MacFormDisclosureStyle())
        .foregroundStyle(ChirpTheme.ink)
        .background(ChirpTheme.canvas)
        .tint(ChirpTheme.link)
    }

    private func group(_ section: SectionConfiguration) -> some View {
        let hasHeading = section.content.first?.containerValues.macFormRole == .heading
        let rows = section.content.dropFirst(hasHeading ? 1 : 0)
        return VStack(alignment: .leading, spacing: 9) {
            if hasHeading { section.content.first }
            if !section.header.isEmpty {
                section.header.font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if rows.first?.containerValues.macFormRole == .plain {
                ForEach(rows) { row in row }
            } else if !rows.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        let link = row.containerValues.macFormRole == .link
                        VStack(spacing: 0) {
                            if row.id != rows.first?.id {
                                Rectangle().fill(ChirpTheme.separator).frame(height: 1 / displayScale)
                                    .padding(.horizontal, 15)
                            }
                            row.frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                .padding(.horizontal, link ? 4 : 15).padding(.vertical, link ? 4 : 10)
                        }
                    }
                }
                .macPanel()
            }
            if !section.footer.isEmpty {
                section.footer.font(.callout).lineSpacing(2)
                    .foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacFormDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { configuration.isExpanded.toggle() } label: {
                configuration.label
            }
            .buttonStyle(MacNavigationRowStyle(expanded: configuration.isExpanded))
            .accessibilityValue(configuration.isExpanded ? Text("已展开") : Text("已收起"))
            .padding(.horizontal, -10)
            .padding(.vertical, -4)
            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

/// Keep a second level of details visibly subordinate to its enclosing row.
struct MacInnerDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { configuration.isExpanded.toggle() } label: {
                HStack(spacing: 7) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.forward")
                        .font(.caption.weight(.bold)).frame(width: 12).accessibilityHidden(true)
                    configuration.label.font(.callout.weight(.semibold))
                }
                .foregroundStyle(ChirpTheme.link)
                .padding(.horizontal, 7).frame(minHeight: 30)
                .contentShape(.rect)
            }
            .buttonStyle(.plain).chirpPlainHover()
            .accessibilityValue(configuration.isExpanded ? Text("已展开") : Text("已收起"))
            if configuration.isExpanded {
                configuration.content
            }
        }
    }
}

struct MacFormValueStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label.layoutPriority(1)
            Spacer(minLength: 0)
            configuration.content
        }
    }
}

/// Keep the status intact when a translated description needs a second line.
struct MacNavigationValueStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                configuration.label.fixedSize()
                Spacer(minLength: 0)
                configuration.content.fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
                configuration.label
                configuration.content.padding(.leading, 37).padding(.bottom, 5)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct MacPageHeading: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium)).foregroundStyle(ChirpTheme.accent)
                .frame(width: 26).accessibilityHidden(true)
            Text(title).font(.title.weight(.semibold))
                .foregroundStyle(ChirpTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
        .containerValue(\.macFormRole, .heading)
    }
}

/// The heading and actions stay visible while a long roster or draft scrolls.
struct MacDetailSheet<Rows: View, Actions: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    var width: CGFloat = 528
    @ViewBuilder let rows: Rows
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            MacPageHeading(title: title, symbol: symbol)
                .padding(.horizontal, 22).padding(.vertical, 12)
                .background(ChirpTheme.raised)
                .overlay(alignment: .bottom) { Divider() }
            ChirpForm { rows }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 444)
            HStack(spacing: 12) { actions }.macSheetFooter()
        }
        .foregroundStyle(ChirpTheme.ink)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .background(ChirpTheme.canvas)
        .macFittedSheet()
        .withPresentationPreferences()
    }
}

/// Use a sheet when the user needs to compare information before committing.
/// The primary action owns its own guard and disabled state.
struct MacDecisionSheet<Content: View, Action: View>: View {
    let title: LocalizedStringKey
    let symbol: String
    let tone: ChirpTheme.Status
    var cancelTitle: LocalizedStringKey = "取消"
    var prominentDismissal = false
    @ViewBuilder let content: Content
    @ViewBuilder let action: Action
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(tone.foreground)
                        .frame(width: 40, height: 40)
                        .background(tone.background, in: .circle)
                        .accessibilityHidden(true)
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                content
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
            LoginActions {
                if prominentDismissal {
                    action
                    Button(cancelTitle, role: .cancel) { dismiss() }
                        .macAction(.primary).keyboardShortcut(.cancelAction)
                } else {
                    Button(cancelTitle, role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    action
                }
            }
            .macSheetFooter()
        }
        .foregroundStyle(ChirpTheme.ink)
        .frame(width: 492)
        .background(ChirpTheme.canvas)
        .presentationSizing(.fitted)
        .withPresentationPreferences()
    }
}

/// Keep long notices reachable without covering the call or sheet controls.
struct MacInlineNotice<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content().fixedSize(horizontal: false, vertical: true)
            ScrollView { content() }
        }
        .frame(maxWidth: 716, maxHeight: 148)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 22).padding(.top, 12)
        .frame(maxWidth: .infinity)
    }
}

/// Match a presented sheet to its current contents when a step changes.
private struct MacSheetSize: NSViewRepresentable {
    let size: CGSize

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        Task { @MainActor [weak view] in
            guard let sheet = view?.window, sheet.isSheet, sheet.isVisible,
                  let content = sheet.contentView, size.width > 0, size.height > 0,
                  content.bounds.size != size else { return }
            sheet.setContentSize(size)
        }
    }
}

extension View {
    func macFittedSheet() -> some View {
        presentationSizing(.fitted)
            .background { GeometryReader { MacSheetSize(size: $0.size) } }
    }

    func macWindowSurface() -> some View {
        toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .scrollEdgeEffectHidden(for: .top)
    }

    /// Style content actions locally. Toolbar, menu and disclosure controls draw their own chrome.
    func macAction(_ tone: ChirpButtonStyle<RoundedRectangle>.Tone, compact: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)
        return buttonStyle(ChirpButtonStyle(shape: shape, tone: tone, fullSize: true, compact: compact))
    }

    func macStandardAction() -> some View { macAction(.neutral) }
    func macSecondaryAction() -> some View { macAction(.secondary) }
    func macDestructiveAction() -> some View { macAction(.quietDanger) }

    func macSidebarItem(_ destination: MacDestination, selection: MacDestination?) -> some View {
        // Track the full row, including badges, and leave selection to the native list.
        tag(destination)
            .listRowBackground(
                MacHoverHighlight(shape: RoundedRectangle(cornerRadius: 8, style: .continuous),
                                  fill: ChirpTheme.hover, selected: selection == destination)
                    .padding(.horizontal, 10)
            )
    }

    func macPanel(radius: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(ChirpTheme.surface, in: shape)
            .overlay { shape.strokeBorder(ChirpTheme.separator, lineWidth: 0.6).allowsHitTesting(false) }
    }

    func macSheetFooter() -> some View {
        macStandardAction()
            .padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .background(ChirpTheme.raised)
            .overlay(alignment: .top) { Divider().overlay(ChirpTheme.separator) }
            .controlSize(.large)
    }
}
#endif
