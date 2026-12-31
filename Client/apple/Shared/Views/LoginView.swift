import ChirpMLS
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif
#if os(iOS)
import PhotosUI

/// Inspect the picker’s temporary file in place, with the same byte and pixel
/// limits as Files. Only the decoded string outlives the transfer.
private struct ScannedPhoto: Transferable {
    let code: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            ScannedPhoto(code: try DevicePairingImages.request(fromImage: file.file))
        }
    }
}

private struct CodeActionLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(.rect)
    }
}
#endif

struct CodeInput: View {
    enum Purpose { case server, verification }

    let purpose: Purpose
    #if os(iOS)
    var onCanvas = false
    #endif
    let use: (String) -> Void
    @State private var camera = false
    @State private var scannedCode: String?
    @State private var image = false
    @State private var importAfterCamera = false
    #if os(iOS)
    @State private var showingPhotos = false
    @State private var photo: PhotosPickerItem?
    @State private var showingManualEntry = false
    #endif
    @State private var failure: LocalizedStringKey?

    var body: some View {
        VStack(spacing: 14) {
            #if os(iOS)
            Button { failure = nil; camera = true } label: {
                Label("扫描二维码", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity, minHeight: 30)
            }
            .chirpPrimaryAction()
            .accessibilityIdentifier("scan-code")
            PhoneGridLayout { otherSources }
            if photo != nil { ProgressView("正在读取二维码…") }
            #else
            HStack(spacing: 12) { sources }
            #endif
        }
        #if os(iOS)
        .disabled(photo != nil)
        #endif
        .labelStyle(.titleAndIcon)
        .frame(maxWidth: purpose == .verification ? 460 : .infinity)
        #if os(iOS)
        .chirpBorderedButtons()
        #endif
        .controlSize(.large)
        .sheet(isPresented: $camera, onDismiss: {
            // A scan can open the verification sheet. Finish dismissing the camera first.
            if importAfterCamera {
                importAfterCamera = false
                scannedCode = nil
                #if os(iOS)
                showingPhotos = true
                #else
                image = true
                #endif
                return
            }
            if let scannedCode {
                self.scannedCode = nil
                accept(scannedCode)
            }
        }) {
            DevicePairingCameraView(serverInvite: purpose == .server, onCode: scanned, choosePhoto: {
                importAfterCamera = true
                camera = false
            }).chirpSheet()
        }
        .fileImporter(isPresented: $image, allowedContentTypes: [.image]) { result in
            if case .failure(let error) = result, (error as? CocoaError)?.code == .userCancelled { return }
            do { accept(try DevicePairingImages.request(fromImage: result.get())) }
            catch { showFailure(error) }
        }
        if let failure {
            Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(ChirpTheme.danger.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    #if os(iOS)
    @ViewBuilder private var otherSources: some View {
        Menu {
            Button("从照片选择", systemImage: "photo.on.rectangle") { failure = nil; showingPhotos = true }
            Button("选择文件", systemImage: "folder") { failure = nil; image = true }
        } label: {
            CodeActionLabel(title: "导入二维码图片", systemImage: "photo")
        }
        .buttonStyle(ChirpButtonStyle(shape: RoundedRectangle(cornerRadius: 15), tone: .neutral, outlined: onCanvas))
        .accessibilityIdentifier("import-code")
        .photosPicker(isPresented: $showingPhotos, selection: $photo, matching: .images, preferredItemEncoding: .current)
        .task(id: photo) {
            guard let photo else { return }
            defer { if self.photo == photo { self.photo = nil } }
            do {
                guard let result = try await photo.loadTransferable(type: ScannedPhoto.self) else {
                    throw DevicePairingError.noQRCode
                }
                guard !Task.isCancelled else { return }
                accept(result.code)
            } catch {
                guard !Task.isCancelled else { return }
                showFailure(error)
            }
        }
        if purpose == .server {
            Button {
                failure = nil
                showingManualEntry = true
            } label: {
                CodeActionLabel(title: "输入连接码", systemImage: "keyboard")
            }
            .buttonStyle(ChirpButtonStyle(shape: RoundedRectangle(cornerRadius: 15), tone: .neutral, outlined: onCanvas))
            .accessibilityLabel("手动输入服务器连接码")
            .accessibilityIdentifier("manual-invite")
            .sheet(isPresented: $showingManualEntry) {
                ManualInviteSheet(use: accept)
            }
        }
    }
    #else
    @ViewBuilder private var sources: some View {
        Button { failure = nil; camera = true } label: {
            Label("扫描二维码", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity, minHeight: 24)
        }
        .macAction(.primary)
        .accessibilityIdentifier("scan-code")
        Button { failure = nil; image = true } label: {
            Label("导入二维码图片", systemImage: "photo").frame(maxWidth: .infinity, minHeight: 24)
        }
        .macStandardAction()
        .accessibilityIdentifier("import-code")
    }
    #endif

    private func scanned(_ code: String) {
        scannedCode = code
        camera = false
    }

    private func showFailure(_ error: Error) {
        if case DevicePairingError.imageTooLarge = error {
            failure = "二维码图片过大，请选择不超过 8 MB、4096 × 4096 像素的图片。"
        } else {
            failure = "请选择包含一个 Chirp 二维码的图片"
        }
    }

    private func accept(_ code: String) {
        failure = nil
        use(code)
    }
}

private struct ServerInviteField: View {
    @Binding var text: String
    let invalid: Bool
    #if os(macOS)
    let onPaste: () -> Void
    let onCheck: () -> Void
    #endif
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            #if os(macOS)
            TextField("服务器连接码", text: $text,
                      prompt: Text("粘贴或输入完整连接码").foregroundColor(ChirpTheme.muted))
                .font(.system(size: 14))
                .autocorrectionDisabled()
                .frame(minHeight: 28)
                .focused($focused)
                .privacySensitive()
                .accessibilityLabel("服务器连接码")
                .accessibilityIdentifier("server-invite")
            #else
            let axis = Axis.vertical
            TextField("服务器连接码", text: $text,
                      prompt: Text(verbatim: "chirp://connect?…").foregroundColor(ChirpTheme.muted), axis: axis)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .font(.system(.subheadline, design: .monospaced))
                .lineLimit(1...5)
                .focused($focused)
                .submitLabel(.done)
                .privacySensitive()
                .accessibilityLabel("服务器连接码")
                .accessibilityIdentifier("server-invite")
            #endif
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Label("清除连接码", systemImage: "xmark.circle.fill")
                        #if os(macOS)
                        .frame(width: 32, height: 32).contentShape(.rect)
                        #else
                        .frame(width: 44, height: 44).contentShape(.rect)
                        #endif
                }
                .help("清除连接码")
                .accessibilityIdentifier("clear-invite")
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .chirpPlainHover()
                .foregroundStyle(ChirpTheme.secondary)
                .padding(.vertical, -9)
                #if os(iOS)
                .padding(.trailing, -10)
                #endif
            }
            #if os(macOS)
            if text.isEmpty {
                Button(action: onPaste) {
                    Label("粘贴", systemImage: "doc.on.clipboard")
                }
                .macAction(.secondary, compact: true)
                .accessibilityLabel("粘贴连接码")
                .help("粘贴连接码")
                .accessibilityIdentifier("paste-invite")
                .padding(.vertical, -2).padding(.trailing, -4)
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(action: onCheck) {
                    HStack(spacing: 5) {
                        Text("下一步")
                        Image(systemName: "arrow.right").accessibilityHidden(true)
                    }
                }
                .macAction(.primary, compact: true)
                .help("检查连接码")
                .accessibilityIdentifier("check-invite")
                .disabled(invalid)
                .padding(.vertical, -2).padding(.trailing, -4)
            }
            #endif
        }
        .chirpInput(isFocused: focused, invalid: invalid) { focused = true }
        .controlSize(.large)
        .onAppear { if text.isEmpty { focused = true } }
    }
}

private struct InvalidInviteNotice: View {
    var body: some View {
        let message: LocalizedStringKey = "连接码无效，请检查是否复制完整。"
        return Label(message, systemImage: "exclamationmark.triangle")
            #if os(macOS)
            .font(.callout)
            #else
            .font(.footnote)
            #endif
            .foregroundStyle(ChirpTheme.danger.foreground)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("invalid-invite")
    }
}

#if os(iOS)
private struct ManualInviteSheet: View {
    let use: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var inputHeight: CGFloat = 124
    @State private var draft = ""

    private var input: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let preview = try? ServerConnection(invite: input)
        let valid = preview != nil
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("输入或粘贴管理员提供的完整连接码。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    HStack(spacing: 10) {
                        ServerInviteField(text: $draft, invalid: !draft.isEmpty && !valid).onSubmit(submit)
                        if draft.isEmpty {
                            PasteButton(payloadType: String.self) { items in
                                guard draft.isEmpty, let text = items.first else { return }
                                draft = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                            .labelStyle(.titleAndIcon)
                            .buttonBorderShape(.capsule)
                            .controlSize(.large)
                            .fixedSize()
                            .frame(minWidth: 48, minHeight: 48)
                            .contentShape(.capsule)
                            .accessibilityLabel("粘贴连接码")
                            .accessibilityIdentifier("paste-invite")
                        }
                    }
                    if let preview {
                        Label {
                            Text(verbatim: preview.authority)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "server.rack").foregroundStyle(ChirpTheme.accent)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ChirpTheme.ink)
                        .privacySensitive()
                    } else if !draft.isEmpty {
                        InvalidInviteNotice()
                    }
                }
                .padding(20)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                    inputHeight = height
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(ChirpTheme.canvas)
            .navigationTitle("输入连接码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("cancel-invite")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("下一步", action: submit)
                        .buttonStyle(.glassProminent)
                        .tint(ChirpTheme.accent)
                        .disabled(!valid)
                        .accessibilityIdentifier("submit-invite")
                }
            }
        }
        .chirpSheet()
        .presentationDetents([.height(inputHeight + 80)])
        .presentationContentInteraction(.scrolls)
        .presentationDragIndicator(.visible)
        .onChange(of: draft) { previous, current in
            // A vertically expanding text field may insert a trailing return.
            // Treat that key as Done, but never auto-submit a pasted link.
            if !previous.isEmpty && current == previous + "\n" {
                draft = previous
                submit()
            }
        }
    }

    private func submit() {
        guard (try? ServerConnection(invite: input)) != nil else { return }
        use(input)
        dismiss()
    }
}
#endif

