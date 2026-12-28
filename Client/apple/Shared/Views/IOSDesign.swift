#if os(iOS)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UIKit snapshots each scene's windows, including presented content, before
/// SwiftUI necessarily redraws. A full-screen presentation may detach the root view.
@MainActor final class SwitcherPrivacyCover: NSObject, UIApplicationDelegate {
    private var covers = [ObjectIdentifier: [UIView]]()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(obscure(_:)), name: UIScene.willDeactivateNotification, object: nil)
        notifications.addObserver(self, selector: #selector(obscure(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        notifications.addObserver(self, selector: #selector(uncover(_:)), name: UIScene.didActivateNotification, object: nil)
        notifications.addObserver(self, selector: #selector(uncover(_:)), name: UIScene.didDisconnectNotification, object: nil)
        return true
    }

    @objc private func obscure(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        let key = ObjectIdentifier(scene)
        for window in scene.windows where !window.isHidden && window.windowLevel == .normal {
            if let cover = covers[key]?.first(where: { $0.superview === window }) {
                window.bringSubviewToFront(cover)
                continue
            }
            let cover = UIHostingConfiguration {
                PhoneWelcomeArtwork(locked: true)
            }
            .margins(.all, 0)
            .makeContentView()
            cover.frame = window.bounds
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // The window is opaque immediately, even before SwiftUI has
            // laid out the artwork for this scene's snapshot.
            cover.backgroundColor = UIColor(ChirpTheme.canvas)
            cover.isOpaque = true
            cover.isUserInteractionEnabled = false
            cover.accessibilityElementsHidden = true
            window.addSubview(cover)
            cover.layoutIfNeeded()
            covers[key, default: []].append(cover)
        }
    }

    @objc private func uncover(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        covers.removeValue(forKey: ObjectIdentifier(scene))?.forEach { $0.removeFromSuperview() }
    }
}

extension EnvironmentValues {
    @Entry var phoneChatVisible = true
}

/// Size each row to its tallest label. Paired actions stack before either
/// caption wraps, while the call controls always share a single row.
struct PhoneGridLayout: Layout {
    enum Columns {
        case choices
        case singleRow
        case adaptive(minimum: CGFloat, limit: Int)
    }

    var columns: Columns = .choices
    var spacing: CGFloat = 10

    private struct Metrics {
        let width: CGFloat
        let count: Int
        let cellWidth: CGFloat
        let heights: [CGFloat]
    }

