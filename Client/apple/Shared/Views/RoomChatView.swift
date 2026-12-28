import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import PhotosUI
#endif

extension View {
    @ViewBuilder func roomActionTarget() -> some View {
        #if os(iOS)
        self.frame(minWidth: 44, minHeight: 44)
        #else
        self.frame(minWidth: 28, minHeight: 28)
        #endif
    }
}

private struct RoomChatMessageRow: View, Equatable {
    let message: ChatMessage
    let isOwn: Bool
    let attachments: RoomAttachmentController
    let canRestore: Bool
    let restore: (UUID) -> Void
    let isClusterContinuation: Bool
    let inspect: (ChatMessage) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.isOwn == rhs.isOwn
            && lhs.canRestore == rhs.canRestore
            && lhs.isClusterContinuation == rhs.isClusterContinuation
    }

    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    private var usesLargeText: Bool { typeSize.isAccessibilitySize }
    #else
    private var usesLargeText: Bool { false }
    #endif

    private var avatarSize: CGFloat {
        #if os(iOS)
        34
        #else
        28
        #endif
    }

    private var bubbleShape: UnevenRoundedRectangle {
        if isOwn {
            UnevenRoundedRectangle(
                topLeadingRadius: 18,
                bottomLeadingRadius: 18,
                bottomTrailingRadius: 5,
                topTrailingRadius: isClusterContinuation ? 8 : 18,
                style: .continuous
            )
        } else {
            UnevenRoundedRectangle(
                topLeadingRadius: isClusterContinuation ? 8 : 5,
                bottomLeadingRadius: 18,
                bottomTrailingRadius: 18,
                topTrailingRadius: 18,
                style: .continuous
            )
        }
    }

    // A verified continuation can carry its own details link in the avatar
    // gutter. Never collapse a guest warning or an attachment's author.
    private var compactAuthor: Bool {
        #if os(iOS)
        if case .friend = message.identity {
            return !isOwn && !usesLargeText && isClusterContinuation
                && message.attachment == nil && message.scope != nil
        }
        #endif
        return false
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if isOwn { Spacer(minLength: usesLargeText ? 0 : 32) }
            if !isOwn && !usesLargeText {
                if compactAuthor {
                    Button { inspect(message) } label: {
                        IdentityAvatar(identity: message.identity, size: 26)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "info.circle.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(ChirpTheme.secondary, ChirpTheme.surface)
                                    .font(.system(size: 14))
                                    .offset(x: 4, y: 2)
                            }
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .frame(width: avatarSize)
                    .accessibilityLabel("消息详情")
                    .accessibilityValue(Text(verbatim: message.identity.label ?? ""))
                    .accessibilityIdentifier("room-chat-details")
                } else if isClusterContinuation {
                    Color.clear
                        .frame(width: avatarSize, height: 1)
                        .accessibilityHidden(true)
                } else {
                    IdentityAvatar(identity: message.identity, size: avatarSize)
                        #if os(iOS)
                        .padding(.top, 8)
                        #endif
                }
            }
            #if os(iOS)
            // The message details target already provides a 44 pt line for the author.
            let spacing: CGFloat = message.delivery == .failed || message.attachment != nil ? 5 : 2
            #else
            let spacing: CGFloat = 5
            #endif
            VStack(alignment: isOwn ? .trailing : .leading, spacing: spacing) {
                if !compactAuthor {
                    // Keep the authenticated author inspectable even when the
                    // preceding bubble has scrolled off screen.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 6) { author }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 2) { author }
                    }
                    #if os(macOS)
                    .frame(minHeight: 22)
                    #endif
                    .foregroundStyle(ChirpTheme.secondary)
                }
                if let info = message.attachment {
                    RoomAttachmentRow(info: info, attachments: attachments)
                } else {
                    Text(verbatim: message.text)
                        #if os(macOS)
                        .font(.system(size: 14)).lineSpacing(3)
                        #else
                        .font(.body).lineSpacing(2)
                        #endif
                        .foregroundStyle(isOwn ? ChirpTheme.onAccent : ChirpTheme.ink)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(isOwn ? ChirpTheme.chatOwnBubble : ChirpTheme.surface, in: bubbleShape)
                        #if os(macOS)
                        .overlay {
                            if !isOwn {
                                bubbleShape
                                    .strokeBorder(ChirpTheme.separator, lineWidth: 0.6)
                                    .allowsHitTesting(false)
                            }
                        }
                        #endif
                }
                #if os(macOS)
                if message.delivery == .sending {
                    ProgressView().controlSize(.mini).messageAccessibilityLabel("正在发送")
                }
                #endif
                if message.delivery == .failed {
                    #if os(iOS)
                    MessageLabel("无法确认发送结果", systemImage: "exclamationmark.circle")
                        .font(.footnote.weight(.medium)).foregroundStyle(ChirpTheme.danger.foreground)
                    #else
                    MessageLabel("发送失败", systemImage: "exclamationmark.circle")
                        .font(.caption.weight(.medium)).foregroundStyle(ChirpTheme.danger.foreground)
                    #endif
                    if message.attachment == nil, isOwn {
                        Button { restore(message.messageID) } label: { MessageLabel("放回草稿", systemImage: "arrow.uturn.backward") }
                            #if os(macOS)
                            .macAction(.neutral, compact: true)
                            #else
                            .phoneAction()
                            #endif
                            .disabled(!canRestore)
                            .messageAccessibilityHint("仅放回当前房间的空草稿，不会自动发送")
                        if !canRestore {
                            #if os(iOS)
                            Text("输入框为空时可放回草稿，不会自动发送。")
                                .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                                .multilineTextAlignment(.trailing)
                            #else
                            Text("先处理输入框中的草稿。").font(.caption).foregroundStyle(ChirpTheme.muted)
                            #endif
                        }
                    }
                }
            }
            .frame(maxWidth: 480, alignment: isOwn ? .trailing : .leading)
            if !isOwn { Spacer(minLength: usesLargeText ? 0 : 32) }
        }
        .frame(maxWidth: .infinity, alignment: isOwn ? .trailing : .leading)
        .privacySensitive()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("room-chat-message")
    }

    @ViewBuilder private var author: some View {
        authorName
            #if os(macOS)
            .font(.callout.weight(.semibold))
            #else
            .font(.subheadline.weight(.semibold))
            #endif
            .foregroundStyle(ChirpTheme.ink)
        if let person = message.scope?.author, !isOwn {
            PlatformBadge(platform: person.platform, compact: true, subtle: true)
        }
        if !isClusterContinuation || isOwn {
            Text(message.time, style: .time).font(.caption)
                .monospacedDigit().foregroundStyle(ChirpTheme.muted)
        }
        #if os(iOS)
        if isOwn, message.delivery == .sending {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
                Text("正在发送").font(.caption.weight(.medium))
            }
            .foregroundStyle(ChirpTheme.accent)
        } else if isOwn, message.attachment == nil, message.delivery == .sent {
            Image(systemName: "checkmark")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ChirpTheme.accent)
                .accessibilityLabel("已发送")
        }
        #endif
        if message.scope != nil {
            Button { inspect(message) } label: { Label("消息详情", systemImage: "info.circle").roomActionTarget() }
                .buttonStyle(.plain).labelStyle(.iconOnly)
                .foregroundStyle(ChirpTheme.secondary.opacity(0.8))
                .help("消息详情")
                .accessibilityIdentifier("room-chat-details")
        }
    }

    @ViewBuilder private var authorName: some View {
        switch message.identity {
        case .own:
            Text("你")
        case .pending(let account):
            Text(verbatim: String(account.prefix(6).hexString)).monospaced()
        case .friend(let label, _, _):
            Text(verbatim: label)
        case .guest(let name, let fingerprint, _, let isNew):
            HStack(spacing: 4) {
                if let name, !name.isEmpty {
                    Text(verbatim: name)
                } else {
                    Text(verbatim: String(fingerprint.prefix(6).hexString)).monospaced()
                }
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.caption2)
                    .foregroundStyle(ChirpTheme.warning.foreground)
                    .accessibilityLabel(isNew ? "新设备 · 未核验" : "未核验")
            }
        }
    }
}