/// Keep related actions at their natural width, in reading order, even when
/// the translated titles need a second row inside a sheet.
struct LoginActions<Content: View>: View {
    var centered = false
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { content }.fixedSize()
            VStack(alignment: centered ? .center : .trailing, spacing: 10) { content }
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .trailing)
        #else
        PhoneActionRowLayout { content }
        #endif
    }
}

extension View {
    func loginAction(_ tone: ChirpButtonStyle<RoundedRectangle>.Tone, compact: Bool = false) -> some View {
        #if os(macOS)
        macAction(tone == .teal || tone == .violet ? .primary : tone, compact: compact)
        #else
        buttonStyle(ChirpButtonStyle(shape: RoundedRectangle(cornerRadius: compact ? 13 : 16),
                                     tone: tone, fullSize: !compact, compact: compact, outlined: true))
        #endif
    }

    #if os(iOS)
    func phoneTextAction() -> some View {
        buttonStyle(PhoneLoginLinkStyle())
    }
    #endif

    func loginPanel() -> some View {
        #if os(macOS)
        macPanel()
        #else
        phonePanel(radius: 18)
        #endif
    }
}

#if os(macOS)
/// Centre the form independently of its feedback. On short windows the two
/// blocks scroll together instead of clipping the message or covering actions.
struct MacLoginLayout: Layout {
    let availableHeight: CGFloat

    static func formOffset(height: CGFloat, form: CGFloat, feedback: CGFloat) -> CGFloat {
        max(0, min((height - form) / 2, height - form - feedback))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = ProposedViewSize(width: proposal.width, height: nil)
        let form = subviews[0].sizeThatFits(size)
        let feedback = subviews[1].sizeThatFits(size)
        return CGSize(width: proposal.width ?? max(form.width, feedback.width),
                      height: max(availableHeight, form.height + feedback.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = ProposedViewSize(width: bounds.width, height: nil)
        let form = subviews[0].sizeThatFits(size).height
        let feedback = subviews[1].sizeThatFits(size).height
        let y = bounds.minY + Self.formOffset(height: bounds.height, form: form, feedback: feedback)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: y), proposal: size)
        subviews[1].place(at: CGPoint(x: bounds.minX, y: y + form), proposal: size)
    }
}

/// Keep the gull fixed while long forms scroll independently.
private struct MacWelcomeArtwork: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 11) {
                Image(.chirpBrandMark)
                    .resizable().scaledToFit()
                    .frame(width: 34, height: 34)
                    .background(ChirpTheme.markBackground)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                    }
                    .accessibilityHidden(true)
                Text("Chirp").tracking(-0.9)
            }
            .font(.system(size: 27, weight: .bold, design: .rounded))
            Spacer(minLength: 8)
            Text("为你的声音加一把锁。")
                .font(.system(size: 36, weight: .semibold))
            Label("数据受后量子端到端加密保护", systemImage: "lock.shield.fill")
                .font(.system(size: 14, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white)
        .padding(44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background { sea.ignoresSafeArea() }
    }

    private var sea: some View {
        WelcomePainting()
            .opacity(contrast == .increased ? 0.65 : scheme == .dark ? 0.78 : 1)
            .background(ChirpTheme.welcomeSea)
    }
}

struct MacConnectionEditor: View {
    @Binding var invite: String
    let scan: () -> Void
    let chooseImage: () -> Void
    @State private var draft = ""
    @State private var pasteFailed = false
    @State private var showError = false

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("服务器连接码").font(.headline).fixedSize()
                if let destination = try? ServerConnection(invite: trimmed) {
                    Spacer(minLength: 0)
                    Text(verbatim: destination.authority)
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.trailing).privacySensitive()
                }
            }
            ServerInviteField(text: $draft, invalid: showError, onPaste: paste, onCheck: submit)
                .onSubmit(submit)
                .onChange(of: draft) {
                    pasteFailed = false
                    showError = false
                }
                .onChange(of: invite, initial: true) { _, value in
                    if !value.isEmpty && value != draft {
                        draft = value
                        showError = (try? ServerConnection(invite: value.trimmingCharacters(in: .whitespacesAndNewlines))) == nil
                    } else if value.isEmpty && (try? ServerConnection(invite: trimmed)) != nil {
                        draft = ""
                        showError = false
                    }
                }
            if pasteFailed {
                Label("剪贴板里没有可用的连接码。请先复制完整的连接码。", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(ChirpTheme.danger.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            } else if showError {
                InvalidInviteNotice()
            }
            HStack(spacing: 12) {
                Rectangle().fill(ChirpTheme.separator).frame(height: 1)
                Text("或使用二维码").font(.callout).foregroundStyle(ChirpTheme.secondary).fixedSize()
                Rectangle().fill(ChirpTheme.separator).frame(height: 1)
            }
            .padding(.vertical, 6)
            HStack(spacing: 12) {
                Button(action: scan) {
                    Label("扫描二维码", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .accessibilityIdentifier("scan-code")
                Button(action: chooseImage) {
                    Label("导入二维码图片", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .accessibilityIdentifier("import-code")
            }
            .labelStyle(.titleAndIcon)
            .macStandardAction()
        }
    }

    private func submit() {
        let value = trimmed
        guard !value.isEmpty else { return }
        if (try? ServerConnection(invite: value)) != nil {
            pasteFailed = false
            showError = false
            invite = value
        } else {
            showError = true
        }
    }

    private func paste() {
        // Never echo unrelated clipboard contents into the invite field.
        guard let value = Self.pastedInvite(NSPasteboard.general.string(forType: .string)) else {
            pasteFailed = true
            return
        }
        pasteFailed = false
        showError = false
        draft = value
        invite = value
    }

    static func pastedInvite(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              (try? ServerConnection(invite: value)) != nil else { return nil }
        return value
    }
}
#endif

#if os(iOS)
private struct PhoneLoginLinkStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleOnly)
            .font(.body.weight(.medium))
            .foregroundStyle(enabled ? ChirpTheme.link : ChirpTheme.disabledForeground)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(configuration.isPressed ? ChirpTheme.accentSubtle : .clear,
                        in: .rect(cornerRadius: 14))
            .contentShape(.rect)
    }
}

/// Measure the form before allocating the remaining space to the sea. The
/// controls keep their identity when the clock notice or keyboard appears.
private enum PhoneLoginPage {
    case welcome, recent, returning, preview, accounts

    var coverFraction: CGFloat {
        switch self {
        case .welcome: 0.575
        case .returning: 0.42
        case .preview: 0.39
        case .recent: 0.375
        case .accounts: 0.35
        }
    }
}

private struct PhoneLoginColumn: Layout {
    let viewport: CGFloat
    let preferredCover: CGFloat

    private func heights(_ views: Subviews, width: CGFloat?) -> (cover: CGFloat, form: CGFloat) {
        let proposal = ProposedViewSize(width: width, height: nil)
        let header = views[0].sizeThatFits(proposal).height
        let content = views[1].sizeThatFits(proposal).height
        let cover = max(header, min(preferredCover, viewport - content))
        return (cover, max(content, viewport - cover))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (cover, form) = heights(subviews, width: proposal.width)
        return CGSize(width: proposal.width ?? subviews[1].sizeThatFits(.unspecified).width, height: cover + form)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (cover, form) = heights(subviews, width: bounds.width)
        subviews[0].place(at: bounds.origin, proposal: .init(width: bounds.width, height: cover))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + cover),
                          proposal: .init(width: bounds.width, height: form))
    }
}

private struct ShowingApplicationStatus: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension EnvironmentValues {
    @Entry var compactLoginForm = false
}

private struct PhoneLoginLayout<Settings: View, Form: View>: View {
    let page: PhoneLoginPage
    @ViewBuilder let settings: () -> Settings
    @ViewBuilder let form: () -> Form
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var heightClass
    @State private var position = ScrollPosition(edge: .top)
    @State private var showingStatus = false

