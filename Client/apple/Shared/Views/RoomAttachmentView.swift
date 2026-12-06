import SwiftUI
import UniformTypeIdentifiers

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
            if remoteState == .delivered { "分发已结束，本地仍可用" }
            else if remoteState == .expired { "服务器副本已过期，本地仍可用" }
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
            if attachments.isSending {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    MessageText("正在准备或上传附件")
                    Spacer(minLength: 4)
                    Button { attachments.cancelPreparation() } label: { MessageText("取消").roomActionTarget() }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(ChirpTheme.surfaceSubtle.opacity(0.8), in: .rect(cornerRadius: 12, style: .continuous))
            }
            ForEach(attachments.unpublished) { info in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: info.name).font(.caption.weight(.medium)).foregroundStyle(ChirpTheme.ink).lineLimit(1)
                    AttachmentTransferActions(info: info, attachments: attachments)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ChirpTheme.surfaceSubtle.opacity(0.8), in: .rect(cornerRadius: 12, style: .continuous))
            }
            if attachments.states.values.contains(where: \.busy) {
                if attachments.networkPolicy == .paused { MessageText("语音优先：附件传输已暂停") }
                else if attachments.networkPolicy == .constrained { MessageText("语音优先：附件正在低速传输") }
            }
            if let error = attachments.error { FailureText(error).foregroundStyle(ChirpTheme.warning) }
        }
        .font(.caption).foregroundStyle(ChirpTheme.secondary)
    }
}

private struct AttachmentTransferActions: View {
    let info: AttachmentInfo
    @ObservedObject var attachments: RoomAttachmentController
    private var state: AttachmentTransferState? { attachments.states[info.id] }
    private var hasActions: Bool {
        attachments.canRetry(info) || attachments.canCancel(info) || (state?.outgoing != true && state?.busy == true)
    }
    var body: some View {
        if hasActions {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 6) { buttons }
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
        }
    }
    @ViewBuilder private var buttons: some View {
            if attachments.canRetry(info) {
                Button { attachments.retry(info) } label: {
                    MessageLabel(state?.outgoing == true ? "重试上传" : "继续下载", systemImage: "arrow.clockwise").roomActionTarget()
                }
            }
            if attachments.canCancel(info) {
                Button { attachments.cancelUpload(info) } label: {
                    MessageLabel(state?.phase == .cancelling ? "重试取消" : "取消上传", systemImage: "xmark").roomActionTarget()
                }
            }
            if state?.outgoing != true, state?.busy == true {
                Button { attachments.pauseDownload(info) } label: { MessageLabel("暂停下载", systemImage: "pause").roomActionTarget() }
            }
    }
}