struct RoomChatComposer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var call: CallController
    @ObservedObject private var attachments: RoomAttachmentController
    let compact: Bool
    @FocusState.Binding var draftFocused: Bool

    init(call: CallController, compact: Bool, draftFocused: FocusState<Bool>.Binding) {
        self.call = call
        self.attachments = call.attachments
        self.compact = compact
        self._draftFocused = draftFocused
    }
    @State private var showsAttachmentPicker = false
    @State private var filePicker: AttachmentSelection?
    @State private var review: DraftReview?
    @State private var selectionError: ClientFailure?
    @State private var selectionExpired = false
    @State private var showsSoloHint = false
    @Environment(\.locale) private var locale
    #if os(macOS)
    @ScaledMetric(relativeTo: .body) private var editorFontSize: CGFloat = 14
    #else
    @State private var photoPicker: AttachmentSelection?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.phoneChatVisible) private var visible
    @Environment(\.scenePhase) private var phase

    private var sendShortcut: KeyboardShortcut? {
        guard visible, phase == .active else { return nil }
        return draftFocused ? KeyboardShortcut(.return, modifiers: .command) : nil
    }
    #endif

    private var prompt: LocalizedStringKey {
        #if os(iOS)
        if typeSize.isAccessibilitySize { return "消息" }
        #endif
        return "发条消息…"
    }

    #if os(macOS)
    static let returnKeys: Set<KeyEquivalent> = [
        .return, KeyEquivalent(Character(NSEvent.SpecialKey.enter.unicodeScalar))
    ]

    static func handleReturn(modifiers: EventModifiers, editor: NSTextView?, send: () -> Void) -> KeyPress.Result {
        // An input method can clear marked text before onSubmit runs. Decide
        // while the key is still being handled, before the editor commits it.
        guard modifiers.isDisjoint(with: [.command, .control, .option]), let editor,
              !editor.hasMarkedText() else { return .ignored }
        if modifiers.contains(.shift) {
            editor.insertNewlineIgnoringFieldEditor(nil)
        } else {
            send()
        }
        return .handled
    }
    #endif

    enum PickedAttachment {
        case file(URL)
        case photo(AttachmentPhotoSource)
    }

    static func sendPickedAttachment(_ item: PickedAttachment, selection: AttachmentSelection,
                                     in call: CallController, expired: () -> Void) {
        // The picker is the send action. Never retarget a file to a new roster.
        let attachments = call.attachments
        guard selection.isCurrent(revision: attachments.selectionRevision, audience: call.chatAudience),
              call.canSendAttachment else {
            expired()
            return
        }
        switch item {
        case .file(let url): attachments.send(source: url, selection: selection)
        case .photo(let photo): attachments.send(photo: photo, selection: selection)
        }
    }

    private var invalidDraft: Bool {
        !call.chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !RoomChat.validText(call.chat.draft)
    }

    private var composerStatus: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selectionExpired {
                HStack {
                    Label("房间状态已变化，附件未发送。请重新选择。", systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(ChirpTheme.warning.foreground)
                    Button("关闭") { selectionExpired = false }.roomActionTarget()
                        #if os(macOS)
                        .macAction(.neutral, compact: true)
                        #endif
                }
            }
            if let selectionError {
                ChirpFailureNotice(selectionError) { self.selectionError = nil }
            }
            if let error = call.chat.error {
                #if os(iOS)
                if error.code == ClientErrorCode.chatSendFailed.rawValue,
                   call.chat.messages.last?.delivery == .failed {
                    ChirpFailureNotice(error, explanation: "重发前请核对接收人和送达情况。")
                } else if error.code == ClientErrorCode.chatTextTooLong.rawValue {
                    ChirpFailureNotice(error, explanation: "输入超过 4096 字节。\n原草稿已保留，请修改后再发送。")
                } else {
                    ChirpFailureNotice(error)
                }
                #else
                ChirpFailureNotice(error)
                #endif
            } else if invalidDraft {
                Label("消息包含不支持的字符，请检查粘贴的内容。", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(ChirpTheme.danger.foreground)
            }
            if call.chat.draft.utf8.count >= 3500 {
                #if os(iOS)
                let size = String(call.chat.draft.utf8.count)
                MessageText(call.chat.error?.code == ClientErrorCode.chatTextTooLong.rawValue
                            ? "原草稿 \(size) / 4096 字节" : "当前草稿 \(size) / 4096 字节")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(ChirpTheme.secondary)
                    .padding(.leading, 54)
                #else
                MessageText("\(call.chat.draft.utf8.count)/4096 字节").font(.footnote.monospacedDigit())
                #endif
            }
            if call.canSendChat && call.chat.draftAudience != call.chatAudience {
                Text("发送前请核对当前房间成员。").font(.footnote).foregroundStyle(ChirpTheme.warning.foreground)
            }
            AttachmentComposerStatus(attachments: attachments)
            #if os(macOS)
            if let sendingNotice {
                MessageText(sendingNotice)
                    .font(.callout).foregroundStyle(ChirpTheme.muted)
                    .padding(.horizontal, 4)
            }
            #endif
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // A queue of stalled transfers must leave the text field and send button reachable.
            ViewThatFits(in: .vertical) {
                composerStatus.fixedSize(horizontal: false, vertical: true)
                ScrollView { composerStatus }
            }
            .frame(maxHeight: compact ? 72 : 112, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            let audience = call.chatAudience
            compose(entryID: call.chat.admission?.entryID, audience: audience)
        }
        .fileImporter(isPresented: $showsAttachmentPicker, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            guard let filePicker else { return }
            self.filePicker = nil
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Self.sendPickedAttachment(.file(url), selection: filePicker, in: call) { selectionExpired = true }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    selectionError = .capture(error, fallback: .attachmentTransferFailed)
                }
            }
        } onCancellation: {
            filePicker = nil
        }
        #if os(macOS)
        .fileDialogConfirmationLabel(LocalizedMessage("发送").localized(in: locale))
        #else
        .sheet(item: $photoPicker) { selection in
            RoomPhotoPicker { photo in
                guard photoPicker?.id == selection.id else { return }
                photoPicker = nil
                guard let photo else { return }
                Self.sendPickedAttachment(.photo(photo), selection: selection, in: call) { selectionExpired = true }
            }
        }
        #endif
        .sheet(item: $review) { item in
            ReviewDraftSheet(call: call, review: item).chirpSheet()
        }
        .onChange(of: call.chat.admission?.entryID) {
            showsSoloHint = false
            review = nil
            draftFocused = false
            dismissPickers()
        }
        .onChange(of: call.members.count) { showsSoloHint = false }
        .onChange(of: attachments.selectionRevision) {
            let needsReselection = choosingAttachment || selectionExpired
            dismissPickers()
            selectionExpired = needsReselection
        }
        .background { AttachmentPreviewPresenter(attachments: call.attachments) }
        #if os(iOS)
        .preference(key: PhoneChatCover.self, value: showsSoloHint || choosingAttachment || review != nil || attachments.preview != nil)
        #endif
        .privacySensitive()
    }

    @ViewBuilder private func compose(entryID: String?, audience: RoomAudience?) -> some View {
        // A key switch briefly pauses sending. Keep the same local editor
        // and its input method alive for the entire room admission.
        let canEdit = entryID != nil
        let invalid = invalidDraft || call.chat.error?.code == ClientErrorCode.chatTextTooLong.rawValue
        HStack(alignment: .bottom, spacing: 10) {
            attachmentButton
            TextField(prompt, text: Binding(
                get: { call.chat.admission?.entryID == entryID ? call.chat.draft : "" },
                set: { if let entryID { call.setChatDraft($0, entryID: entryID) } }),
                      prompt: Text(prompt).foregroundColor(ChirpTheme.muted), axis: .vertical)
                .focused($draftFocused)
                .accessibilityLabel("发条消息…")
                .lineLimit(1...(compact ? 2 : 4))
                .textFieldStyle(.plain)
                .foregroundStyle(canEdit ? ChirpTheme.ink : ChirpTheme.disabledForeground)
                #if os(macOS)
                // A 13 pt field clips the last line of an unfocused multiline Chinese draft.
                .font(.system(size: editorFontSize))
                .padding(.vertical, 8)
                .frame(minHeight: 34)
                #else
                .font(.body)
                .padding(.horizontal, 15).padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(canEdit ? ChirpTheme.surfaceSubtle : ChirpTheme.disabledBackground,
                            in: .rect(cornerRadius: inputRadius))
                .overlay {
                    if canEdit && (invalid || draftFocused) {
                        RoundedRectangle(cornerRadius: inputRadius)
                            .strokeBorder(invalid ? ChirpTheme.danger.border : ChirpTheme.focusRing, lineWidth: 1.5)
                            .allowsHitTesting(false)
                    }
                }
                #endif
                .contentShape(.rect)
                .simultaneousGesture(TapGesture().onEnded {
                    if canEdit { draftFocused = true }
                })
                .autocorrectionDisabled()
                .disabled(!canEdit)
                #if os(macOS)
                .onKeyPress(keys: Self.returnKeys, phases: .down) { key in
                    Self.handleReturn(modifiers: key.modifiers, editor: NSApp.keyWindow?.firstResponder as? NSTextView) {
                        post(to: audience)
                    }
                }
                .messageHelp("回车发送，Shift＋回车换行")
                #endif
                #if os(iOS)
                .toolbar {
                    if draftFocused {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { draftFocused = false } label: {
                                Label("收起键盘", systemImage: "keyboard.chevron.compact.down")
                            }
                            .accessibilityIdentifier("room-chat-hide-keyboard")
                        }
                    }
                }
                #endif
                .accessibilityIdentifier("room-chat-composer")
            Button {
                #if os(macOS)
                guard (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
                #endif
                post(to: audience)
            } label: {
                MessageLabel("发送", systemImage: "arrow.up")
                    .font(.body.weight(.semibold))
                    #if os(macOS)
                    .frame(width: 34, height: 34)
                    #else
                    .frame(width: 44, height: 44)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    #endif
            }
            .labelStyle(.iconOnly)
            .buttonStyle(ChirpButtonStyle(shape: Circle(), tone: .primary))
            .messageHelp("发送")
            .disabled(!call.canSendChat)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: call.isSwitchingKeys)
            #if os(iOS)
            .keyboardShortcut(sendShortcut)
            #endif
            .accessibilityIdentifier("room-chat-send")
        }
        #if os(macOS)
        .padding(5)
        .background(canEdit ? ChirpTheme.surface : ChirpTheme.disabledBackground, in: .rect(cornerRadius: inputRadius))
        .chirpInputOutline(radius: inputRadius, focused: draftFocused && canEdit, invalid: invalid && canEdit)
        // On iOS the keyboard drives this transition. Animating the editor
        // can make UIKit resign and reacquire focus while composing text.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: draftFocused)
        #endif
        #if os(iOS)
        if !draftFocused, let sendingNotice {
            MessageText(sendingNotice)
                .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .center)
                .accessibilityShowsLargeContentViewer()
        }
        #endif
    }

    private var inputRadius: CGFloat {
        #if os(iOS)
        22
        #else
        14
        #endif
    }

    private func post(to audience: RoomAudience?) {
        guard call.canSendChat else { return }
        if let audience, audience == call.chatAudience, call.chat.draftAudience != audience {
            draftFocused = false
            review = DraftReview(text: call.chat.draft, audience: audience)
        } else {
            call.sendChat(to: audience)
        }
    }

    private var attachmentButton: some View {
        let alone = call.members.count <= 1
        #if os(iOS)
        // The composer sits at the bottom edge, including above the keyboard.
        let hintEdge = Edge.bottom
        #else
        let hintEdge = Edge.top
        #endif
        return Group {
            #if os(iOS)
            RoomAttachmentMenu(choosePhoto: { photoPicker = beginAttachmentSelection() },
                               chooseFile: chooseFile,
                               soloHint: alone ? { showsSoloHint = true } : nil)
            #else
            Button {
                if alone { showsSoloHint = true }
                else { chooseFile() }
            } label: {
                MessageLabel("发送图片或文件", systemImage: "paperclip")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 34, height: 34).contentShape(.circle)
            }
            .background { MacHoverHighlight(shape: Circle(), fill: ChirpTheme.hover) }
            .messageHelp("发送图片或文件")
            #endif
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(ChirpTheme.icon)
        .accessibilityIdentifier("room-chat-attach")
        .disabled(!alone && (attachments.maintenanceActive || attachments.isSending || !call.canSendAttachment))
        .popover(isPresented: $showsSoloHint, arrowEdge: hintEdge) {
            Text("目前只有你。其他成员加入后才能发送附件。")
                .environment(\.locale, locale)
                .font(.callout).foregroundStyle(ChirpTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 250, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .accessibilityIdentifier("room-chat-solo-hint")
                #if os(iOS)
                .presentationCompactAdaptation(.popover)
                #endif
        }
    }

    private var sendingNotice: LocalizedMessage? {
        if call.showsConnectionWarning { return "安全连接就绪后即可发送消息。" }
        #if os(iOS)
        if attachments.maintenanceActive && call.canSendChat { return "维护期间仍可发送文字。" }
        #endif
        if attachments.maintenanceActive { return "维护中，暂停发送新附件。" }
        return nil
    }

    private func beginAttachmentSelection() -> AttachmentSelection? {
        draftFocused = false
        guard !attachments.maintenanceActive else {
            selectionError = ClientFailure(.maintenance)
            return nil
        }
        selectionExpired = false
        guard call.members.count > 1 else {
            showsSoloHint = true
            return nil
        }
        guard call.canSendAttachment, let audience = call.chatAudience else {
            selectionError = ClientFailure(.chatNotReady)
            return nil
        }
        selectionError = nil
        return AttachmentSelection(revision: attachments.selectionRevision, audience: audience)
    }

    private func chooseFile() {
        guard let selection = beginAttachmentSelection() else { return }
        filePicker = selection
        showsAttachmentPicker = true
    }

    private var choosingAttachment: Bool {
        #if os(iOS)
        filePicker != nil || photoPicker != nil
        #else
        filePicker != nil
        #endif
    }

    private func dismissPickers() {
        showsAttachmentPicker = false
        filePicker = nil
        selectionError = nil
        selectionExpired = false
        #if os(iOS)
        photoPicker = nil
        #endif
    }
}

