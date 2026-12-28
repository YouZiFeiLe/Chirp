import SwiftUI
import UniformTypeIdentifiers

private extension View {
    /// On iOS the enclosing phoneAction provides the entire 44 pt target.
    @ViewBuilder func attachmentActionLabel() -> some View {
        #if os(macOS)
        self.roomActionTarget()
        #else
        self
        #endif
    }
}

private extension AttachmentTransferState {
    var title: LocalizedMessage {
        switch phase {
        case .waiting: remoteState == .completed ? "附件可下载" : remoteState == .paused ? "发送方上传已暂停" : "等待发送方上传"
        case .reserving: "正在准备上传"
        case .uploading: "正在上传"
        case .waitingForUpload: "等待发送方完成上传"
        case .downloading: "正在下载"
        case .verifying: "正在校验附件"
        case .completed:
            if remoteState == .expired { "服务器副本已过期，本地仍可用" }
            else if remoteState == .delivered || receipt == .unavailable { "分发已结束，本地仍可用" }
            else if receipt == .sending { "本机已收到，正在发送回执" }
            else if receipt == .retry { "本机已收到，回执未确认" }
            else { "附件已就绪" }
        case .retryableFailure: "传输中断，可以继续"
        case .failed: "附件校验或权限检查失败"
        case .cancelling: "正在确认取消结果"
        case .cancelled: "发送方已取消附件"
        case .expired: "附件已过期"
        case .downloadPaused: "下载已暂停"
        }
    }
}

struct AttachmentComposerStatus: View {
    @ObservedObject var attachments: RoomAttachmentController
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let preparing = attachments.preparingAttachment
            if preparing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("正在准备附件…").font(.subheadline.weight(.medium))
                    Spacer(minLength: 4)
                    Button { attachments.cancelPreparation() } label: { MessageText("取消").attachmentActionLabel() }
                        #if os(macOS)
                        .macAction(.neutral, compact: true)
                        #else
                        .phoneAction(.neutral)
                        #endif
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(ChirpTheme.surfaceSubtle, in: .rect(cornerRadius: 12, style: .continuous))
            }
            ForEach(attachments.unpublished) { info in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: info.name).font(.caption.weight(.medium)).foregroundStyle(ChirpTheme.ink)
                        .lineLimit(2).truncationMode(.middle)
                    if let state = attachments.states[info.id] { MessageText(state.title) }
                    AttachmentTransferActions(info: info, attachments: attachments)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ChirpTheme.surfaceSubtle, in: .rect(cornerRadius: 12, style: .continuous))
            }
            if attachments.states.values.contains(where: \.busy) {
                if attachments.networkPolicy == .paused { MessageText("语音优先：附件传输已暂停") }
                else if attachments.networkPolicy == .constrained { MessageText("语音优先：附件正在低速传输") }
            }
            if let error = attachments.error { ChirpFailureNotice(error, dismiss: attachments.dismissError) }
        }
        #if os(macOS)
        .font(.callout).foregroundStyle(ChirpTheme.secondary)
        #else
        .font(.caption).foregroundStyle(ChirpTheme.secondary)
        #endif
    }
}

private struct AttachmentTransferActions: View {
    let info: AttachmentInfo
    @ObservedObject var attachments: RoomAttachmentController
    private var state: AttachmentTransferState? { attachments.states[info.id] }
    private var hasActions: Bool {
        attachments.canRetry(info) || attachments.canCancel(info) || (state?.pendingUpload != true && state?.busy == true)
    }
    var body: some View {
        if hasActions {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { buttons }
            }
            .font(.callout.weight(.medium))
            #if os(macOS)
            .macAction(.neutral, compact: true)
            #else
            .phoneAction(.neutral)
            #endif
        }
    }
    @ViewBuilder private var buttons: some View {
        if attachments.canRetry(info) {
            Button { attachments.retry(info) } label: {
                #if os(macOS)
                let retry = state?.receipt == .retry || state?.pendingUpload == true
                let action: LocalizedMessage = state?.receipt == .retry ? "重新发送回执" : state?.pendingUpload == true ? "重试上传" : "继续下载"
                MessageLabel(action, systemImage: retry ? "arrow.clockwise" : "play.fill").attachmentActionLabel()
                #else
                let action: LocalizedMessage = state?.receipt == .retry ? "重试回执" : state?.pendingUpload == true ? "重试上传" : "继续下载"
                MessageLabel(action, systemImage: "arrow.clockwise").attachmentActionLabel()
                #endif
            }
        }
        if attachments.canCancel(info) {
            Button { attachments.cancelUpload(info) } label: {
                MessageLabel(state?.phase == .cancelling ? "重试取消" : "取消上传", systemImage: "xmark").attachmentActionLabel()
            }
        }
        if state?.pendingUpload != true, state?.busy == true {
            Button { attachments.pauseDownload(info) } label: { MessageLabel("暂停下载", systemImage: "pause").attachmentActionLabel() }
        }
    }
}