    private func metrics(_ views: Subviews, width: CGFloat?) -> Metrics {
        let total = max(1, views.count)
        func idealWidth() -> CGFloat {
            let ideal = views.map { $0.sizeThatFits(.unspecified).width.rounded(.up) }.max() ?? 0
            return ideal * CGFloat(total) + spacing * CGFloat(total - 1)
        }
        let width = width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? idealWidth()
        let count: Int
        switch columns {
        case .choices: count = width < idealWidth() ? 1 : total
        case .singleRow: count = total
        case let .adaptive(minimum, limit):
            let fitting = (width + spacing) / (minimum + spacing)
            count = max(1, Int(min(CGFloat(min(total, limit)), fitting)))
        }
        var cell = max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
        // On odd-width phones keep paired choices identical down to the pixel.
        // Put the fractional remainder in the gap and align both outside edges.
        if case .choices = columns, count > 1 { cell.round(.down) }
        var heights = [CGFloat](repeating: 0, count: (views.count + count - 1) / count)
        for (index, view) in views.enumerated() {
            let height = view.sizeThatFits(.init(width: cell, height: nil)).height
            heights[index / count] = max(heights[index / count], height)
        }
        return Metrics(width: width, count: count, cellWidth: cell, heights: heights)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let grid = metrics(subviews, width: proposal.width)
        return CGSize(width: grid.width, height: grid.heights.reduce(0, +) + CGFloat(max(0, grid.heights.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let grid = metrics(subviews, width: bounds.width)
        let stride = grid.count > 1 ? (bounds.width - grid.cellWidth) / CGFloat(grid.count - 1) : 0
        var y = bounds.minY
        for (index, view) in subviews.enumerated() {
            let column = index % grid.count
            let height = grid.heights[index / grid.count]
            let x = bounds.minX + CGFloat(column) * stride
            view.place(at: CGPoint(x: x, y: y), proposal: .init(width: grid.cellWidth, height: height))
            if column == grid.count - 1 { y += height + spacing }
        }
    }
}

/// Share spare width between the actions. Keep their natural labels intact,
/// and switch to full-width rows when a translation or Dynamic Type needs it.
struct PhoneActionRowLayout: Layout {
    private let spacing: CGFloat = 10

    private func frames(for subviews: Subviews, width: CGFloat?) -> [CGRect] {
        guard !subviews.isEmpty else { return [] }
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let ideal = widths.reduce(0, +) + CGFloat(widths.count - 1) * spacing
        let available = width.flatMap { $0.isFinite ? $0 : nil } ?? ideal
        let stacked = available < ideal
        let extra = (available - ideal) / CGFloat(widths.count)
        var origin = CGPoint.zero
        return subviews.indices.map { index in
            let width = stacked ? available : widths[index] + extra
            let height = subviews[index].sizeThatFits(.init(width: width, height: nil)).height
            let frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
            if stacked { origin.y += height + spacing }
            else { origin.x += width + spacing }
            return frame
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(for: subviews, width: proposal.width).reduce(CGRect.zero) { $0.union($1) }.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(for: subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }
}

struct PhoneSectionIcon: LabelStyle {
    var colors: ChirpTheme.Swatch = (ChirpTheme.accentSubtle, ChirpTheme.accent)
    var text: Color = ChirpTheme.ink
    var artwork: GullArtwork.Pose?
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            if let artwork {
                SettingsArt(pose: artwork, tint: colors.fill, size: min(side, 48))
            } else {
                configuration.icon.font(.body.weight(.medium)).foregroundStyle(colors.ink)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: min(side, 48), height: min(side, 48))
                    .background(colors.fill, in: .rect(cornerRadius: 10))
                    .accessibilityHidden(true)
            }
            configuration.title.foregroundStyle(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minHeight: 44)
    }
}

/// These prefixes identify a row. Keep the two halves together when the user's
/// text size leaves too little room for all twelve digits on one line.
struct PhoneIdentifierPrefix: View {
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: value).fixedSize()
            Text(verbatim: "\(value.prefix(6))\n\(value.dropFirst(6))")
                .fixedSize(horizontal: false, vertical: true)
        }
        .monospaced()
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityLabel(Text(verbatim: value).speechSpellsOutCharacters())
    }
}

struct PhoneAccountPrefix: View {
    let value: String
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        ViewThatFits(in: .horizontal) {
            MessageText("账号 \(value)").fixedSize()
            VStack(alignment: alignment, spacing: 3) {
                Text("账号")
                PhoneIdentifierPrefix(value: value)
            }
        }
    }
}

/// The secure and readable editors share the same draft, keyboard and focus.
struct PhonePasswordInput<Focus: Hashable>: View {
    let title: LocalizedStringKey
    let hint: LocalizedStringKey
    let identifier: String
    @Binding var text: String
    @Binding var revealed: Bool
    let focus: FocusState<Focus>.Binding
    let field: Focus
    let invalid: Bool
    var contentType: UITextContentType = .password
    var keyboard: UIKeyboardType = .default
    var show: LocalizedStringKey = "显示房间密码"
    var hide: LocalizedStringKey = "隐藏房间密码"
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let prompt = Text(hint).foregroundColor(ChirpTheme.muted)
        HStack(spacing: 6) {
            Group {
                if revealed { TextField(title, text: $text, prompt: prompt) }
                else { SecureField(title, text: $text, prompt: prompt) }
            }
            .focused(focus, equals: field)
            .textContentType(contentType).keyboardType(keyboard)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .privacySensitive()
            .accessibilityLabel(Text(title))
            .accessibilityIdentifier(identifier)
            Button {
                revealed.toggle()
                focus.wrappedValue = field
            } label: {
                Label(revealed ? hide : show, systemImage: revealed ? "eye.slash" : "eye")
                    .labelStyle(.iconOnly).foregroundStyle(ChirpTheme.secondary)
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier + "-visibility")
            .padding(.vertical, -9).padding(.trailing, -8)
        }
        .chirpInput(isFocused: focus.wrappedValue == field, invalid: invalid) { focus.wrappedValue = field }
        .onChange(of: phase) { if phase != .active { revealed = false } }
        .onChange(of: enabled) { if !enabled { revealed = false } }
        .onDisappear { revealed = false }
    }
}