#if os(iOS)
struct RoomAttachmentMenu: View {
    let choosePhoto: () -> Void
    let chooseFile: () -> Void
    var soloHint: (() -> Void)?
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if let soloHint {
            Button(action: soloHint) { label }
        } else {
            Menu {
                Button("发送照片", systemImage: "photo.on.rectangle", action: choosePhoto)
                    .accessibilityIdentifier("room-chat-choose-photo")
                Button("发送文件", systemImage: "doc", action: chooseFile)
                    .accessibilityIdentifier("room-chat-choose-file")
            } label: { label }
        }
    }

    private var label: some View {
        MessageLabel("添加附件", systemImage: "paperclip")
            .font(.body.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(width: 44, height: 44)
            .foregroundStyle(enabled ? ChirpTheme.link : ChirpTheme.disabledForeground)
            .background(enabled ? ChirpTheme.accentSubtle : ChirpTheme.disabledBackground, in: .circle)
            .contentShape(.rect)
    }
}

/// PHPicker grants access to the selected image only; no library-wide authorization.
struct RoomPhotoPicker: UIViewControllerRepresentable {
    let onFinish: (AttachmentPhotoSource?) -> Void

    static var configuration: PHPickerConfiguration {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.selection = .continuous
        configuration.preferredAssetRepresentationMode = .current
        return configuration
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        let picker = PHPickerViewController(configuration: Self.configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    @MainActor final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onFinish: (AttachmentPhotoSource?) -> Void
        init(onFinish: @escaping (AttachmentPhotoSource?) -> Void) { self.onFinish = onFinish }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onFinish(results.first.map { AttachmentPhotoSource(provider: $0.itemProvider) })
        }
    }
}
#endif