    var body: some View {
        GeometryReader { geometry in
            let top = geometry.safeAreaInsets.top
            let viewport = geometry.size.height + top
            let compact = heightClass == .compact || typeSize.isAccessibilitySize || viewport < 520
            // A short keyboard viewport still has room for the site, the
            // focused field and its next action if the artwork steps aside.
            let editingAccount = compact && page == .accounts && viewport < 540
            let background = page == .accounts || page == .preview || page == .recent
                ? ChirpTheme.canvas : ChirpTheme.surface
            // A transient failure tray should use the spare space below the
            // login action before moving it out from under the user's thumb.
            let fullHeight = viewport + geometry.safeAreaInsets.bottom
            let fraction = page == .accounts && showingStatus ? 0.26 : page.coverFraction
            let cover = compact ? 0 : min(fullHeight * fraction, geometry.size.width * 1.3, 556)
            ScrollView {
                PhoneLoginColumn(viewport: viewport, preferredCover: cover) {
                    if editingAccount {
                        Color.clear.frame(height: top)
                    } else {
                        header
                            .padding(.top, top + 8)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .background {
                                if !compact {
                                    PhoneTideArtwork(headingHeight: top + 56)
                                        .padding(.bottom, -36)
                                }
                            }
                    }

                    VStack(alignment: .leading, spacing: 24) {
                        form().environment(\.compactLoginForm, editingAccount)
                        if page == .welcome || page == .recent { privacy }
                    }
                    .frame(maxWidth: 460, alignment: .leading)
                    .padding(.horizontal, geometry.size.width < 390 ? 20 : 24)
                    .padding(.top, editingAccount ? 6 : compact ? 16 : page == .returning ? 42 : page == .accounts ? 18 : 32)
                    .padding(.bottom, editingAccount ? 12 : 28)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(background, in: .rect(topLeadingRadius: compact ? 0 : 32,
                                                      topTrailingRadius: compact ? 0 : 32))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition($position)
            .onPreferenceChange(ShowingApplicationStatus.self) { showingStatus = $0 }
            .onChange(of: page) { position.scrollTo(edge: .top) }
            .ignoresSafeArea(.container, edges: .top)
            .background(background.ignoresSafeArea())
        }
    }

    private var header: some View {
        HStack {
            HStack(spacing: 10) {
                Image(.chirpBrandMark)
                    .resizable().scaledToFit()
                    .frame(width: 35, height: 35)
                    .background(ChirpTheme.markBackground)
                    .clipShape(.rect(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                Text("Chirp").tracking(-0.7)
            }
            .font(.system(.title2, design: .rounded, weight: .bold))
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            settings()
                .font(.title3.weight(.medium))
                .buttonStyle(ChirpGlassCircleStyle(side: 44))
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .foregroundStyle(ChirpTheme.ink)
        .padding(.horizontal, 22)
    }

    private var privacy: some View {
        let encryption = Label("语音和消息端到端加密", systemImage: "lock")
        let design = Label("基于后量子加密设计", systemImage: "shield")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { encryption; design }.fixedSize()
            VStack(alignment: .leading, spacing: 8) { encryption; design }
        }
        .font(.footnote)
        .foregroundStyle(ChirpTheme.muted)
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}

/// The bright sky behind the status bar is opaque in both appearances.
private struct PhoneTideArtwork: View {
    let headingHeight: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let height = max(size.height, size.width / 2)
            let width = height * 3
            Image(.chirpTidePanorama)
                .resizable().interpolation(.high)
                .frame(width: width, height: height)
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0),
                                           .init(color: .black, location: 0.12)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .position(x: size.width * 0.54 - width * 0.18, y: size.height * 0.59 + height * 0.04)
                .opacity(size.height >= headingHeight + 68 ? 1 : 0)
        }
        .clipped()
        .overlay(alignment: .top) {
            LinearGradient(stops: [
                .init(color: ChirpTheme.hero, location: 0),
                .init(color: ChirpTheme.hero.opacity(0.97), location: 0.26),
                .init(color: ChirpTheme.hero.opacity(0.76), location: 0.51),
                .init(color: ChirpTheme.hero.opacity(0.20), location: 0.79),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .frame(height: min(headingHeight * 1.94, headingHeight + 90))
        }
        .background(ChirpTheme.hero)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
#endif

struct LoginView: View {
    @Bindable var app: ApplicationSession
    @State private var destination: ServerConnection?
    @State private var showingSettings = false
    @State private var recent = [RecentServers.Entry]()
    @State private var returningToLogin = false
    #if os(macOS)
    @Environment(MacWindowNavigation.self) private var navigation
    @State private var showServerPin = false
    @State private var showingCamera = false
    @State private var scannedCode: String?
    @State private var importAfterCamera = false
    @State private var showingImagePicker = false
    @State private var qrFailure: LocalizedStringKey?
    #endif

    #if os(macOS)
    private var showsMacConnectionTools: Bool {
        app.api == nil && destination == nil && !(app.savedLogin != nil && !app.needsManualSignIn)
    }
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            GeometryReader { proxy in
                let inset: CGFloat = 32
                HStack(spacing: 0) {
                    MacWelcomeArtwork()
                        .frame(width: WelcomePainting.panelWidth(in: proxy.size))
                    ScrollViewReader { reader in
                        ScrollView {
                            MacLoginLayout(availableHeight: proxy.size.height - 2 * inset) {
                                macLoginForm
                                macLoginFeedback
                            }
                            .frame(maxWidth: app.api == nil ? 452 : 476)
                            .padding(.horizontal, 40).padding(.vertical, inset)
                            .frame(maxWidth: .infinity)
                            .id("login-column")
                        }
                        .clipped()
                        .onChange(of: app.showingPairing ? nil : app.bannerFailure, initial: true) { _, failure in
                            if failure != nil { reader.scrollTo("login-column", anchor: .bottom) }
                        }
                        .background(ChirpTheme.canvas.ignoresSafeArea())
                    }
                }
            }
            .sheet(isPresented: $showingCamera, onDismiss: {
                if importAfterCamera {
                    importAfterCamera = false
                    scannedCode = nil
                    showingImagePicker = true
                    return
                }
                if let scannedCode {
                    self.scannedCode = nil
                    qrFailure = nil
                    app.invite = scannedCode
                }
            }) {
                DevicePairingCameraView(serverInvite: true, onCode: { code in
                    scannedCode = code
                    showingCamera = false
                }, choosePhoto: {
                    importAfterCamera = true
                    showingCamera = false
                }).chirpSheet()
            }
            .fileImporter(isPresented: $showingImagePicker, allowedContentTypes: [.image]) { result in
                if case .failure(let error) = result, (error as? CocoaError)?.code == .userCancelled { return }
                do {
                    qrFailure = nil
                    app.invite = try DevicePairingImages.request(fromImage: result.get())
                } catch {
                    if case DevicePairingError.imageTooLarge = error {
                        qrFailure = "二维码图片过大，请选择不超过 8 MB、4096 × 4096 像素的图片。"
                    } else {
                        qrFailure = "无法导入图片，请选择含有一个 Chirp 二维码的图片。"
                    }
                }
            }
            #else
            PhoneLoginLayout(page: phonePage) {
                settingsButton
            } form: {
                if app.needsManualSignIn {
                    Text(app.api == nil ? "连接服务器后，请手动登录。" : "请手动解锁登录，或选择其他登录方式。")
                        .foregroundStyle(ChirpTheme.secondary).fixedSize(horizontal: false, vertical: true)
                }
                form
            }
            // Only account forms own an inline keyboard. A presented editor
            // should leave the illustration behind the sheet undisturbed.
            .ignoresSafeArea(.keyboard, edges: phonePage == .accounts ? [] : .bottom)
            #endif
        }
        #if os(macOS)
        .toolbar(removing: .title)
        .toolbar {
            if showsMacConnectionTools {
                ToolbarSpacer(.flexible, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    Button("设置", systemImage: "gearshape") { showingSettings = true }
                        .labelStyle(.titleAndIcon)
                        .help("设置…")
                        .accessibilityIdentifier("login-settings")
                }
            }
        }
        .focusedSceneValue(\.chirpLoginSettings, $showingSettings)
        .onChange(of: app.needsManualSignIn) { _, required in
            if required { showServerPin = true }
        }
        .onChange(of: navigation.pending, initial: true) { _, requested in
            guard let requested else { return }
            navigation.pending = nil
            if requested == .account { showingSettings = true }
        }
        #endif
        .sheet(isPresented: $showingSettings) { LoginSettingsView(app: app).chirpSheet() }
        .onChange(of: app.invite, initial: true) { _, value in
            // Preview only a fully parsed link. Connecting still performs all pin checks.
            destination = try? ServerConnection(invite: value.trimmingCharacters(in: .whitespacesAndNewlines))
            if value.isEmpty {
                recent = (try? DeviceIdentityStore.recentServers().entries) ?? []
            } else {
                returningToLogin = false
            }
            #if os(macOS)
            showServerPin = app.needsManualSignIn
            if destination != nil { qrFailure = nil }
            #endif
        }
        .onChange(of: app.busy) {
            // Clearing local data while already on the chooser must also
            // remove any rows that were rendered before the Keychain wipe.
            if !app.busy && app.api == nil && app.invite.isEmpty {
                recent = (try? DeviceIdentityStore.recentServers().entries) ?? []
                if recent.isEmpty { returningToLogin = false }
            }
        }
        .onChange(of: app.invite) { if app.api == nil && !app.busy { app.failure = nil } }
        #if os(iOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if app.busy && app.pairing == nil && !app.savingRegistrationBackup {
                HStack {
                    ChirpProgressNotice(connecting: app.api == nil)
                    if app.resumingLaunch {
                        Button("手动登录") { app.signInManually() }.padding(.trailing)
                    }
                }
            }
        }
        #endif
    }

    #if os(macOS)
    private var macLoginForm: some View {
        VStack(spacing: 22) {
            NetworkClockNotice(clock: app.networkClock).disabled(app.busy)
            // The escape from automatic sign-in must stay enabled while the
            // session is busy. Don't present an inactive account picker behind it.
            if app.busy && app.resumingLaunch && app.pairing == nil {
                if let choice = app.savedLogin, let site = destination {
                    savedProfile(choice, site: site).privacySensitive()
                }
                LoginActions(centered: true) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(app.savedLogin == nil ? "正在连接服务器…" : "正在自动登录…")
                            .foregroundStyle(ChirpTheme.secondary)
                    }
                    Button("手动登录", systemImage: "person.crop.circle") { app.signInManually() }
                        .macSecondaryAction()
                        .accessibilityIdentifier("manual-sign-in")
                }
            } else {
                form
            }
        }
    }

    private var macLoginFeedback: some View {
        VStack(spacing: 10) {
            MacSessionNotices(app: app)
            if app.needsManualSignIn {
                Text(app.api == nil ? "连接服务器后，请手动登录。" : "请手动解锁登录，或选择其他登录方式。")
                    .foregroundStyle(ChirpTheme.secondary)
            }
        }
        .padding(.top, 16)
        .frame(maxWidth: app.savedLogin == nil ? .infinity : 372)
        .frame(maxWidth: .infinity)
    }

    #else
    private var phonePage: PhoneLoginPage {
        if app.api != nil { return .accounts }
        if destination != nil { return app.savedLogin != nil && !app.needsManualSignIn ? .returning : .preview }
        return recent.isEmpty ? .welcome : .recent
    }