struct AttachmentThumbnailButton: View {
    let image: CGImage
    let canOpen: Bool
    let open: () -> Void
    #if os(iOS)
    private let style = ChirpInteractiveCardStyle(radius: 12, showsIdleBorder: true)
    #endif

    var body: some View {
        Button(action: open) {
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                #if os(macOS)
                .clipShape(MacCardButtonStyle.shape)
                #else
                .clipShape(style.shape)
                #endif
                .overlay(alignment: .bottomTrailing) {
                    if canOpen {
                        ViewThatFits {
                            expandIcon.fixedSize()
                            Color.clear
                        }
                        .allowsHitTesting(false)
                    }
                }
        }
        #if os(macOS)
        .buttonStyle(MacCardButtonStyle(surface: .thumbnail))
        #else
        .buttonStyle(style)
        #endif
        .disabled(!canOpen)
        .messageAccessibilityLabel("查看图片")
        .help("查看图片")
    }

    private var expandIcon: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(ChirpTheme.ink)
            .frame(width: 28, height: 28)
            .glassEffect(.regular, in: .circle)
            .padding(8)
            .accessibilityHidden(true)
    }
}

#if os(macOS)
private struct MacTransferProgressStyle: ProgressViewStyle {
    let paused: Bool

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { proxy in
            Capsule().fill(ChirpTheme.separator)
                .overlay(alignment: .leading) {
                    Capsule().fill(paused ? ChirpTheme.icon : ChirpTheme.accent)
                        .frame(width: proxy.size.width * (configuration.fractionCompleted ?? 0))
                }
        }
        .frame(height: 6)
    }
}
#endif

struct RoomAttachmentRow: View {
    private var detailFont: Font {
        #if os(macOS)
        .callout
        #else
        .footnote
        #endif
    }

    let info: AttachmentInfo
    @ObservedObject var attachments: RoomAttachmentController
    @State private var thumbnail: AttachmentImage?
    @State private var showsExportFolder = false
    @State private var saving = false
    @State private var saved = false
    @State private var folderError: ClientFailure?
    private var state: AttachmentTransferState? { attachments.states[info.id] }
    private var cacheCleared: Bool {
        !attachments.available(info) && state?.phase != .cancelled && state?.phase != .expired
    }
    private var number: Int { Int((state?.progress ?? 0) * 100) }
    private var canOpen: Bool {
        attachments.available(info) && state?.busy != true && state?.phase != .cancelling
            && state?.phase != .failed && state?.phase != .retryableFailure && state?.phase != .downloadPaused
            && (state?.cached == true || state?.remoteState == .completed)
    }
    private func transferStatus(_ state: AttachmentTransferState) -> some View {
        let ready = state.phase == .completed && attachments.available(info)
        #if os(macOS)
        let title: LocalizedMessage = state.receipt == .retry && ready
            ? "本机已收到文件，回执是否送达尚未确认。" : state.title
        return MessageText(title)
            .font(detailFont)
            .foregroundStyle(state.receipt == .retry ? ChirpTheme.warning.foreground :
                state.failed ? ChirpTheme.danger.foreground : (ready ? ChirpTheme.success.foreground : ChirpTheme.secondary))
        #else
        return MessageText(state.title)
            .font(detailFont)
            .foregroundStyle(state.receipt == .retry ? ChirpTheme.warning.foreground :
                state.failed ? ChirpTheme.danger.foreground : (ready ? ChirpTheme.success.foreground : ChirpTheme.secondary))
        #endif
    }