/// Only public IDs and fingerprints belong here. Group digits for comparison,
/// but copy, share and announce the original value, including any leading zeroes.
struct PhoneReferenceValue: View {
    let title: LocalizedStringKey
    let value: String
    var share = false
    var valueIdentifier: String?
    enum Size {
        case regular, compact, condensed

        var font: Font {
            switch self {
            case .regular: .callout
            case .compact: .subheadline
            case .condensed: .footnote
            }
        }
    }

    var size: Size = .regular
    var groupBase64URL = false
    @Environment(\.locale) private var locale
    @State private var copied: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: size == .condensed ? 0 : 4) {
            ViewThatFits(in: .horizontal) {
                HStack { heading.fixedSize(); Spacer(minLength: 4); actions.fixedSize() }
                VStack(alignment: .leading, spacing: 0) { heading; actions }
            }
            let identifier = ReferenceIdentifier(value: value, groupBase64URL: groupBase64URL)
            IdentifierLayout(groups: identifier.groups, characterCount: value.utf8.count) {
                Text(identifier.displayValue)
                    .font(size.font.monospaced())
                    .lineSpacing(size == .regular ? 4 : 2)
                    .foregroundStyle(ChirpTheme.ink).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text(verbatim: value).speechSpellsOutCharacters())
                    .accessibilityIdentifier(valueIdentifier ?? "", isEnabled: valueIdentifier != nil)
            }
            .environment(\.layoutDirection, .leftToRight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, size == .condensed ? 8 : 12)
            .padding(.vertical, size == .regular ? 12 : size == .compact ? 8 : 6)
            .background(ChirpTheme.surfaceSubtle, in: .rect(cornerRadius: 12))
        }
        .privacySensitive()
        .onChange(of: value) { copied = nil }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            copied = nil
        }
    }

    private var heading: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(ChirpTheme.ink)
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Button {
                UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: value]],
                                             options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                copied = UUID()
                AccessibilityNotification.Announcement(LocalizedMessage("已复制到本机，2 分钟后失效。").localized(in: locale)).post()
            } label: {
                copyLabel.frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .accessibilityLabel(Text("复制 \(Text(title))"))
            .accessibilityHint("仅复制到本机，2 分钟后失效。")
            .accessibilityIdentifier("copy-reference")
            if share {
                ShareLink(item: value) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .accessibilityHint(Text(title))
            }
        }
        .font(.subheadline.weight(.medium)).foregroundStyle(ChirpTheme.accent)
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    @ViewBuilder private var copyLabel: some View {
        if copied == nil {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.doc").accessibilityHidden(true)
                Text("复制")
            }
        } else {
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                    Text("已复制到本机")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ChirpTheme.success.foreground)
                Text("2 分钟后失效")
                    .font(.caption).foregroundStyle(ChirpTheme.secondary)
            }
        }
    }
}

/// Keep dismissal in reach even when the explanation needs to scroll.
struct PhoneFailureTray: View {
    let failure: ClientFailure
    var explanation: LocalizedMessage?
    let dismiss: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.verticalSizeClass) private var heightClass

    var body: some View {
        let message = explanation?.localized(in: locale) ?? failure.localized(in: locale)
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(minHeight: 44).accessibilityHidden(true)
            ScrollView {
                Text(verbatim: message).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .padding(.vertical, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: heightClass == .compact ? 84 : 140)
            .fixedSize(horizontal: false, vertical: true)
            .id(message)
            Button(action: dismiss) {
                Label("关闭", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly).font(.title3)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityIdentifier("dismiss-failure")
        }
        .font(.callout)
        .padding(.leading, 14).padding(.vertical, 4)
        .frame(maxWidth: 620)
        .chirpNotice(ChirpTheme.danger, radius: 16)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .onChange(of: message, initial: true) { AccessibilityNotification.Announcement(message).post() }
    }
}

/// Keep errors readable above the keyboard and tab bar. Even a long message
/// must leave room for the control that can correct it.
struct PhoneNoticeTray<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content().fixedSize(horizontal: false, vertical: true)
            ScrollView { content() }
        }
        .frame(maxWidth: 620, maxHeight: 152)
        .fixedSize(horizontal: false, vertical: true)
        .background(ChirpTheme.raised, in: .rect(cornerRadius: 16))
        .clipShape(.rect(cornerRadius: 16))
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }
}