    private var settingsButton: some View {
        Button { showingSettings = true } label: {
            Label("设置", systemImage: "gearshape")
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .accessibilityIdentifier("login-settings")
    }
    #endif

    private var form: some View {
        VStack(alignment: .leading, spacing: 20) {
            #if os(iOS)
            NetworkClockNotice(clock: app.networkClock)
            #endif
            if let api = app.api {
                AccountAccessView(app: app, api: api).id(api.site.sid)
            } else if let choice = app.savedLogin, let site = destination, !app.needsManualSignIn {
                savedIdentity(choice, site: site)
            } else {
                connection
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(app.busy)
    }

    private func savedProfile(_ choice: SavedSignIn, site: ServerConnection) -> some View {
        VStack(spacing: 18) {
            #if os(iOS)
            SavedLoginPortrait(choice: choice, size: 96)
                .overlay { Circle().strokeBorder(ChirpTheme.ink.opacity(0.06)) }
            #else
            SavedLoginPortrait(choice: choice, size: 86)
                .padding(5)
                .background(ChirpTheme.accentSubtle, in: .circle)
            #endif
            VStack(spacing: 6) {
                Text(verbatim: choice.name)
                    #if os(iOS)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    #else
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    #endif
                    .foregroundStyle(ChirpTheme.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.caption2).accessibilityHidden(true)
                    Text(verbatim: site.authority)
                }
                .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
            }
        }
    }

    private func savedIdentity(_ choice: SavedSignIn, site: ServerConnection) -> some View {
        VStack(spacing: 20) {
            savedProfile(choice, site: site)
            #if os(iOS)
            VStack(spacing: 12) {
                continueLogin(choice, site: site).chirpPrimaryAction()
                switchAccount.phoneTextAction()
            }
            .padding(.top, 16)
            #else
            VStack(spacing: 8) {
                continueLogin(choice, site: site)
                    .macAction(.primary)
                    .keyboardShortcut(.defaultAction)
                switchAccount.macAction(.link)
            }
            .padding(.top, 6)
            #endif
        }
        .frame(maxWidth: .infinity)
        .privacySensitive()
    }

    private func continueLogin(_ choice: SavedSignIn, site: ServerConnection) -> some View {
        Button {
            app.run { try await app.continueSaved(site, choice: choice) }
        } label: {
            #if os(iOS)
            Label("继续登录", systemImage: "lock.open")
                .frame(maxWidth: .infinity, minHeight: 30)
            #else
            Label("继续登录", systemImage: "person.crop.circle.badge.checkmark")
                .frame(minWidth: 204, minHeight: 38)
            #endif
        }
        .controlSize(.large)
        .disabled(app.networkClock.status != .ready)
        .accessibilityIdentifier("continue-saved-login")
    }

    private var switchAccount: some View {
        Button {
            returningToLogin = true
            app.invite = ""
        } label: {
            Label("切换服务器或账号", systemImage: "arrow.left.arrow.right")
        }
        .accessibilityIdentifier("choose-server")
    }

    private var centerIntro: Bool {
        #if os(iOS)
        destination != nil || recent.isEmpty
        #else
        false
        #endif
    }

    @ViewBuilder private var connection: some View {
        VStack(alignment: centerIntro ? .center : .leading, spacing: 10) {
            Group {
                #if os(iOS)
                Text(destination == nil ? "连接服务器" : "确认服务器")
                    .font(.system(.title, design: .rounded, weight: .bold))
                #else
                Text(destination == nil ? "连接服务器" : "确认服务器")
                    .font(.system(size: 29, weight: .semibold))
                #endif
            }.foregroundStyle(ChirpTheme.ink).accessibilityAddTraits(.isHeader)
            if destination != nil {
                Text("请通过可信渠道核对服务器地址和根指纹。")
                    .foregroundStyle(ChirpTheme.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if destination == nil && recent.isEmpty {
                #if os(macOS)
                Text("使用管理员发来的连接码或二维码。")
                    .font(.system(size: 14)).foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                #else
                Text("扫描管理员发来的二维码，或输入连接码。")
                    .foregroundStyle(ChirpTheme.secondary).fixedSize(horizontal: false, vertical: true)
                #endif
            }
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, alignment: centerIntro ? .center : .leading)
        .multilineTextAlignment(centerIntro ? .center : .leading)
        #endif
        if let destination {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: "server.rack")
                        .font(.title3.weight(.medium)).foregroundStyle(ChirpTheme.accent)
                        .frame(width: 40, height: 40)
                        .background(ChirpTheme.accentSubtle, in: .rect(cornerRadius: 12))
                        .accessibilityHidden(true)
                    destinationTitle(destination)
                }
                .padding(.bottom, 6)
                Divider()
                #if os(macOS)
                DisclosureGroup("核对服务器根指纹", isExpanded: $showServerPin) {
                    MacReferenceValue(title: "服务器根指纹", value: destination.pin.base64URL,
                                      showsHeading: false, groupBase64URL: true)
                        .accessibilityIdentifier("connection-fingerprint")
                }
                #else
                DisclosureGroup {
                    VStack(spacing: 12) {
                        PhoneReferenceValue(title: "服务器根指纹", value: destination.pin.base64URL,
                                            valueIdentifier: "connection-fingerprint", groupBase64URL: true)
                        PhoneReferenceValue(title: "服务器编号", value: destination.sid.base64URL, groupBase64URL: true)
                    }
                } label: {
                    Text("核对服务器根指纹")
                        .frame(minHeight: 44)
                }
                #endif
            }
            #if os(macOS)
            .frame(maxWidth: .infinity, alignment: .leading)
            .disclosureGroupStyle(MacFormDisclosureStyle())
            #else
            .foregroundStyle(ChirpTheme.ink)
            #endif
            .padding(18).loginPanel()
            #if os(iOS)
            VStack(spacing: 10) {
                connectButton.chirpPrimaryAction()
                changeInvite.phoneTextAction()
            }
            #else
            LoginActions {
                changeInvite.macAction(.link)
                connectButton.macAction(.primary)
            }
            #endif
        } else {
            if app.invite.isEmpty, let last = recent.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text("最近使用").font(.subheadline.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                    serverButton(last, last: true)
                    if recent.count > 1 {
                        DisclosureGroup {
                            ForEach(recent.dropFirst()) { server in serverButton(server, last: false) }
                        } label: {
                            Text("其他服务器")
                                #if os(macOS)
                                .foregroundStyle(ChirpTheme.accent)
                                #endif
                                #if os(iOS)
                                .frame(minHeight: 44)
                                #endif
                        }
                        #if os(macOS)
                        .disclosureGroupStyle(MacFormDisclosureStyle())
                        #endif
                        .padding(.top, 4)
                    }
                }
            }
            #if os(iOS)
            CodeInput(purpose: .server, onCanvas: !recent.isEmpty) { app.invite = $0 }
                .padding(.top, recent.isEmpty ? 8 : 0)
            if !app.invite.isEmpty { InvalidInviteNotice() }
            #else
            MacConnectionEditor(invite: $app.invite, scan: {
                qrFailure = nil
                showingCamera = true
            }, chooseImage: {
                qrFailure = nil
                showingImagePicker = true
            })
            if let qrFailure {
                Label(qrFailure, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(ChirpTheme.danger.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, -9)
            }
            #endif
            if returningToLogin && app.invite.isEmpty && !recent.isEmpty {
                Button {
                    do { try app.showSavedSignIn() }
                    catch { app.failure = .capture(error) }
                } label: {
                    Label("返回上次登录", systemImage: "arrow.backward")
                        #if os(iOS)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                        #endif
                }
                #if os(macOS)
                .macAction(.link).frame(maxWidth: .infinity)
                #else
                .buttonStyle(.plain)
                .font(.body.weight(.medium)).foregroundStyle(ChirpTheme.link)
                #endif
                .accessibilityIdentifier("back-to-saved-login")
            }
        }
    }

    private func destinationTitle(_ destination: ServerConnection) -> some View {
        Text(verbatim: destination.authority)
            .font(.title3.weight(.semibold)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("connection-destination")
    }

    private func serverButton(_ server: RecentServers.Entry, last: Bool) -> some View {
        Button {
            app.run { try await app.connect(to: server) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "server.rack").foregroundStyle(ChirpTheme.accent)
                Text(verbatim: server.site.authority).font(.headline)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.right").foregroundStyle(ChirpTheme.accent)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(minHeight: 52)
            #if os(iOS)
            .loginPanel()
            .contentShape(.rect)
            #endif
        }
        #if os(macOS)
        .buttonStyle(MacCardButtonStyle(surface: .signIn))
        #else
        .buttonStyle(ChirpInteractiveCardStyle(radius: 18))
        #endif
        .privacySensitive()
        .accessibilityIdentifier(last ? "recent-server" : "other-server")
    }

    private var changeInvite: some View {
        Button {
            app.invite = ""
            app.failure = nil
        } label: {
            Label("更换连接码", systemImage: "arrow.left.arrow.right")
        }
        .controlSize(.large)
        .accessibilityIdentifier("change-invite")
    }

    private var connectButton: some View {
        Button { [expected = destination] in
            // A new deep link can arrive while the previous preview is on screen.
            guard let expected else { return }
            app.run {
                let input = app.invite.trimmingCharacters(in: .whitespacesAndNewlines)
                guard try ServerConnection(invite: input) == expected else { return }
                try await app.connect()
            }
        } label: {
            Label("确认并连接", systemImage: "arrow.right")
                #if os(iOS)
                .frame(maxWidth: .infinity, minHeight: 24)
                #endif
        }
        .controlSize(.large)
        .accessibilityIdentifier("connect-server")
        .disabled(destination == nil)
    }
}

struct SavedLoginPortrait: View {
    let choice: SavedSignIn
    var size: CGFloat = 72
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                AvatarPhoto(image: image)
                    .frame(width: size, height: size).clipShape(.circle)
            } else {
                ChirpInitial(name: choice.name, key: choice.pin.account.hexString, size: size)
            }
        }
        .accessibilityHidden(true)
        .task(id: choice.portrait) {
            image = nil
            guard let portrait = choice.portrait else { return }
            let preview = try? await AvatarImage.openPortrait(portrait, png: DeviceIdentityStore.portraitPNG())
            if !Task.isCancelled { image = preview }
        }
    }
}

