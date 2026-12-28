import CoreTransferable
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// Read the provider's file during the grant. Never request library-wide access.
extension PreparedAvatar: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { try await AvatarImage.load($0.file) }
    }
}

struct ProfileEditView: View {
    let app: ApplicationSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var draft = ProfileDraft()
    @State private var showPhotos = false
    @State private var photo: PhotosPickerItem?
    @State private var showFiles = false
    #if os(macOS)
    @State private var showingAvatarOptions = false
    @FocusState private var avatarFocused: Bool
    @FocusState private var retryFocused: Bool
    private var photoRejected: Bool { saveError?.code == ClientErrorCode.avatarInvalid.rawValue }
    #endif
    @State private var preparing: Task<Void, Never>?
    @State private var discard = false
    @State private var selectionError: ClientFailure?
    @State private var saveError: ClientFailure?
    @State private var saved = false

    private var name: String? { NicknameInput.value(draft.nickname ?? app.name) }
    private var changed: Bool { draft.hasChanges(currentName: app.name) }
    private var busy: Bool { app.busy || preparing != nil }
    private var canSave: Bool { changed && !busy && name != nil && app.signedIn }

    var body: some View {
        NavigationStack {
            #if os(macOS)
            MacDetailSheet(title: "修改头像与昵称", symbol: "person.crop.circle") {
                Section {
                    picker
                    avatarStatus
                    if let selectionError {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
                            if selectionError.code == ClientErrorCode.avatarInvalid.rawValue {
                                Text("无法读取这张图片，请重新选择一张静态图片。")
                            } else {
                                FailureText(selectionError)
                            }
                        }
                        .foregroundStyle(ChirpTheme.danger.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("支持小于 5 MB 的 JPEG、PNG 或 HEIC 图片。")
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                } header: {
                    Label("房间名片预览", systemImage: "person.text.rectangle")
                }
                Section {
                    nicknameField
                } footer: {
                    Text("这台服务器上的成员可以看到你的头像和昵称。")
                }
            } actions: {
                if let error = saveError {
                    saveFailure(error)
                } else if saved {
                    Label("保存成功", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(ChirpTheme.success.foreground)
                        .onAppear { AccessibilityNotification.Announcement(LocalizedMessage("保存成功").localized(in: locale)).post() }
                    Spacer()
                }
                closeButton.keyboardShortcut(.cancelAction)
                if photoRejected {
                    Button("重新选择头像…") { showingAvatarOptions = true }
                        .macAction(.primary)
                        .accessibilityIdentifier("choose-another-avatar")
                } else {
                    saveButton.macAction(.primary)
                        .focused($retryFocused)
                        .keyboardShortcut("s", modifiers: .command)
                }
            }
            .defaultFocus($avatarFocused, selectionError != nil || photoRejected)
            .onChange(of: selectionError, initial: true) { _, error in
                if error != nil { avatarFocused = true }
            }
            .onChange(of: saveError, initial: true) { _, error in
                guard error != nil else { return }
                if photoRejected { avatarFocused = true }
                else { retryFocused = true }
            }
            #else
            ChirpForm {
                Section {
                    picker
                    avatarStatus
                    if let selectionError {
                        FailureText(selectionError).foregroundStyle(ChirpTheme.danger.foreground)
                    }
                } header: {
                } footer: {
                    Text("支持小于 5 MB 的 JPEG、PNG 和 HEIC。上传的是居中裁剪的方图，包含圆形预览外的四角。")
                        .foregroundStyle(ChirpTheme.secondary)
                }
                Section {
                    nicknameField
                } footer: {
                    Text("空间成员可以看到你的头像和昵称。")
                        .foregroundStyle(ChirpTheme.secondary)
                }
                if saved {
                    Section {
                        Label("保存成功", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(ChirpTheme.success.foreground)
                            .onAppear { AccessibilityNotification.Announcement(LocalizedMessage("保存成功").localized(in: locale)).post() }
                    }
                }
            }
            .navigationTitle("编辑资料")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !discard {
                    ToolbarItem(placement: .cancellationAction) { closeButton }
                    ToolbarItem(placement: .confirmationAction) {
                        saveButton.buttonStyle(.glassProminent).tint(ChirpTheme.accent)
                    }
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(width: 528)
        .fixedSize(horizontal: false, vertical: true)
        .presentationSizing(.fitted)
        #else
        .presentationDetents([.height(536), .large])
        .presentationDragIndicator(.visible)
        #endif
        .interactiveDismissDisabled(changed || busy)
        #if os(iOS)
        .alert("保存失败", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } }),
               presenting: saveError) { _ in
            Button("好", role: .cancel) {}
        } message: { error in
            let partial = LocalizedMessage("昵称已保存，头像更改仍待保存。").localized(in: locale)
            Text(verbatim: (draft.nicknameSaved ? partial + "\n" : "") + error.localized(in: locale))
        }
        #endif
        #if os(macOS)
        .sheet(isPresented: $discard) {
            MacDecisionSheet(title: "放弃未保存的更改？", symbol: "person.crop.circle.badge.xmark",
                             tone: ChirpTheme.warning, cancelTitle: "继续编辑") {
                Text("未保存的昵称或头像更改会丢失。已保存的内容不受影响。").lineSpacing(3)
            } action: {
                Button("放弃更改", role: .destructive) {
                    discard = false
                    dismiss()
                }
                .macAction(.danger)
            }
        }
        #else
        .chirpConfirmation("放弃未保存的更改？", isPresented: $discard) {
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            Text("未保存的昵称或头像更改会丢失。已保存的内容不受影响。")
        }
        #endif
        .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .images, preferredItemEncoding: .current)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            prepare {
                guard let selected = try await item.loadTransferable(type: PreparedAvatar.self) else {
                    throw ClientFailure(.avatarInvalid)
                }
                return selected
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: AvatarImage.types) { result in
            switch result {
            case .success(let url): prepare { try await AvatarImage.load(url) }
            case .failure(let error): selectionFailed(error)
            }
        }
        .onDisappear { preparing?.cancel() }
    }

    private var picker: some View {
        Group {
            #if os(macOS)
            Button { showingAvatarOptions = true } label: { profilePreview }
                .buttonStyle(.plain)
                .focusable()
                .focused($avatarFocused)
                .help("更换头像")
            #else
            Menu { avatarActions } label: { profilePreview }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
            #endif
        }
        #if os(macOS)
        .containerValue(\.macFormRole, .plain)
        #endif
        .accessibilityLabel("更换头像")
        .accessibilityValue(Text(verbatim: name ?? app.name))
        .accessibilityIdentifier("change-profile-avatar")
        .disabled(busy)
    }

    @ViewBuilder private var avatarActions: some View {
        #if os(macOS)
        let fileTitle: LocalizedStringKey = "从文件选择"
        #else
        let fileTitle: LocalizedStringKey = "选择图片文件"
        #endif
        avatarAction("从照片选择", symbol: "photo") { showPhotos = true }
            .accessibilityIdentifier("choose-avatar-photo")
        avatarAction(fileTitle, symbol: "folder") { showFiles = true }
            .accessibilityIdentifier("choose-avatar-file")
        if app.ownProfile?.avatarRevision != nil && !draft.avatar.removing {
            #if os(macOS)
            Divider().padding(.horizontal, 10)
            #endif
            avatarAction("移除头像", symbol: "trash", role: .destructive) { stage(.remove) }
                .accessibilityIdentifier("remove-profile-avatar")
        }
    }

    private func avatarAction(_ title: LocalizedStringKey, symbol: String, role: ButtonRole? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, role: role) {
            #if os(macOS)
            showingAvatarOptions = false
            #endif
            action()
        }
    }