#if os(iOS)
struct PhoneChatCover: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = nextValue() || value }
}
#endif

struct RoomChatPanel: View {
    @ObservedObject var call: CallController
    @State private var inspected: ChatMessage?
    #if os(iOS)
    let showsTitle: Bool
    let compact: Bool
    @FocusState.Binding var draftFocused: Bool
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if showsTitle {
                MessageLabel("房间聊天", systemImage: "bubble.left.and.bubble.right")
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(ChirpTheme.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18).frame(minHeight: 48)
                    .accessibilityAddTraits(.isHeader)
                Divider()
            }
            #endif
            RoomChatTranscript(messages: call.chat.messages, localIdentity: call.chat.admission?.entryID, attachments: call.attachments,
                draftIsEmpty: call.chat.draft.isEmpty, unreadCount: call.chat.unreadCount, markRead: call.markChatRead, restore: { id in
                    if let entryID = call.chat.admission?.entryID { call.restoreFailedChat(id, entryID: entryID) }
                }, inspect: { inspected = $0 })
                .equatable()
                .sheet(item: $inspected) { message in
                    if let scope = message.scope { ChatDetails(call: call, message: message, scope: scope).chirpSheet() }
                }
                .onChange(of: call.chat.admission?.entryID) { inspected = nil }
                #if os(iOS)
                .preference(key: PhoneChatCover.self, value: inspected != nil)
                .contentShape(.rect)
                .simultaneousGesture(TapGesture().onEnded { draftFocused = false })
                #endif
            #if os(iOS)
            Divider().overlay(ChirpTheme.separator)
            RoomChatComposer(call: call, compact: compact, draftFocused: $draftFocused)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(ChirpTheme.raised)
            #endif
        }
        #if os(iOS)
        .background(ChirpTheme.chatCanvas)
        #endif
    }
}