private struct LoginSettingsView: View {
    let app: ApplicationSession
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @State private var systemScheme: ColorScheme?
    @State private var reviewClearAgain = false
    #else
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif
    @State private var confirmingClear = false
    @State private var clearing = false
    @State private var clearFailed = false

    var body: some View {
        Group {
            #if os(macOS)
            MacForm(content: macSections, sectionSpacing: 14)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    done.macAction(.primary).keyboardShortcut(.defaultAction).macSheetFooter()
                }
                .frame(width: 564, height: 590)
                .presentationSizing(.fitted)
            #else
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        settingsGroup("应用设置") {
                            preference("显示语言", pose: .language, tint: ChirpTheme.hero) {
                                LanguagePicker(title: "显示语言").labelsHidden()
                            }
                            Divider().padding(.leading, 50)
                            preference("外观", pose: .palette, tint: ChirpTheme.violet.fill) {
                                AppearancePicker().labelsHidden()
                            }
                        }

                        settingsGroup("支持") {
                            NavigationLink { LogManagementView() } label: {
                                PhoneSettingsTool(title: "日志管理", pose: .journal, tint: ChirpTheme.hero)
                            }
                            .accessibilityIdentifier("login-logs")
                            Divider().padding(.leading, 50)
                            LicenseButton()
                        }
                        .buttonStyle(.plain)

                        VStack(spacing: 0) {
                            SettingsVersionRow().padding(.vertical, 14)
                            Divider().padding(.leading, 50)
                            SettingsProjectLink(page: .repository).padding(.vertical, 7)
                            Divider().padding(.leading, 50)
                            SettingsProjectLink(page: .privacy).padding(.vertical, 7)
                        }
                        .padding(.horizontal, 16).loginPanel()

                        clearButton
                    }
                    .frame(maxWidth: 540)
                    .padding(.horizontal, 20).padding(.vertical, 16)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .background(ChirpTheme.canvas)
                .navigationTitle("设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { done } }
            }
            #endif
        }
        #if os(macOS)
        // A nil preference restores the scheme the sheet had when it opened.
        // Use the app's current appearance when the user selects System here.
        .withPresentationPreferences(systemScheme: systemScheme)
        .onReceive(NSApplication.shared.publisher(for: \.effectiveAppearance)) { appearance in
            systemScheme = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        }
        #else
        .withPresentationPreferences()
        #endif
        .disabled(clearing)
        .interactiveDismissDisabled(clearing)
        #if os(macOS)
        .sheet(isPresented: $clearFailed, onDismiss: {
            if reviewClearAgain {
                reviewClearAgain = false
                confirmingClear = app.canClearLocalAccounts
            }
        }) {
            MacDecisionSheet(title: "账号数据未完全清空", symbol: "exclamationmark.triangle",
                             tone: ChirpTheme.warning, cancelTitle: "关闭") {
                Text("部分数据可能已删除。解锁这台 Mac 后，请再确认一次清空操作，移除剩余的账号数据和附件缓存。")
                    .lineSpacing(3)
            } action: {
                Button("重新确认清空…") {
                    reviewClearAgain = true
                    clearFailed = false
                }
                .macAction(.primary)
                .disabled(!app.canClearLocalAccounts || clearing)
                .accessibilityIdentifier("review-clear-local-data")
            }
        }
        #else
        .alert("账号数据未完全清空", isPresented: $clearFailed) {
            Button("关闭", role: .cancel) {}
        } message: {
            Text("部分数据可能已删除。请解锁设备后重试，确保钥匙串和附件缓存都已清空。")
        }
        #endif
    }

    #if os(macOS)
    @ViewBuilder private var macSections: some View {
        Text("设置").font(.title.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
            .containerValue(\.macFormRole, .heading)
        Section { macAppearanceRows }
        Section {
            MacSettingsTools().containerValue(\.macFormRole, .plain)
        }
        AboutChirpSection()
        Section {
            clearButton.containerValue(\.macFormRole, .plain)
        }
    }
    #else
    private func settingsGroup<Content: View>(_ title: LocalizedStringKey,
                                               @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(ChirpTheme.secondary)
                .padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0, content: content)
                .padding(.horizontal, 16).loginPanel()
        }
    }

    private func preference<Control: View>(_ title: LocalizedStringKey, pose: GullArtwork.Pose, tint: Color,
                                           @ViewBuilder control: () -> Control) -> some View {
        let label = HStack(spacing: 12) {
            SettingsArt(pose: pose, tint: tint, size: 38)
            Text(title).font(.body.weight(.medium)).foregroundStyle(ChirpTheme.ink)
        }
        return Group {
            if typeSize >= .xxLarge {
                // Menu pickers only report their final title width after presentation.
                VStack(alignment: .leading, spacing: 6) {
                    label
                    control()
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                control().adaptiveActionRow { label }
            }
        }
        .padding(.vertical, 9)
        .tint(ChirpTheme.ink)
    }
    #endif

    private var done: some View {
        Button("完成") { dismiss() }.accessibilityIdentifier("close-login-settings")
    }

    #if os(iOS)
    private var recoveryHint: Text {
        Text("清空后需要重新配对或恢复账号。请先确认每个账号都有可授权的设备，或有可用的恢复文件和密码。")
    }
    #endif

    private var clearButton: some View {
        Button(role: .destructive) { confirmingClear = true } label: {
            #if os(macOS)
            HStack(spacing: 12) {
                SettingsArt(pose: .deleteAccount, tint: ChirpTheme.danger.background, size: SettingsArt.compactSize)
                Text(clearing ? "正在清空账号数据…" : "清空本机所有账号数据")
                    .font(.body.weight(.medium)).foregroundStyle(ChirpTheme.danger.foreground)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(.rect)
            #else
            if clearing {
                ProgressView("正在清空账号数据…")
            } else {
                Label("清空本机所有账号数据", systemImage: "trash")
                    .font(.body.weight(.medium)).foregroundStyle(ChirpTheme.danger.foreground)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .contentShape(.rect)
            }
            #endif
        }
        #if os(macOS)
        .buttonStyle(MacCardButtonStyle(surface: .navigation(selected: false)))
        .macPanel()
        #else
        .buttonStyle(ChirpInteractiveCardStyle(radius: 18))
        .frame(maxWidth: .infinity, minHeight: 56)
        .loginPanel()
        #endif
        .accessibilityLabel("清空本机所有账号数据")
        .help("清空本机所有账号数据")
        .disabled(!app.canClearLocalAccounts)
        .accessibilityIdentifier("clear-local-data-before-login")
        #if os(macOS)
        .sheet(isPresented: $confirmingClear) {
            MacClearLocalData(canClear: app.canClearLocalAccounts && !clearing) {
                confirmingClear = false
                clear()
            }
            .chirpSheet()
        }
        #else
        .sheet(isPresented: $confirmingClear) {
            PhoneClearLocalData(canClear: app.canClearLocalAccounts && !clearing) {
                confirmingClear = false
                clear()
            }
            .chirpSheet()
        }
        #endif
    }

    private func clear() {
        guard app.canClearLocalAccounts, !clearing else { return }
        clearing = true
        Task {
            defer { clearing = false }
            do {
                try await app.clearLocalAccounts()
                dismiss()
            } catch { clearFailed = true }
        }
    }
}

#if os(macOS)
private struct MacClearLocalData: View {
    let canClear: Bool
    let confirm: () -> Void
    @State private var acknowledged = false

    var body: some View {
        MacDecisionSheet(title: "清空本机所有账号数据？", symbol: "trash", tone: ChirpTheme.danger) {
            VStack(alignment: .leading, spacing: 14) {
                Label("将永久删除本机保存的连接码、设备身份、信任记录、申请记录、配对记录和附件缓存。",
                      systemImage: "minus.circle")
                    .foregroundStyle(ChirpTheme.danger.foreground)
                Label("服务器上的账号和设备、其他设备、已导出的文件和本机日志会保留。",
                      systemImage: "checkmark.circle")
            }
            .lineSpacing(3)
            .padding(16).macPanel()
            Text("清空后，需重新配对或恢复账号才能登录。").font(.headline)
            Toggle("每个账号都有其他可授权的设备，或可用的恢复文件和密码。", isOn: $acknowledged)
                .toggleStyle(MacAcknowledgementStyle())
                .accessibilityIdentifier("acknowledge-account-access")
        } action: {
            Button("确认清空", role: .destructive) {
                guard acknowledged && canClear else { return }
                confirm()
            }
            .macAction(.danger)
            .disabled(!acknowledged || !canClear)
            .accessibilityIdentifier("confirm-clear-local-data")
        }
    }
}
#endif

#Preview("Login settings") {
    LoginSettingsView(app: ApplicationSession(savedInvite: ""))
        #if os(macOS) && CHIRP_DIRECT_UPDATES
        .environment(MacReleaseChecker())
        #endif
}