    private var profilePreview: some View {
        #if os(macOS)
        HStack(spacing: 16) {
            preview
            previewLabel.frame(maxWidth: 158, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { TidePanorama(placement: .roomCover) }
        .background(ChirpTheme.sea)
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .contentShape(.rect(cornerRadius: 18, style: .continuous))
        #else
        VStack(spacing: 8) {
            preview
                .padding(4).background(ChirpTheme.surface, in: .circle)
                .shadow(color: ChirpTheme.shadow, radius: 7, y: 3)
                .padding(.top, 22)
            Label("更换头像", systemImage: "photo")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ChirpTheme.link)
                .frame(minHeight: 36)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
        .background(alignment: .top) {
            CoastalCover(daylight: .sail, textWidth: 0).frame(height: 94)
        }
        .background(ChirpTheme.surface)
        .contentShape(.rect)
        .privacySensitive()
        #endif
    }

    @ViewBuilder private var preview: some View {
        let account = app.device?.bundle.account
        #if os(macOS)
        let side: CGFloat = 96
        #else
        let side: CGFloat = 96
        #endif
        if let image = draft.avatar.preview(saved: account.flatMap { app.avatars.image(for: $0) }) {
            AvatarPhoto(image: image).frame(width: side, height: side)
                .clipShape(.circle)
                #if os(macOS)
                .overlay { Circle().strokeBorder(.white.opacity(0.85), lineWidth: 1.5) }
                #endif
        } else {
            ChirpInitial(name: name ?? app.name, key: account?.hexString ?? app.name, size: side)
                #if os(macOS)
                .padding(3)
                .background(.white.opacity(0.22), in: .circle)
                #endif
        }
    }

    #if os(macOS)
    private var previewLabel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: name ?? app.name)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .lineLimit(2).privacySensitive()
                .foregroundStyle(.white)
            Label("更换头像", systemImage: "photo")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color(red: 0.06, green: 0.22, blue: 0.34))
                .padding(.horizontal, 12).frame(height: 32)
                .background(.white.opacity(0.96), in: .capsule)
                .popover(isPresented: $showingAvatarOptions, arrowEdge: .trailing) {
                    VStack(spacing: 1) { avatarActions }
                        .environment(\.locale, locale)
                        .buttonStyle(MacAvatarOptionStyle())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(6)
                        .background(ChirpTheme.raised, in: .rect(cornerRadius: 14))
                        .presentationBackground(ChirpTheme.raised)
                        .onExitCommand { showingAvatarOptions = false }
                }
        }
    }
    #endif

    @ViewBuilder private var avatarStatus: some View {
        if preparing != nil {
            ProgressView("正在处理图片…")
        } else if draft.avatar.changed {
            HStack {
                #if os(macOS)
                if photoRejected {
                    Label("头像图片无效，请换一张静态图片", systemImage: "photo.badge.exclamationmark")
                        .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.danger.foreground)
                } else if saveError != nil {
                    Label("头像更改尚未保存", systemImage: "photo")
                        .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                } else {
                    Label(draft.avatar.removing ? "保存后将使用昵称首字" : "已选新头像，保存后生效",
                          systemImage: draft.avatar.removing ? "person.crop.circle" : "photo.badge.checkmark")
                        .font(.callout.weight(.medium)).foregroundStyle(ChirpTheme.accent)
                }
                #else
                Label(draft.avatar.removing ? "保存后将使用昵称首字" : "已选择新头像",
                      systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium)).foregroundStyle(ChirpTheme.success.foreground)
                #endif
                Spacer()
                Button("撤销") { stage(.unchanged) }
                    #if os(macOS)
                    .macAction(.neutral, compact: true)
                    #else
                    .buttonStyle(.borderless).frame(minWidth: 44, minHeight: 44)
                    #endif
                    .disabled(app.busy).accessibilityIdentifier("undo-profile-avatar")
            }
        } else if let profile = app.ownProfile, profile.avatarRevision != nil, app.avatars.image(for: profile.id) == nil {
            switch app.avatars.failure(for: profile.id) {
            case .invalid:
                Text("已保存的头像格式无效，请重新选择或移除头像。").foregroundStyle(ChirpTheme.warning.foreground)
            case .retry:
                Text("暂时无法显示已保存的头像，稍后会自动重试。").foregroundStyle(ChirpTheme.warning.foreground)
            case nil:
                ProgressView("正在加载头像…")
            }
        }
    }

    @ViewBuilder private var nicknameField: some View {
        ChirpFormField(label: "昵称", invalid: name == nil) {
            TextField("昵称", text: Binding(get: { draft.nickname ?? app.name }, set: {
                #if os(macOS)
                guard $0 != (draft.nickname ?? app.name) else { return }
                #endif
                draft.nickname = $0 == app.name ? nil : $0
                #if os(macOS)
                if !photoRejected { saveError = nil }
                #endif
                saved = false
            }))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .submitLabel(.done)
            #endif
            #if os(macOS)
            .focusEffectDisabled()
            #endif
            .privacySensitive()
            .accessibilityIdentifier("nickname-input")
        }
        .disabled(busy)
        if name == nil {
            #if os(macOS)
            Label((draft.nickname ?? app.name).isEmpty ? "请输入昵称" : "请输入 1 至 80 个字符的单行昵称。",
                  systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(ChirpTheme.danger.foreground)
            #else
            Text("请输入 1 至 80 个字符的单行昵称。").foregroundStyle(ChirpTheme.danger.foreground)
            #endif
        }
    }

    #if os(macOS)
    private func saveFailure(_ error: ClientFailure) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(draft.nicknameSaved ? "头像未保存" : "保存失败", systemImage: "exclamationmark.circle.fill")
                .font(.body.weight(.semibold)).foregroundStyle(ChirpTheme.danger.foreground)
            if draft.nicknameSaved {
                Text("昵称已保存，无需再次修改。")
            }
            if photoRejected {
                Text("请更换图片或撤销头像更改。")
            } else {
                FailureText(error)
            }
        }
        .font(.callout).lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("profile-save-failure")
        .onAppear { AccessibilityNotification.Announcement(error.localized(in: locale)).post() }
    }
    #endif

    private var closeButton: some View {
        Button {
            if changed || preparing != nil { discard = true } else { dismiss() }
        } label: {
            if changed || preparing != nil { Text("取消") } else { Text("关闭") }
        }
        .disabled(app.busy)
        .accessibilityIdentifier("cancel-profile-edits")
    }

    private var saveButton: some View {
        Button {
            guard canSave else { return }
            #if os(macOS)
            saveError = nil
            #endif
            app.run {
                saved = false
                do {
                    try await draft.save(currentName: app.name, rename: app.updateNickname, changeAvatar: app.updateAvatar)
                    selectionError = nil
                    saved = true
                } catch {
                    saveError = .capture(error)
                }
            }
        } label: {
            #if os(macOS)
            Text(app.busy ? "正在保存…" : saveError == nil ? "保存" : "重试")
            #else
            if app.busy { ProgressView().accessibilityLabel("正在保存…") }
            else { Text("保存") }
            #endif
        }
        .disabled(!canSave)
        .accessibilityIdentifier("save-profile")
    }

    private func stage(_ change: ProfileDraft.Avatar) {
        draft.avatar = change
        #if os(macOS)
        saveError = nil
        #endif
        saved = false
        selectionError = nil
    }

    private func prepare(_ load: @escaping () async throws -> PreparedAvatar) {
        guard !busy else { return }
        selectionError = nil
        preparing = Task {
            defer { preparing = nil; photo = nil }
            do {
                let selected = try await load()
                try Task.checkCancellation()
                stage(.replace(selected))
            } catch { selectionFailed(error) }
        }
    }

    private func selectionFailed(_ error: Error) {
        guard !Task.isCancelled, !(error is CancellationError), (error as? CocoaError)?.code != .userCancelled else { return }
        saved = false
        selectionError = .capture(error, fallback: .avatarInvalid)
    }
}

#if os(macOS)
private struct MacAvatarOptionStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let destructive = configuration.role == .destructive
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let highlight = destructive ? ChirpTheme.danger.background : ChirpTheme.hover
        configuration.label
            .labelStyle(.titleAndIcon)
            .labelReservedIconWidth(18).labelIconToTitleSpacing(8)
            .font(.body.weight(.medium))
            .foregroundStyle(destructive ? ChirpTheme.danger.foreground : ChirpTheme.ink)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background(hovered || configuration.isPressed ? highlight : .clear, in: shape)
            .contentShape([.interaction, .focusEffect], shape)
            .onHover { hovered = $0 }
    }
}
#endif