/// Audio activity and composer edits do not invalidate the message list.
struct RoomChatTranscript: View, Equatable {
    let messages: [ChatMessage]
    let localIdentity: String?
    let attachments: RoomAttachmentController
    let draftIsEmpty: Bool
    let unreadCount: Int
    let markRead: (String) -> Void
    let restore: (UUID) -> Void
    let inspect: (ChatMessage) -> Void
    #if os(macOS)
    @Environment(\.appearsActive) private var active
    #else
    @Environment(\.scenePhase) private var phase
    @Environment(\.phoneChatVisible) private var visible
    private var active: Bool { visible && phase == .active }
    #endif
    private struct Viewport: Equatable {
        let lastID: String?
        let atEnd: Bool
        var size: CGSize = .zero
        var contentHeight: CGFloat = 0
    }
    @State private var viewport = Viewport(lastID: nil, atEnd: true)
    private var isNearBottom: Bool { viewport.atEnd }
    private var readID: String? { active && viewport.atEnd ? viewport.lastID : nil }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.messages == rhs.messages && lhs.localIdentity == rhs.localIdentity && lhs.draftIsEmpty == rhs.draftIsEmpty
            && lhs.unreadCount == rhs.unreadCount
    }

    private func isContinuation(at index: Int) -> Bool {
        guard index > 0 else { return false }
        let previous = messages[index - 1]
        let current = messages[index]
        return current.sender == previous.sender
            && current.identity == previous.identity && current.scope?.author == previous.scope?.author
            && abs(current.time.timeIntervalSince(previous.time)) < 120
    }

    var body: some View {
        ScrollViewReader { proxy in
            transcript(
                scrollToEnd: {
                    if let id = messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                },
                jumpToLatest: {
                    if let id = messages.last?.id {
                        proxy.scrollTo(id, anchor: .bottom)
                        Task { @MainActor in
                            if !viewport.atEnd, let last = messages.last?.id {
                                proxy.scrollTo(last, anchor: .bottom)
                            }
                        }
                    }
                }
            )
        }
    }

    private func transcript(scrollToEnd: @escaping () -> Void, jumpToLatest: @escaping () -> Void) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    let continuation = isContinuation(at: index)
                    RoomChatMessageRow(
                        message: message,
                        isOwn: message.sender == localIdentity,
                        attachments: attachments,
                        canRestore: draftIsEmpty,
                        restore: restore,
                        isClusterContinuation: continuation,
                        inspect: inspect
                    )
                    .equatable()
                    #if os(iOS)
                    // Keep both gutters inside each scroll target, including a single message.
                    .padding(.horizontal, 16)
                    #endif
                    // Align to the full bottom inset so pixel rounding cannot
                    // leave an automatically followed message just out of range.
                    .padding(.bottom, index == messages.count - 1 ? 18 : 0)
                    #if os(iOS)
                    .padding(.top, index == 0 ? 0 : (continuation ? 5 : 8))
                    #else
                    .padding(.top, continuation ? 5 : 16)
                    #endif
                    .id(message.id)
                }
            }
            #if os(iOS)
            .padding(.top, messages.isEmpty ? 0 : 18)
            #else
            .padding(.horizontal, 18)
            #endif
            .scrollTargetLayout()
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onAppear(perform: scrollToEnd)
        .defaultScrollAnchor(messages.isEmpty ? .center : .bottom, for: .alignment)
        #else
        .onAppear(perform: scrollToEnd)
        #endif
        .overlay {
            if messages.isEmpty {
                // The waiting list and a multiline draft can leave just a few
                // lines for the transcript. Never scroll a clipped empty state.
                ViewThatFits(in: .vertical) {
                    RoomChatEmptyState().fixedSize(horizontal: false, vertical: true)
                    #if os(iOS)
                    VStack(spacing: 6) {
                        Text("聊点什么吧").font(.callout.weight(.semibold)).foregroundStyle(ChirpTheme.ink)
                        Text("只显示本次加入后的消息，离开房间后清空。")
                            .font(.footnote).foregroundStyle(ChirpTheme.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 8)
                    .fixedSize(horizontal: false, vertical: true)
                    #endif
                    Label("聊点什么吧", systemImage: "bubble.left.and.bubble.right")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Color.clear
                }
                .padding(.horizontal, 18)
                .allowsHitTesting(false)
                #if os(iOS)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("聊点什么吧")
                .accessibilityValue("只显示本次加入后的消息，离开房间后清空。")
                .accessibilityIdentifier("room-chat-empty")
                #endif
            }
        }
        #if os(macOS)
        .defaultScrollAnchor(messages.isEmpty ? .center : .top, for: .alignment)
        #endif
        // A lazy row can stay mounted after it scrolls out of view. Measure the
        // end of the transcript itself, excluding its 18 pt bottom padding.
        .onScrollGeometryChange(for: Viewport.self) { [lastID = messages.last?.id] geometry in
            Viewport(lastID: lastID, atEnd: geometry.visibleRect.height > 0
                     && geometry.contentSize.height - geometry.visibleRect.maxY <= 18,
                     size: geometry.containerSize, contentHeight: geometry.contentSize.height)
        } action: { _, current in
            // SwiftUI may coalesce intermediate geometry during a push. Use
            // our last observed position, not an unpublished intermediate one.
            let previous = viewport
            viewport = current
            // Decide whether to follow using the position *before* the new row
            // changed the content height. Preserve the position while reading history.
            let newMessage = previous.lastID != current.lastID
            let followMessage = newMessage && (previous.lastID == nil || previous.atEnd || messages.last?.sender == localIdentity)
            #if os(iOS)
            // After a navigation push a lazy stack can resolve its row heights
            // in another layout pass, even if the phone viewport stays fixed.
            let resized = previous.size != current.size || previous.contentHeight != current.contentHeight
            if !current.atEnd && (followMessage || (previous.atEnd && resized)) {
                jumpToLatest()
            }
            #else
            if !current.atEnd && (followMessage || (previous.atEnd && previous.size != current.size)) {
                scrollToEnd()
            }
            #endif
        }
        .onChange(of: readID) { _, id in
            if let id { markRead(id) }
        }
        #if os(macOS)
        .modifier(MacChatHistoryFooter(visible: !isNearBottom && !messages.isEmpty,
                                       unreadCount: unreadCount, scrollToEnd: jumpToLatest))
        #else
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isNearBottom && !messages.isEmpty {
                Button(action: jumpToLatest) {
                    if unreadCount > 0 {
                        MessageLabel("\(unreadCount) 条新消息", systemImage: "arrow.down")
                            .accessibilityHint("回到最新消息").roomActionTarget()
                    } else {
                        Label("回到最新消息", systemImage: "arrow.down").roomActionTarget()
                    }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(ChirpButtonStyle(shape: Capsule(), tone: unreadCount > 0 ? .primary : .secondary,
                                              compact: true))
                .shadow(color: ChirpTheme.shadow, radius: 6, y: 2)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .accessibilityShowsLargeContentViewer()
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(ChirpTheme.chatCanvas)
                .accessibilityIdentifier("room-chat-latest")
            }
        }
        #endif
        .accessibilityIdentifier("room-chat-transcript")
    }
}