#if os(iOS)
/// Avoid clearing the only sign-in method by accident. The acknowledgement
/// belongs to the sheet so it is reset on every presentation.
private struct PhoneClearLocalData: View {
    let canClear: Bool
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var acknowledged = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    GullArtwork(pose: .key, size: 86)
                        .accessibilityHidden(true)
                    Text("清空本机所有账号数据？")
                        .font(.title2.bold()).multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: 14) {
                        Label("将永久删除本机保存的连接码、设备身份、信任记录、申请与配对记录和附件缓存。",
                              systemImage: "trash")
                        Label("服务器上的账号和设备、其他设备、已导出的文件和本机日志会保留。",
                              systemImage: "checkmark.shield")
                    }
                    .font(.callout).foregroundStyle(ChirpTheme.secondary).lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    Toggle(isOn: $acknowledged) {
                        Text("每个账号都有其他可授权的设备，或可用的恢复文件和密码。")
                            .font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    }
                    .tint(ChirpTheme.accent)
                    .accessibilityIdentifier("acknowledge-account-access")
                    .padding(16).phonePanel(radius: 16)
                    Text("清空后，需重新配对或恢复账号才能登录。")
                        .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(ChirpTheme.ink)
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }
            .scrollBounceBehavior(.basedOnSize)
            .safeAreaInset(edge: .bottom) {
                Button("确认清空", role: .destructive) {
                    guard acknowledged, canClear else { return }
                    confirm()
                }
                .chirpPrimaryAction(destructive: true)
                .disabled(!acknowledged || !canClear)
                .accessibilityIdentifier("confirm-clear-local-data")
                .padding(.horizontal, 24).padding(.bottom, 12)
            }
            .background(ChirpTheme.canvas)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("cancel-clear-local-data")
                }
            }
        }
        .presentationDetents([.height(570), .large])
        .presentationDragIndicator(.visible)
    }
}

/// One touch target for the verified host and its public identifiers.
struct PhoneVerifiedSite: View {
    let authority: String
    let showDetails: () -> Void

    var body: some View {
        Button(action: showDetails) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    verification
                    host
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 4) {
                    verification
                    host
                }
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .privacySensitive()
        .accessibilityHint("查看服务器信息")
        .accessibilityIdentifier("site-identity")
    }

    private var verification: some View {
        Label("已验证", systemImage: "checkmark.shield.fill")
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(ChirpTheme.success.foreground)
            .accessibilityLabel("服务器已验证")
    }

    private var host: some View {
        HStack(spacing: 6) {
            Text(verbatim: authority)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ChirpTheme.ink)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "info.circle")
                .imageScale(.small).foregroundStyle(ChirpTheme.link)
                .accessibilityHidden(true)
        }
    }
}
#endif

private struct AccountAccessView: View {
    let app: ApplicationSession
    let api: APIClient
    @State private var setup: IdentitySetupView.Mode?
    @State private var showAlternatives = false
    @State private var showingServerDetails = false
    #if os(iOS)
    @State private var serverDetailsHeight: CGFloat = 462
    #endif
    @State private var applicationCheck: ApplicationProgressSheet.Request?

    private var activeSetup: IdentitySetupView.Mode? {
        // A draft can outlive the main window on macOS.
        if let draft = app.draft { return draft.name == nil ? .recover : .register }
        return setup
    }

    private func checkProgress(_ target: LoginTarget?) {
        applicationCheck = .init(target: target)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            #if os(macOS)
            Group {
                if activeSetup == nil {
                    let change = Button("更换服务器", systemImage: "arrow.left.arrow.right", action: changeServer)
                        .loginAction(.neutral, compact: true)
                        .padding(.trailing, 8)
                        .accessibilityIdentifier("change-server")
                    HStack(spacing: 8) { serverDetails; change.fixedSize() }
                } else {
                    serverDetails
                }
            }
            .padding(4).loginPanel()
            #else
            if activeSetup == nil {
                HStack(spacing: 12) {
                    PhoneVerifiedSite(authority: api.site.authority) { showingServerDetails = true }
                    Spacer(minLength: 0)
                    Button(action: changeServer) {
                        Text("更换服务器")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                            .contentShape(.rect)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("change-server")
                }
            }
            #endif

            if let activeSetup {
                #if os(iOS)
                IdentitySetupView(app: app, api: api, mode: activeSetup, checkProgress: { checkProgress(nil) },
                                  showServerDetails: { showingServerDetails = true }) { setup = nil }
                #else
                IdentitySetupView(app: app, api: api, mode: activeSetup, checkProgress: { checkProgress(nil) }) {
                    setup = nil
                }
                #endif
            } else {
                SignInOptions(app: app, api: api, showAlternatives: $showAlternatives, checkProgress: checkProgress) {
                    setup = $0
                }
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showingServerDetails) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("服务器已验证", systemImage: "checkmark.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ChirpTheme.success.foreground)
                        PhoneReferenceValue(title: "服务器地址", value: api.site.origin)
                        PhoneReferenceValue(title: "服务器编号", value: api.site.sid.base64URL, groupBase64URL: true)
                        PhoneReferenceValue(title: "服务器根指纹", value: api.site.pin.base64URL, groupBase64URL: true)
                    }
                    .padding(16).loginPanel().padding(20)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height in
                        serverDetailsHeight = height
                    }
                    .privacySensitive()
                }
                .background(ChirpTheme.canvas)
                .navigationTitle("服务器信息").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showingServerDetails = false } } }
            }
            .chirpSheet()
            .presentationDetents([.height(serverDetailsHeight + 80), .large])
            .presentationDragIndicator(.visible)
        }
        #endif
        // A successful lookup replaces the draft with the account picker. Keep
        // its sheet here so the result survives that transition.
        .modifier(ApplicationProgressSheet(request: $applicationCheck, app: app) { target in
            let result = try await app.checkApplication(target)
            setup = nil
            return result
        })
    }

    private func changeServer() {
        app.disconnect()
        app.invite = ""
        app.failure = nil
    }

    #if os(macOS)
    private var serverDetails: some View {
        Button { showingServerDetails = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ChirpTheme.success.foreground)
                    .frame(width: 30, height: 30)
                    .background(ChirpTheme.success.foreground.opacity(0.14), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: api.site.authority)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ChirpTheme.ink)
                        .lineLimit(1)
                    Text("服务器已验证")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ChirpTheme.success.foreground)
                }
                Image(systemName: "info.circle")
                    .font(.body)
                    .foregroundStyle(ChirpTheme.success.foreground)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MacCardButtonStyle(surface: .navigation(selected: false)))
        .privacySensitive()
        .accessibilityIdentifier("site-identity")
        .help("查看服务器信息")
        .popover(isPresented: $showingServerDetails) {
            VStack(alignment: .leading, spacing: 12) {
                Label("服务器信息", systemImage: "checkmark.shield.fill")
                    .font(.headline).foregroundStyle(ChirpTheme.success.foreground)
                Text(verbatim: api.site.authority).font(.subheadline.weight(.semibold)).textSelection(.enabled)
                MacReferenceValue(title: "服务器编号", value: api.site.sid.base64URL, groupBase64URL: true)
                MacReferenceValue(title: "根指纹", value: api.site.pin.base64URL, groupBase64URL: true)
            }
            .padding(18)
            .frame(width: 398)
            .macPanel(radius: 14)
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(ChirpTheme.controlBorder).allowsHitTesting(false)
            }
            .padding(8)
            .background(ChirpTheme.canvas)
            .privacySensitive()
        }
    }
    #endif
}

private struct SignInOptions: View {
    let app: ApplicationSession
    let api: APIClient
    @Binding var showAlternatives: Bool
    let checkProgress: (LoginTarget) -> Void
    let setup: (IdentitySetupView.Mode) -> Void
    @State private var accountsUnavailable = false
    @State private var readFailedAgain = false
    @State private var choices = [DeviceIdentityStore.AccountChoice]()
    @State private var selectedAccount: Data?
    @State private var confirmDismissal = false
    @State private var confirmDiscardPickup = false
    @State private var discardPending: Enrollment.Removal?
    @State private var recent: SavedSignIn?
    @State private var review: LoginTarget?
    @State private var inspectedIdentity: LoginTarget?

    private var firstAccount: Bool {
        !accountsUnavailable && choices.isEmpty && app.pairingAttempt == nil
    }
    private func receipt(for pending: LoginIdentity) -> Enrollment.Receipt? {
        guard app.api === api else { return nil }
        return app.receipts[api.site, pending]
    }
    private var primaryReceipt: Enrollment.Receipt? {
        for choice in choices {
            if let pending = choice.pending, let found = receipt(for: pending) { return found }
        }
        return nil
    }
    private var pairedTarget: LoginTarget? {
        guard let pair = app.pairingAttempt, let row = choices.first(where: { $0.id == pair.account }) else { return nil }
        for pending in [true, false] {
            if let target = row.target(site: api.site, pending: pending),
               target.id.device == pair.device, target.identity.request == nil { return target }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let found = primaryReceipt {
                ApplicationStatusHeader(state: found.state)
                    #if os(iOS)
                    .preference(key: ShowingApplicationStatus.self, value: true)
                    #endif
            } else {
                let title: LocalizedStringKey = accountsUnavailable ? "无法读取本机账号" : firstAccount ? "选择登录方式" : "登录账号"
                Text(title)
                    #if os(macOS)
                    .font(.system(size: 26, weight: .semibold))
                    #else
                    .font(.system(.title, design: .rounded, weight: .bold))
                    #endif
                    .foregroundStyle(ChirpTheme.ink)
                    .accessibilityAddTraits(.isHeader)
            }

            if accountsUnavailable {
                #if os(iOS)
                Label(readFailedAgain ? "仍然无法读取。请确认本机已解锁，或选择其他登录方式。" : "请先解锁设备，再重新读取账号。",
                      systemImage: "lock.iphone")
                    .font(.callout).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).chirpNotice(ChirpTheme.warning, radius: 14)
                Button("重新读取账号", systemImage: "arrow.clockwise") {
                    checkLocalAccount()
                    readFailedAgain = accountsUnavailable
                }
                .chirpPrimaryAction()
                #else
                Label(readFailedAgain ? "仍然无法读取。请确认本机已解锁，或选择其他登录方式。" : "请先解锁设备，再重新读取账号。",
                      systemImage: "lock.laptopcomputer")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14).chirpNotice(ChirpTheme.warning)
                Button("重新读取账号", systemImage: "arrow.clockwise") {
                    checkLocalAccount()
                    readFailedAgain = accountsUnavailable
                }
                .macAction(.primary)
                #endif
            }

            if let attempt = app.pairingAttempt {
                pairingReminder(attempt)
            }

            if !choices.isEmpty {
                ForEach(choices) { account in
                    accountCards(for: account)
                }
            }