    private var fileSymbol: String {
        if info.isImage { return "photo.fill" }
        switch (info.name as NSString).pathExtension.lowercased() {
        case "pdf": return "doc.richtext.fill"
        case "zip", "gz", "tar", "7z", "rar": return "archivebox.fill"
        case "mp3", "m4a", "wav", "flac", "aac", "ogg": return "waveform"
        case "mp4", "mov", "mkv", "webm": return "film"
        case "txt", "md", "json", "csv", "log": return "doc.text.fill"
        default: return "doc.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let thumbnail, attachments.available(info) {
                AttachmentThumbnailButton(image: thumbnail.image, canOpen: canOpen) {
                    Task { await attachments.showPreview(info) }
                }
                // Limit the space offered to the button so its outline follows the fitted image.
                .frame(maxWidth: 256, maxHeight: 184)
            }
            HStack(spacing: 11) {
                Image(systemName: fileSymbol)
                    #if os(iOS)
                    .font(.body.weight(.semibold))
                    #else
                    .font(.system(size: 16, weight: .semibold))
                    #endif
                    .foregroundStyle(ChirpTheme.accent)
                    .frame(width: 38, height: 38)
                    .background(ChirpTheme.accentSubtle, in: .rect(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: info.name)
                        #if os(iOS)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        #else
                        .lineLimit(2)
                        .truncationMode(.middle).textSelection(.enabled)
                        #endif
                        .help(Text(verbatim: info.name))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ChirpTheme.ink)
                    #if os(iOS)
                    HStack(spacing: 6) {
                        Text(info.size, format: .byteCount(style: .file, spellsOutZero: false))
                            .monospacedDigit().fixedSize()
                        if cacheCleared {
                            Text(verbatim: "·").accessibilityHidden(true)
                            Text("附件缓存已清理").fixedSize(horizontal: false, vertical: true)
                        } else if let state, state.phase == .waiting {
                            Text(verbatim: "·").accessibilityHidden(true)
                            MessageText(state.title).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .font(detailFont).foregroundStyle(ChirpTheme.secondary)
                    #else
                    Text(info.size, format: .byteCount(style: .file, spellsOutZero: false))
                        .font(detailFont.monospacedDigit())
                        .foregroundStyle(ChirpTheme.secondary)
                    #endif
                }
                Spacer(minLength: 0)
            }
            if let state {
                #if os(iOS)
                if state.busy, state.phase != .cancelling {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            transferStatus(state)
                            Spacer(minLength: 4)
                            Text(state.progress, format: .percent.precision(.fractionLength(0)))
                                .font(.footnote.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(ChirpTheme.link)
                        }
                        ProgressView(value: state.progress)
                            .tint(ChirpTheme.accent)
                    }
                } else if state.phase != .waiting {
                    transferStatus(state)
                }
                #else
                let paused = state.phase == .downloadPaused && !cacheCleared
                if paused || (state.busy && (state.phase == .downloading || state.phase == .uploading)) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            transferStatus(state)
                            Spacer(minLength: 4)
                            Text(Double(number) / 100, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit().font(.callout.weight(.semibold))
                                .foregroundStyle(paused ? ChirpTheme.secondary : ChirpTheme.link)
                        }
                        ProgressView(value: state.progress)
                            .progressViewStyle(MacTransferProgressStyle(paused: paused))
                    }
                } else if !cacheCleared {
                    transferStatus(state)
                }
                #endif
                if state.delivery != nil || (state.remoteState?.distributionEnded == false && state.expiresAt != nil) {
                    AttachmentDeliveryView(info: info, attachments: attachments, state: state)
                }
            }
            #if os(macOS)
            if cacheCleared {
                MessageText("本机的临时文件已清理").font(detailFont).foregroundStyle(ChirpTheme.secondary)
            }
            #endif
            AttachmentTransferActions(info: info, attachments: attachments)
            if canOpen {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { openButtons }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { openButtons }
                }
                .font(.callout.weight(.medium))
                #if os(macOS)
                .macAction(.secondary, compact: true)
                #else
                .phoneAction()
                #endif
                .tint(ChirpTheme.accent)
                if saving {
                    ProgressView("正在保存…").controlSize(.small)
                } else if saved {
                    Label("已保存到所选文件夹", systemImage: "checkmark.circle")
                        .font(detailFont).foregroundStyle(ChirpTheme.accent)
                } else {
                    #if os(macOS)
                    Text("另存后不受房间加密保护，离开后仍保留。")
                        .font(detailFont).foregroundStyle(ChirpTheme.secondary)
                    #else
                    Text("另存的文件不受房间加密保护，离开后仍会保留。")
                        .font(detailFont).foregroundStyle(ChirpTheme.secondary)
                    #endif
                }
                if let folderError { ChirpFailureNotice(folderError) { self.folderError = nil } }
            } else if attachments.available(info), state?.phase == .waiting, state?.outgoing != true {
                Button { Task { await attachments.download(info) } } label: {
                    #if os(iOS)
                    MessageLabel(state?.remoteState == .completed ? "下载附件" : "上传完成后下载", systemImage: "arrow.down")
                    #else
                    MessageLabel(state?.remoteState == .completed ? "下载附件" : "上传完成后下载",
                                 systemImage: state?.remoteState == .completed ? "arrow.down" : "clock.arrow.circlepath")
                        .attachmentActionLabel()
                    #endif
                }
                .font(.callout.weight(.medium))
                #if os(macOS)
                .macAction(.secondary, compact: true)
                #else
                .phoneAction()
                #endif
                .tint(ChirpTheme.accent)
            }
        }
        .padding(13)
        .frame(maxWidth: 310, alignment: .leading)
        #if os(macOS)
        .macPanel()
        #else
        .phonePanel(radius: 16)
        #endif
        .task(id: attachments.revision) {
            thumbnail = nil
            guard info.hasThumbnail else { return }
            let token = attachments.revision
            let image = await attachments.thumbnail(info)
            if !Task.isCancelled, attachments.revision == token, attachments.available(info) { thumbnail = image }
        }
        .onDisappear { thumbnail = nil }
        #if os(iOS)
        .preference(key: PhoneChatCover.self, value: showsExportFolder)
        #endif
        .fileImporter(isPresented: $showsExportFolder, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let directory):
                saving = true
                Task {
                    saved = await attachments.export(info, to: directory)
                    saving = false
                }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    folderError = .capture(error, fallback: .attachmentTransferFailed)
                }
            }
        }
        .privacySensitive()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("room-chat-attachment")
    }

    @ViewBuilder private var openButtons: some View {
        if info.isImage {
            Button { Task { await attachments.showPreview(info) } } label: {
                #if os(macOS)
                MessageLabel("预览", systemImage: "eye").attachmentActionLabel()
                #else
                MessageLabel("查看图片", systemImage: "arrow.up.left.and.arrow.down.right").attachmentActionLabel()
                #endif
            }
        }
        Button {
            saved = false
            folderError = nil
            Task { if await attachments.prepareExport(info) { showsExportFolder = true } }
        } label: {
            #if os(macOS)
            MessageLabel("另存到…", systemImage: "square.and.arrow.down").attachmentActionLabel()
            #else
            MessageLabel("保存到文件夹", systemImage: "square.and.arrow.down").attachmentActionLabel()
            #endif
        }
        .disabled(saving)
    }
}