/// A common title line for the four tabs. Native navigation bars take over
/// at the first push, so no second toolbar is needed at the root.
struct PhoneTabHeading<Actions: View>: View {
    let title: LocalizedStringKey
    let server: String?
    @ViewBuilder let actions: () -> Actions

    init(_ title: LocalizedStringKey, server: String? = nil,
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.title = title
        self.server = server
        self.actions = actions
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(ChirpTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                    .lineLimit(1).minimumScaleFactor(0.78)
                if let server {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.fill").imageScale(.small).accessibilityHidden(true)
                        Text(verbatim: server).lineLimit(1).truncationMode(.middle)
                    }
                    .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                    .privacySensitive()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .frame(minHeight: 48)
        .padding(.horizontal, 2)
        .textCase(nil)
    }
}

/// Search remains in the current tab, including when the result list is empty.
struct PhoneDirectorySearch: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    let identifier: String
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(ChirpTheme.secondary)
                    .accessibilityHidden(true)
                TextField(prompt, text: $text)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .accessibilityIdentifier("\(identifier)-search-field")
                if !text.isEmpty {
                    Button("清除搜索", systemImage: "xmark.circle.fill") {
                        text = ""
                        focused = true
                    }
                    .labelStyle(.iconOnly)
                    .frame(width: 44, height: 44).contentShape(.rect)
                    .padding(.vertical, -10).padding(.trailing, -10)
                    .foregroundStyle(ChirpTheme.secondary)
                }
            }
            .chirpInput(isFocused: focused) { focused = true }
            Button("取消", action: cancel).fixedSize().frame(minHeight: 44)
                .accessibilityIdentifier("\(identifier)-cancel-search")
        }
        .buttonStyle(.borderless)
        .onAppear { focused = true }
    }
}

/// Keep the illustration outside the identity and status text on narrow sheets.
struct PhoneCoastalHeading<Content: View>: View {
    let scene: CoastScene
    var compact = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .foregroundStyle(ChirpTheme.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: compact ? 40 : 68, alignment: .leading)
            .padding(compact ? 12 : 16).padding(.trailing, 76)
            .background {
                GeometryReader { proxy in
                    CoastalCover(daylight: scene, textWidth: max(0, proxy.size.width - 98))
                }
            }
            .clipShape(.rect(cornerRadius: 20))
    }
}

struct PhonePageSummary<Action: View>: View {
    let title: LocalizedMessage
    let detail: LocalizedMessage
    let pose: GullArtwork.Pose
    let action: Action

    init(title: LocalizedMessage, detail: LocalizedMessage, pose: GullArtwork.Pose,
         @ViewBuilder action: () -> Action = { EmptyView() }) {
        self.title = title
        self.detail = detail
        self.pose = pose
        self.action = action()
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                MessageText(title)
                    .font(.system(.headline, design: .rounded, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(ChirpTheme.ink)
                MessageText(detail).font(.footnote).lineSpacing(2)
                    .foregroundStyle(ChirpTheme.secondary)
                action
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            GullArtwork(pose: pose, size: 80)
        }
        .textCase(nil)
        .padding(.bottom, 4)
    }
}

private struct PhonePanel: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background(ChirpTheme.surface, in: shape)
            .overlay {
                shape.strokeBorder(contrast == .increased ? ChirpTheme.border : ChirpTheme.separator,
                                   lineWidth: contrast == .increased ? 1 : 1 / scale)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func phoneDestructiveLabel() -> some View {
        let tone = ChirpTheme.danger
        return labelStyle(PhoneSectionIcon(colors: (tone.background, tone.foreground), text: tone.foreground))
    }

    /// Compact actions still have a full-height touch target in a list or form.
    func phoneAction(_ tone: ChirpButtonStyle<RoundedRectangle>.Tone = .secondary, expand: Bool = false,
                     outlined: Bool = false) -> some View {
        buttonStyle(ChirpButtonStyle(shape: RoundedRectangle(cornerRadius: 13), tone: tone,
                                     fullSize: expand, compact: true, outlined: outlined))
    }

    func phonePanel(radius: CGFloat = 20) -> some View {
        modifier(PhonePanel(radius: radius))
    }

    func phoneFooter() -> some View {
        padding(.horizontal, 20).padding(.vertical, 10)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
            .background(ChirpTheme.raised)
            .overlay(alignment: .top) { Divider().overlay(ChirpTheme.separator).accessibilityHidden(true) }
    }
}

#endif