            if firstAccount {
                registerOption
                    .padding(4).loginPanel()
                Text("已有账号").font(.subheadline.weight(.semibold))
                    .foregroundStyle(ChirpTheme.secondary).padding(.top, 6)
                VStack(spacing: 0) { existingAccountOptions }
                    .padding(4).loginPanel().padding(.top, -6)
            } else {
                Divider()
                DisclosureGroup(isExpanded: $showAlternatives) {
                    #if os(macOS)
                    alternatives
                    #else
                    alternatives.padding(.top, 10)
                    #endif
                } label: {
                    Text("其他登录方式").font(.headline)
                        #if os(iOS)
                        .frame(minHeight: 44)
                        #endif
                }
                #if os(macOS)
                .disclosureGroupStyle(MacFormDisclosureStyle())
                .padding(.vertical, 4)
                #endif
            }
        }
        .onAppear { checkLocalAccount() }
        .sheet(item: $review) { target in
            LoginConfirmation(app: app, target: target, recent: recent,
                              paired: target == pairedTarget ? app.pairingAttempt : nil)
        }
        .sheet(item: $discardPending) { choice in
            PendingRemovalConfirmation(review: choice) {
                app.run { try await app.discardPending(choice) }
            }
        }
        .sheet(item: $inspectedIdentity) { target in
            identityDetailsSheet(target)
        }
        .onChange(of: selectedAccount) { review = nil; discardPending = nil }
        .onChange(of: app.busy) { if !app.busy { checkLocalAccount() } }
        .onChange(of: app.pairingAttempt) { checkLocalAccount() }
        .onChange(of: app.pairing == nil) { if app.pairing == nil { checkLocalAccount() } }
    }

    @ViewBuilder private func accountCards(for account: DeviceIdentityStore.AccountChoice) -> some View {
        if let pending = account.target(site: api.site, pending: true), pending != pairedTarget {
            let found = receipt(for: pending.identity)
            VStack(alignment: .leading, spacing: 12) {
                PendingIdentityRow(identity: pending.identity, state: found?.state, previous: account.saved) {
                    identityInfoButton(pending)
                }
                .padding(.bottom, 4)
                Divider()
                if pending.identity.request != nil && found == nil {
                    Text("尚未收到提交结果。先查看进度，若服务器未收到申请，可重新提交原申请。")
                        .font(.subheadline).lineSpacing(2)
                        .foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #if os(iOS)
                pendingAction(pending, account: account, receipt: found)
                if !(pending.identity.registering && found?.approved == true) {
                    discardButton(pending, account: account)
                }
                #else
                LoginActions {
                    if !(pending.identity.registering && found?.approved == true) {
                        discardButton(pending, account: account)
                    }
                    pendingAction(pending, account: account, receipt: found)
                }
                #endif
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .loginPanel()
            .privacySensitive()
        }
        if let active = account.target(site: api.site, pending: false), active != pairedTarget {
            let alternate = account.pending != nil || app.pairingAttempt != nil
            let primary = !alternate && (account.id == recent?.pin.account || choices.count == 1 || account.id == selectedAccount)
            let action = loginButton(active, account: account, label: alternate ? "使用原有身份登录" : "登录",
                                     identifier: "login-existing", primary: primary)
            let summary = HStack(spacing: 8) {
                LoginIdentitySummary(identity: active.identity, recent: recent, size: 48)
                #if os(iOS)
                Spacer(minLength: 0)
                #endif
                identityInfoButton(active)
            }
            Group {
                #if os(iOS)
                VStack(spacing: 16) { summary; action }
                #else
                action.adaptiveActionRow { summary }
                #endif
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16).loginPanel()
            .privacySensitive()
        }
    }

    @ViewBuilder private func pendingAction(_ pending: LoginTarget, account: DeviceIdentityStore.AccountChoice,
                                            receipt: Enrollment.Receipt?) -> some View {
        if pending.identity.request != nil && receipt == nil || receipt?.state == .pending {
            Button {
                select(account)
                checkProgress(pending)
            } label: {
                Label("查看进度", systemImage: "doc.text.magnifyingglass")
            }
            .controlSize(.large)
            #if os(iOS)
            .chirpPrimaryAction()
            #else
            .macAction(.primary)
            #endif
            .accessibilityIdentifier("check-application")
        } else if receipt?.rejected != true {
            let signIn: LocalizedStringKey = account.saved != nil && !pending.identity.pairing ? "使用恢复身份登录" : "登录"
            loginButton(pending, account: account, label: pending.identity.registering ? "激活并登录" : signIn,
                        identifier: "login-pending")
        }
    }

    private func discardButton(_ pending: LoginTarget, account: DeviceIdentityStore.AccountChoice) -> some View {
        let title: LocalizedStringKey = if receipt(for: pending.identity)?.rejected == true { "删除本机申请记录" }
            else if pending.identity.request != nil { "放弃本机申请" }
            else { "放弃暂存身份" }
        return Button(role: .destructive) {
            select(account)
            app.run { discardPending = try await app.reviewRemoval(pending) }
        } label: {
            Label(title, systemImage: "trash")
                #if os(iOS)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
                #endif
        }
        #if os(iOS)
        .buttonStyle(.plain).foregroundStyle(ChirpTheme.danger.foreground)
        #else
        .buttonStyle(.plain).foregroundStyle(ChirpTheme.danger.foreground)
        .padding(.horizontal, 6)
        .chirpPlainHover()
        #endif
        .accessibilityIdentifier("review-discard")
    }

    private func identityInfoButton(_ target: LoginTarget) -> some View {
        Button { inspectedIdentity = target } label: {
            Image(systemName: "info.circle")
                .font(.body)
                .foregroundStyle(ChirpTheme.secondary)
                #if os(iOS)
                .frame(width: 44, height: 44)
                #else
                .frame(width: 28, height: 28)
                #endif
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .chirpPlainHover()
        #if os(macOS)
        .accessibilityLabel(target.identity.request == nil ? "身份详情" : "查看申请编号和设备指纹")
        .help(target.identity.request == nil ? "身份详情" : "查看申请编号和设备指纹")
        #else
        .accessibilityLabel(target.identity.request == nil ? "身份详情" : "查看申请编号和完整指纹")
        .accessibilityIdentifier(target.identity.request == nil ? "login-identity-details" : "application-details")
        #endif
    }

    private func identityDetailsSheet(_ target: LoginTarget) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    LoginIdentitySummary(identity: target.identity, recent: recent, size: 52)
                    if let request = target.identity.request {
                        #if os(iOS)
                        PhoneReferenceValue(title: "申请编号", value: request, share: true,
                                            valueIdentifier: "application-request-id", size: .compact)
                        PhoneReferenceValue(title: "完整指纹", value: target.id.fingerprint.hexString, share: true,
                                            valueIdentifier: "application-fingerprint", size: .compact)
                        #else
                        Label("与管理员核对申请编号和设备指纹。", systemImage: "checkmark.shield")
                            .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        identifier("申请编号", request)
                        identifier("设备指纹", target.id.fingerprint.hexString)
                        #endif
                        Divider()
                            #if os(macOS)
                            .padding(.vertical, -4)
                            #endif
                    }
                    #if os(iOS)
                    PhoneReferenceValue(title: "账号编号", value: target.id.account.hexString, size: .compact)
                    PhoneReferenceValue(title: "设备编号", value: target.id.device.hexString, size: .compact)
                    if target.identity.request == nil {
                        PhoneReferenceValue(title: "设备指纹", value: target.id.fingerprint.hexString, size: .compact)
                    }
                    #else
                    DeviceReference(title: "账号编号", value: target.id.account.hexString, compact: true)
                    DeviceReference(title: "设备编号", value: target.id.device.hexString, compact: true)
                    if target.identity.request == nil {
                        DeviceReference(title: "设备指纹", value: target.id.fingerprint.hexString, compact: true)
                    }
                    #endif
                }
                #if os(iOS)
                .padding(16).loginPanel()
                .padding(20)
                #else
                .padding(.horizontal, 20).padding(.vertical, 9)
                #endif
                .privacySensitive()
            }
            .background(ChirpTheme.canvas)
            #if os(iOS)
            .navigationTitle("身份详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { inspectedIdentity = nil }.accessibilityIdentifier("close-identity-details")
                }
            }
            #else
            .safeAreaInset(edge: .top, spacing: 0) {
                Text("身份详情").font(.title2.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 4)
                    .background(ChirpTheme.canvas)
                    .accessibilityAddTraits(.isHeader)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button("完成") { inspectedIdentity = nil }
                    .macAction(.primary).keyboardShortcut(.cancelAction).macSheetFooter()
            }
            #endif
        }
        #if os(macOS)
        .frame(width: 536, height: target.identity.request == nil ? 476 : 590)
        .withPresentationPreferences()
        #else
        .presentationDetents([.height(target.identity.request == nil ? 620 : 756), .large])
        .presentationDragIndicator(.visible)
        #endif
        .chirpSheet()
    }

    private var alternatives: some View {
        VStack(spacing: 0) { allOptions }
            .padding(4).loginPanel()
    }

    @ViewBuilder private var allOptions: some View {
        registerOption
        optionDivider
        existingAccountOptions
    }

    private var registerOption: some View {
        #if os(iOS)
        let hint: LocalizedStringKey = "取昵称，存好备份后提交申请。"
        #else
        let hint: LocalizedStringKey = "首次使用时，先生成离线备份，再提交申请。"
        #endif
        return option("注册新账号", hint: hint, method: .register) {
            setup(.register)
        }
        .accessibilityIdentifier("start-registration")
    }

    @ViewBuilder private var existingAccountOptions: some View {
        #if os(iOS)
        let hint: LocalizedStringKey = "用已登录设备扫码并核对数字。"
        let recoveryHint: LocalizedStringKey = "使用恢复文件和恢复密码。"
        #else
        let recoveryHint: LocalizedStringKey = "使用之前保存的恢复文件和恢复密码。"
        let hint: LocalizedStringKey = "用已登录的设备扫码，再核对两端的数字。"
        #endif
        option("由已有设备授权本机", hint: hint, method: .pair) {
            app.run { try await app.requestDevicePairing() }
        }
        .accessibilityIdentifier("pair-this-device")
        .disabled(app.networkClock.status != .ready || app.pairingAttempt != nil)
        optionDivider
        option("恢复账号", hint: recoveryHint, method: .recover) {
            setup(.recover)
        }
        .accessibilityIdentifier("start-recovery")
    }

    private var optionDivider: some View {
        Divider()
            #if os(iOS)
            .padding(.leading, 70).padding(.trailing, 10)
            #else
            .padding(.horizontal, 10)
            #endif
    }

    private enum LoginMethod {
        case register, pair, recover

        var colors: ChirpTheme.Swatch {
            switch self {
            case .register: ChirpTheme.teal
            case .pair: (ChirpTheme.accentSubtle, ChirpTheme.accent)
            case .recover: ChirpTheme.violet
            }
        }

        var icon: some View {
            let pose: GullArtwork.Pose = switch self {
            #if os(macOS)
            case .register: .backup
            #else
            case .register: .identity
            #endif
            case .pair: .laptop
            case .recover: .key
            }
            return SettingsArt(pose: pose, tint: colors.fill)
        }
    }

    private func select(_ account: DeviceIdentityStore.AccountChoice) {
        if account.id != selectedAccount {
            try? app.selectLocalAccount(account.id, on: api)
            selectedAccount = account.id
        }
    }

    @ViewBuilder private func loginButton(_ target: LoginTarget, account: DeviceIdentityStore.AccountChoice? = nil,
                                          label: LocalizedStringKey, identifier: String, primary: Bool = true) -> some View {
        let button = Button {
            if let account { select(account) }
            review = target
        } label: {
            Label(label, systemImage: "lock.open.fill")
                #if os(iOS)
                .frame(maxWidth: .infinity)
                #endif
        }
        .controlSize(.large)
        .accessibilityIdentifier(identifier)
        .disabled(app.networkClock.status != .ready)
        button.loginAction(primary ? .primary : .neutral)
    }

    private func checkLocalAccount() {
        do {
            let index = try DeviceIdentityStore.accountIndex(api.site)
            accountsUnavailable = false
            selectedAccount = index.selected
            recent = try? DeviceIdentityStore.recentSignIn(for: api.site)
            let last = recent?.pin.account
            func priority(_ row: DeviceIdentityStore.AccountChoice) -> Int {
                if row.id == last { return 0 }
                if row.id == index.selected { return 1 }
                return row.pending != nil ? 2 : 3
            }
            choices = index.choices.sorted { priority($0) < priority($1) }
        } catch {
            accountsUnavailable = true
            choices = []
            recent = nil
            selectedAccount = nil
        }
    }

    private func option(_ title: LocalizedStringKey, hint: LocalizedStringKey, method: LoginMethod,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                method.icon
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline).foregroundStyle(ChirpTheme.ink)
                    Text(hint)
                        #if os(macOS)
                        .font(.callout)
                        #else
                        .font(.subheadline)
                        #endif
                        .foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                #if os(iOS)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(ChirpTheme.icon).accessibilityHidden(true)
                #endif
            }
            .frame(minHeight: 48)
            #if os(macOS)
            .padding(.vertical, 6)
            #else
            .padding(.horizontal, 10).padding(.vertical, 14)
            #endif
        }
        #if os(macOS)
        .buttonStyle(MacNavigationRowStyle())
        #else
        .buttonStyle(ChirpInteractiveCardStyle())
        #endif
    }

    private func identifier(_ title: LocalizedStringKey, _ value: String) -> some View {
        #if os(macOS)
        MacReferenceValue(title: title, value: value, share: true, compact: true)
        #else
        PhoneReferenceValue(title: title, value: value, share: true)
        #endif
    }

    private func pairingReminder(_ attempt: PairingAttempt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(macOS)
            pairingInstructions(attempt)
                .foregroundStyle(ChirpTheme.secondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            pairingReferences(attempt)
            LoginActions {
                if app.pairingSaved == false { removeReminder(attempt) }
                if attempt.awaitingPickup {
                    discardPickup(attempt)
                        .buttonStyle(.plain).foregroundStyle(ChirpTheme.danger.foreground)
                        .padding(.horizontal, 8).chirpPlainHover()
                }
                pairingAction(attempt)
            }
            #else
            pairingInstructions(attempt)
                .foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            pairingReferences(attempt)
            pairingAction(attempt)
            if app.pairingSaved == false { removeReminder(attempt) }
            if attempt.awaitingPickup {
                discardPickup(attempt)
                    .font(.body.weight(.medium)).frame(minHeight: 44)
                    .frame(maxWidth: .infinity)
            }
            #endif
        }
        .privacySensitive()
        .padding(16)
        .loginPanel()
    }

    @ViewBuilder private func pairingReferences(_ attempt: PairingAttempt) -> some View {
        if let selectedAccount, selectedAccount != attempt.account {
            identifier("账号编号", attempt.account.hexString)
        }
        identifier("最近配对的设备编号", attempt.device.hexString)
    }

    @ViewBuilder private func pairingInstructions(_ attempt: PairingAttempt) -> some View {
        if attempt.awaitingPickup {
            Text("继续设备配对").font(.headline).foregroundStyle(ChirpTheme.ink)
            Text("原设备已授权。请在授权后 5 分钟内领取证书，然后在本机登录。")
        } else if app.pairingSaved == true {
            Label("配对身份已保存", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(ChirpTheme.success.foreground)
            Text("继续登录即可，无需重新配对。")
        } else if app.pairingSaved == false {
            #if os(macOS)
            Label("配对身份未完整保存", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(ChirpTheme.warning.foreground)
            Text("在旧设备上刷新「个人设备」。若已登记，展开与下方编号相同的设备，核对详情中的完整指纹后，再撤销这台 Mac 并重新配对。")
            #else
            Label("配对身份未完整保存", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(ChirpTheme.warning.foreground)
            Text("请在旧设备的「我的」中刷新「个人设备」。如已登记，核对编号和完整指纹，撤销这台设备后重新配对。")
            #endif
        } else {
            Text("配对中断后，服务器可能已登记。请先解锁检查本机，已保存的设备可以继续登录。")
        }
    }

    @ViewBuilder private func pairingAction(_ attempt: PairingAttempt) -> some View {
        if attempt.awaitingPickup {
            Button {
                app.run { try await app.reviewPairing(attempt, action: .collect) }
            } label: {
                Label("领取证书", systemImage: "person.badge.key.fill")
                    #if os(iOS)
                    .frame(maxWidth: .infinity)
                    #endif
            }
            .controlSize(.large)
            #if os(iOS)
            .chirpPrimaryAction()
            #else
            .loginAction(.teal)
            #endif
            .accessibilityIdentifier("collect-certificate")
            .disabled(app.networkClock.status != .ready)
        } else if let pairedTarget {
            loginButton(pairedTarget, label: "检查这次配对并登录", identifier: "login-paired")
        } else {
            Button("检查本机配对身份") { app.run { try await app.reviewPairing(attempt) } }
                .controlSize(.large)
                #if os(macOS)
                .macAction(.primary)
                #else
                .loginAction(.secondary)
                #endif
        }
    }

    private func discardPickup(_ attempt: PairingAttempt) -> some View {
        Button("放弃领取", role: .destructive) { confirmDiscardPickup = true }
            #if os(macOS)
            .sheet(isPresented: $confirmDiscardPickup) {
                MacDecisionSheet(title: "放弃领取？", symbol: "person.badge.key", tone: ChirpTheme.danger) {
                    Text("本机将删除待领取记录，服务器上的设备登记会保留。请用原设备核对并撤销这台设备，再重新配对。")
                        .lineSpacing(3)
                    MacReferenceValue(title: "最近配对的设备编号", value: attempt.device.hexString, compact: true)
                        .padding(12).macPanel()
                } action: {
                    Button("放弃领取", role: .destructive) {
                        confirmDiscardPickup = false
                        guard app.pairingAttempt == attempt else { return }
                        app.run { try await app.reviewPairing(attempt, action: .discard) }
                    }
                    .macAction(.danger)
                    .disabled(app.busy || app.pairingAttempt != attempt)
                }
            }
            #else
            .chirpConfirmation("放弃领取？", isPresented: $confirmDiscardPickup) {
                Button("放弃领取", role: .destructive) {
                    app.run { try await app.reviewPairing(attempt, action: .discard) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("本机将删除待领取记录，服务器上的设备登记会保留。请用原设备核对并撤销这台设备，再重新配对。")
            }
            #endif
    }

    private func removeReminder(_ attempt: PairingAttempt) -> some View {
        Button("仅移除本机提醒") { confirmDismissal = true }
            .loginAction(.neutral)
            #if os(macOS)
            .sheet(isPresented: $confirmDismissal) {
                MacDecisionSheet(title: "移除此配对提醒？", symbol: "bell.slash", tone: ChirpTheme.warning) {
                    Text("请先核对新设备。移除提醒不会撤销设备的登录权限。").lineSpacing(3)
                    MacReferenceValue(title: "最近配对的设备编号", value: attempt.device.hexString, compact: true)
                        .padding(12).macPanel()
                } action: {
                    Button("仅移除本机提醒") {
                        confirmDismissal = false
                        guard app.pairingAttempt == attempt else { return }
                        app.run { try await app.reviewPairing(attempt, action: .dismiss) }
                    }
                    .macAction(.primary)
                    .disabled(app.busy || app.pairingAttempt != attempt)
                }
            }
            #else
            .chirpConfirmation("移除此配对提醒？", isPresented: $confirmDismissal) {
                Button("仅移除本机提醒") {
                    guard app.pairingAttempt == attempt else { return }
                    app.run { try await app.reviewPairing(attempt, action: .dismiss) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("请先核对新设备。移除提醒不会撤销设备的登录权限。")
            }
            #endif
    }
}