#if os(macOS)
/// Reserve a row below the scroll view so the action never covers a message.
private struct MacChatHistoryFooter: ViewModifier {
    let visible: Bool
    let unreadCount: Int
    let scrollToEnd: () -> Void

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            if visible {
                Button(action: scrollToEnd) {
                    MessageLabel(unreadCount > 0 ? "\(unreadCount) 条新消息" : "回到最新消息", systemImage: "arrow.down")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(ChirpButtonStyle(shape: Capsule(), tone: unreadCount > 0 ? .primary : .secondary,
                                              fullSize: true, compact: true))
                .shadow(color: ChirpTheme.shadow.opacity(0.28), radius: 5, y: 1)
                .accessibilityHint("回到最新消息")
                .accessibilityIdentifier("room-chat-latest")
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .overlay(alignment: .top) { Divider() }
            }
        }
    }
}
#endif

struct RoomChatEmptyState: View {
    var body: some View {
        VStack(spacing: 12) {
            GullArtwork(pose: .mail)
            MessageText("聊点什么吧")
                .font(.system(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(ChirpTheme.ink)
            #if os(iOS)
            MessageText("只显示本次加入后的消息，离开房间后清空。")
                .font(.callout).lineSpacing(3).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #else
            MessageText("这里只显示你本次加入后收到和发出的消息。")
                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            #endif
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        #if os(macOS)
        .accessibilityIdentifier("room-chat-empty")
        #endif
    }
}