struct RoomAttachmentRow: View {
    let info: AttachmentInfo
    @ObservedObject var attachments: RoomAttachmentController
    @State private var thumbnail: AttachmentImage?
    @State private var showsExportFolder = false
    private var state: AttachmentTransferState? { attachments.states[info.id] }
    private var number: Int { Int((state?.progress ?? 0) * 100) }
    private var canOpen: Bool {
        attachments.available(info) && state?.busy != true && state?.phase != .cancelling
            && state?.phase != .failed && state?.phase != .retryableFailure && state?.phase != .downloadPaused
            && (state?.cached == true || state?.remoteState == .completed)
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
                Button { Task { await attachments.showPreview(info) } } label: {
                    Image(decorative: thumbnail.image, scale: 1)
                        .resizable().scaledToFit().frame(maxWidth: 256, maxHeight: 184)
                        .clipShape(.rect(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(ChirpTheme.border.opacity(0.55), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if canOpen {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ChirpTheme.ink)
                                    .frame(width: 26, height: 26)
                                    .background(.ultraThinMaterial, in: .circle)
                                    .padding(8)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .buttonStyle(ChirpInteractiveCardStyle()).disabled(!canOpen)
                .messageAccessibilityLabel("查看图片")
            }
            HStack(spacing: 11) {
                Image(systemName: fileSymbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(ChirpTheme.accent)
                    .frame(width: 38, height: 38)
                    .background(ChirpTheme.accent.opacity(0.11), in: .rect(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: info.name)
                        .lineLimit(2)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ChirpTheme.ink)
                    Text(verbatim: ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ChirpTheme.secondary)
                }
                Spacer(minLength: 0)
            }
            if let state {
                let completedReady = state.phase == .completed && attachments.available(info)
                MessageText(state.title)
                    .font(.caption)
                    .foregroundStyle(state.failed ? ChirpTheme.warning : (completedReady ? ChirpTheme.accent : ChirpTheme.secondary))
                if state.busy, state.phase != .cancelling {
                    VStack(alignment: .leading, spacing: 5) {
                        ProgressView(value: state.progress)
                            .tint(ChirpTheme.accent)
                        MessageText(state.outgoing ? "本机上传 · \(number)%" : "传输中 · \(number)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(ChirpTheme.secondary)
                    }
                }
                if state.delivery != nil || (state.remoteState?.distributionEnded == false && state.expiresAt != nil && attachments.serverTime != nil) {
                    AttachmentDeliveryView(info: info, attachments: attachments, state: state)
                }
            }
            if !attachments.available(info), state?.phase != .cancelled, state?.phase != .expired {
                MessageText("附件缓存已清理").font(.caption).foregroundStyle(ChirpTheme.secondary)
            }
            AttachmentTransferActions(info: info, attachments: attachments)
            if canOpen {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { openButtons }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 6) { openButtons }
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(ChirpTheme.accent)
            } else if attachments.available(info), state?.phase == .waiting, state?.outgoing != true {
                Button { Task { _ = await attachments.prepareExport(info) } } label: {
                    MessageLabel("下载附件", systemImage: "arrow.down").roomActionTarget()
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(ChirpTheme.accent)
            }
        }
        .padding(13)
        .frame(minWidth: 196, maxWidth: 288, alignment: .leading)
        .background(ChirpTheme.surface, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ChirpTheme.border.opacity(0.78), lineWidth: 0.85)
                .allowsHitTesting(false)
        }
        .task(id: attachments.revision) {
            thumbnail = nil
            guard info.hasThumbnail else { return }
            let token = attachments.revision
            let image = await attachments.thumbnail(info)
            if !Task.isCancelled, attachments.revision == token, attachments.available(info) { thumbnail = image }
        }
        .onDisappear { thumbnail = nil }
        .fileImporter(isPresented: $showsExportFolder, allowedContentTypes: [.folder]) { result in
            if case let .success(directory) = result { Task { await attachments.export(info, to: directory) } }
        }
        .privacySensitive()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("room-chat-attachment")
    }

    @ViewBuilder private var openButtons: some View {
        if info.isImage {
            Button { Task { await attachments.showPreview(info) } } label: {
                MessageLabel("查看图片", systemImage: "arrow.up.left.and.arrow.down.right").roomActionTarget()
            }
        }
        Button {
            Task { if await attachments.prepareExport(info) { showsExportFolder = true } }
        } label: {
            MessageLabel("保存到文件夹", systemImage: "square.and.arrow.down").roomActionTarget()
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if state.remoteState?.distributionEnded == false, let expires = state.expiresAt, let clock = attachments.serverTime {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let remaining = clock.remaining(until: expires)
                    MessageText(remaining > 0 ? "附件有效期还剩 \(feedbackDuration(remaining, locale: locale))" : "已到有效期，等待更新")
                }
            }
            if let delivery = state.delivery {
                let reading = expanded && enabled && scenePhase == .active && state.remoteState?.distributionEnded == true
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        MessageText("确认表示接收端已校验并写入本机。离线或失去接收资格等情况会计入跳过。")
                        if state.remoteState?.distributionEnded == true {
                            MessageLabel(copyStatus, systemImage: "externaldrive")
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } label: {
                    MessageText("已确认 \(String(delivery.received)) · 等待 \(String(delivery.pending)) · 跳过 \(String(delivery.skipped))")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("attachment-delivery")
                .task(id: reading) {
                    if reading { await attachments.watchDelivery(info) }
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(ChirpTheme.secondary)
    }

    private var copyStatus: LocalizedMessage {
        switch state.serverCopy {
        case .cleanupPending: "服务端暂存目录待回收"
        case .removed: "检查时服务端暂存目录已移除"
        case .unknown, nil: "服务端回收状态暂时未知"
        }
    }
}

struct AttachmentPreviewPresenter: View {
    @ObservedObject var attachments: RoomAttachmentController
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .sheet(item: $attachments.preview) { preview in
                AttachmentPreviewView(preview: preview)
            }
    }
}

private struct AttachmentPreviewView: View {
    let preview: AttachmentPreview
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Image(decorative: preview.image.image, scale: 1).resizable().scaledToFit().padding()
                .navigationTitle(Text(verbatim: preview.info.name))
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .frame(minWidth: 300, minHeight: 300)
        .privacySensitive()
    }
}

#Preview("附件已清理") {
    RoomAttachmentRow(info: AttachmentInfo(version: 1, id: String(repeating: "a", count: 32), roomID: "friends",
        sender: "sample.login.entry", name: "weekend-plan.pdf", mimeType: "application/pdf", size: 2_048_000,
        digest: String(repeating: "0", count: 64), hasThumbnail: false),
        attachments: RoomAttachmentController(cache: AttachmentCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))))
        .padding()
}

#if DEBUG
struct AttachmentTransferReference: View {
    @StateObject private var attachments: RoomAttachmentController
    private let infos: [AttachmentInfo]
    @State private var draft = ""
    init() {
        let fixture = RoomAttachmentController.transferReference()
        _attachments = StateObject(wrappedValue: fixture.0); infos = fixture.1
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                MessageText("离线设计预览 · 示例数据").font(.headline)
                RoomChatMessageRow(message: ChatMessage(messageID: UUID(), sender: "sample.login.entry", senderName: "Sample",
                    text: "See you this weekend.", time: Date(), delivery: .failed), isOwn: true, canRestore: draft.isEmpty,
                    restore: { draft = "See you this weekend." })
                TextField("", text: $draft).textFieldStyle(.roundedBorder)
                    .messageAccessibilityLabel("消息草稿")
                ForEach(infos) { RoomAttachmentRow(info: $0, attachments: attachments) }
            }
            .padding(20).frame(maxWidth: 520, alignment: .leading)
        }
        .frame(minWidth: 300, minHeight: 500)
        .background(ChirpTheme.canvas)
    }
}
#Preview("附件状态") { AttachmentTransferReference() }
#endif