private struct AttachmentDeliveryView: View {
    let info: AttachmentInfo
    @ObservedObject var attachments: RoomAttachmentController
    let state: AttachmentTransferState
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isEnabled) private var enabled
    @State private var expanded = false

    @ViewBuilder private func summary(_ delivery: AttachmentDelivery, total: Int) -> some View {
        MessageText("已确认 \(String(delivery.received))/\(String(total))")
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(ChirpTheme.link)
        MessageText("等待 \(String(delivery.pending)) · 跳过 \(String(delivery.skipped))")
            .foregroundStyle(ChirpTheme.secondary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.remoteState?.distributionEnded == false, let expires = state.expiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    let remaining = max(0, expires - Int64(time.date.timeIntervalSince1970))
                    MessageText(remaining > 0 ? "附件有效期还剩 \(Duration.seconds(remaining).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated).locale(locale)))" : "已到有效期，等待更新")
                }
            }
            if let delivery = state.delivery {
                let reading = expanded && enabled && scenePhase == .active && state.remoteState?.distributionEnded == true
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        #if os(macOS)
                        MessageText("已确认表示对方设备已核对并保存附件。离线或失去接收资格等情况计入跳过。")
                        #else
                        MessageText("确认表示接收端已校验并写入本机。离线或失去接收资格等情况会计入跳过。")
                        #endif
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } label: {
                    let total = delivery.received + delivery.pending + delivery.skipped
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { summary(delivery, total: total) }.fixedSize()
                        VStack(alignment: .leading, spacing: 4) { summary(delivery, total: total) }
                    }
                    #if os(macOS)
                    .frame(minHeight: 30)
                    #else
                    .frame(minHeight: 44)
                    #endif
                }
                #if os(macOS)
                .disclosureGroupStyle(MacFormDisclosureStyle())
                #endif
                .accessibilityIdentifier("attachment-delivery")
                .task(id: reading) {
                    if reading { await attachments.watchDelivery(info) }
                }
            }
        }
        #if os(macOS)
        .font(.callout.monospacedDigit())
        #else
        .font(.caption.monospacedDigit())
        #endif
        .foregroundStyle(ChirpTheme.secondary)
    }

}

struct AttachmentPreviewPresenter: View {
    @ObservedObject var attachments: RoomAttachmentController
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(item: $attachments.preview) { preview in
                AttachmentPreviewView(preview: preview, attachments: attachments).chirpSheet()
            }
    }
}

private struct AttachmentPreviewView: View {
    let preview: AttachmentPreview
    @ObservedObject var attachments: RoomAttachmentController
    @State private var selectingFolder = false
    @State private var saving = false
    @State private var saved = false
    @State private var folderError: ClientFailure?
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1

    private func bounded(_ scale: CGFloat) -> CGFloat { min(max(scale, 1), 6) }

    private var status: some View {
        VStack(spacing: 8) {
            if let folderError {
                ChirpFailureNotice(folderError) { self.folderError = nil }
            } else if saving {
                ProgressView("正在保存…")
            } else if saved {
                Label("已保存到所选文件夹", systemImage: "checkmark.circle")
            } else {
                #if os(macOS)
                Text("另存后不受房间加密保护，离开后仍保留。")
                #else
                Text("另存的文件不受房间加密保护，离开后仍会保留。")
                #endif
            }
        }
        #if os(macOS)
        .font(.callout).foregroundStyle(ChirpTheme.secondary)
        #else
        .font(.footnote).foregroundStyle(ChirpTheme.secondary)
        #endif
        .multilineTextAlignment(.center)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    private func chooseFolder() {
        saved = false
        folderError = nil
        saving = true
        Task {
            defer { saving = false }
            if await attachments.prepareExport(preview.info) {
                selectingFolder = true
            } else {
                folderError = attachments.error ?? ClientFailure(.attachmentTransferFailed)
            }
        }
    }

    private func save(_ result: Result<URL, any Error>) {
        switch result {
        case .success(let folder):
            saving = true
            Task {
                defer { saving = false }
                saved = await attachments.export(preview.info, to: folder)
                if !saved { folderError = attachments.error ?? ClientFailure(.attachmentTransferFailed) }
            }
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                folderError = .capture(error, fallback: .attachmentTransferFailed)
            }
        }
    }

    #if os(macOS)
    @ViewBuilder private var zoomControls: some View {
        Button { zoom = bounded(zoom / 2) } label: {
            Label("缩小", systemImage: "minus.magnifyingglass").labelStyle(.iconOnly).frame(width: 36, height: 36)
        }
        .buttonStyle(ChirpButtonStyle(shape: RoundedRectangle(cornerRadius: 10, style: .continuous), tone: .neutral))
        .keyboardShortcut("-", modifiers: .command)
        .disabled(zoom == 1).opacity(zoom == 1 ? 0.56 : 1).help("缩小")
        let scale = Text(bounded(zoom * magnification), format: .percent.precision(.fractionLength(0)))
        scale
            .monospacedDigit().foregroundStyle(ChirpTheme.secondary)
            .frame(minWidth: 44)
            .accessibilityLabel("相对窗口的缩放比例").accessibilityValue(scale)
        Button { zoom = bounded(zoom * 2) } label: {
            Label("放大", systemImage: "plus.magnifyingglass").labelStyle(.iconOnly).frame(width: 36, height: 36)
        }
        .buttonStyle(ChirpButtonStyle(shape: RoundedRectangle(cornerRadius: 10, style: .continuous), tone: .neutral))
        .keyboardShortcut("=", modifiers: .command)
        .disabled(zoom == 6).opacity(zoom == 6 ? 0.56 : 1).help("放大")
        Button("适合窗口") { zoom = 1 }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(zoom == 1).opacity(zoom == 1 ? 0.56 : 1).help("适合窗口")
    }

    private var done: some View {
        Button("完成") { dismiss() }.macAction(.primary).keyboardShortcut(.defaultAction)
    }
    #endif

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let scale = bounded(zoom * magnification)
                let image = preview.image.image
                let fit = min(proxy.size.width / CGFloat(image.width), proxy.size.height / CGFloat(image.height))
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: image, scale: 1).resizable()
                        .frame(width: CGFloat(image.width) * fit * scale, height: CGFloat(image.height) * fit * scale)
                        .accessibilityLabel(Text(verbatim: preview.info.name))
                        .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
                }
                .defaultScrollAnchor(.center)
                .simultaneousGesture(MagnifyGesture()
                    .updating($magnification) { value, state, _ in state = value.magnification }
                    .onEnded { zoom = bounded(zoom * $0.magnification) })
            }
            #if os(iOS)
            .navigationTitle(Text(verbatim: preview.info.name))
            .safeAreaInset(edge: .bottom, spacing: 0) { status }
            .background(Color.black.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder], onCompletion: save)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 2) {
                        Text(verbatim: preview.info.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(preview.info.size, format: .byteCount(style: .file))
                            .font(.caption.monospacedDigit()).foregroundStyle(ChirpTheme.secondary)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("保存到文件夹", systemImage: "square.and.arrow.down", action: chooseFolder)
                        .disabled(saving)
                        .accessibilityIdentifier("attachment-preview-save")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("缩小", systemImage: "minus.magnifyingglass") { zoom = bounded(zoom / 2) }
                        .disabled(zoom == 1).help("缩小")
                    Spacer()
                    let scale = Text(bounded(zoom * magnification), format: .percent.precision(.fractionLength(0)))
                    if zoom > 1 {
                        Button { zoom = 1 } label: {
                            HStack(spacing: 9) {
                                scale.monospacedDigit()
                                Text("适应屏幕")
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .accessibilityLabel("适应屏幕")
                        .accessibilityValue(scale)
                        .help("适应屏幕")
                    } else {
                        scale.font(.subheadline.weight(.medium).monospacedDigit())
                            .foregroundStyle(.primary)
                            .accessibilityLabel("相对窗口的缩放比例")
                            .accessibilityValue(scale)
                    }
                    Spacer()
                    Button("放大", systemImage: "plus.magnifyingglass") { zoom = bounded(zoom * 2) }
                        .disabled(zoom == 6).help("放大")
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            #else
            .background(ChirpTheme.roomDetailCanvas)
            .toolbar(removing: .title)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "photo").font(.title2).foregroundStyle(ChirpTheme.accent)
                        .accessibilityHidden(true)
                    Text(verbatim: preview.info.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(Text(verbatim: preview.info.name))
                    Spacer(minLength: 0)
                    Text(preview.info.size, format: .byteCount(style: .file))
                        .font(.callout.monospacedDigit()).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize()
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
                .background(ChirpTheme.raised)
                .overlay(alignment: .bottom) { Divider() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                status.background(ChirpTheme.roomDetailCanvas)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                HStack(spacing: 12) {
                    zoomControls
                    Spacer(minLength: 0)
                    Button("保存到文件夹", systemImage: "square.and.arrow.down", action: chooseFolder)
                        .keyboardShortcut("s", modifiers: .command)
                        .macAction(.secondary).disabled(saving)
                        .accessibilityIdentifier("attachment-preview-save")
                    done
                }
                .macSheetFooter()
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 736, minHeight: 426, idealHeight: 526)
        .presentationSizing(.fitted)
        .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder], onCompletion: save)
        .onExitCommand { dismiss() }
        .withPresentationPreferences()
        #else
        .preferredColorScheme(.dark)
        #endif
        .privacySensitive()
    }
}
