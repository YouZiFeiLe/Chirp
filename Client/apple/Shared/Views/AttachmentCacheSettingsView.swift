import SwiftUI

struct AttachmentCacheSettingsView: View {
    private let cache: AttachmentCache
    init(cache: AttachmentCache = .shared) { self.cache = cache }
    @State private var bytes: Int64?
    @State private var reservation: AttachmentCache.Reservation?
    @State private var busy = false
    @State private var confirmingClear = false
    @State private var didClear = false
    @State private var error: ClientFailure?

    #if os(macOS)
    @State private var refreshing = false
    @State private var hasActiveCache = false

    private var canClear: Bool {
        hasActiveCache || reservation != nil || (bytes ?? 0) > 0 || error != nil
    }
    #endif

    var body: some View {
        ChirpForm {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        GullArtwork(pose: .folder, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            #if os(macOS)
                            Text("本机所有房间的实际占用").font(.body.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                            #else
                            Text("附件缓存占用")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ChirpTheme.secondary)
                            #endif
                            if let bytes {
                                Text(bytes, format: .byteCount(style: .binary, spellsOutZero: false))
                                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                    .monospacedDigit()
                                    .foregroundStyle(ChirpTheme.ink)
                            } else {
                                ProgressView()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    if let reservation {
                        let capacity = RoomChat.maxMessages
                        let fraction = Double(reservation.bytes) / Double(AttachmentLease.maxBytes)
                        Divider()
                        VStack(alignment: .leading, spacing: 9) {
                            LabeledContent("本房间已预留") {
                                Text("\(reservation.bytes, format: .byteCount(style: .binary, spellsOutZero: false)) / \(AttachmentLease.maxBytes, format: .byteCount(style: .binary))")
                                    .foregroundStyle(ChirpTheme.ink)
                            }
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                            #if os(macOS)
                            if fraction == 0 {
                                Capsule().fill(ChirpTheme.separator).frame(height: 4)
                            } else {
                                ProgressView(value: fraction)
                                    .tint(fraction >= 0.85 ? ChirpTheme.warning.foreground : ChirpTheme.accent)
                            }
                            #else
                            ProgressView(value: fraction)
                                .tint(fraction >= 0.85 ? ChirpTheme.warning.foreground : ChirpTheme.accent)
                            #endif
                            MessageText("已预留 \(reservation.count) / \(capacity) 份附件。待下载的文件按完整大小预留空间。")
                                .font(.footnote).lineSpacing(2)
                                .foregroundStyle(ChirpTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            } footer: {
                MessageText("离开房间时会清空缓存。如果应用意外退出，缓存会在下次打开时清空。")
                    .font(.subheadline).lineSpacing(2)
                    .foregroundStyle(ChirpTheme.secondary)
            }
            Section {
                #if os(macOS)
                if canClear || busy {
                    HStack(spacing: 20) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("清空本机所有房间的附件缓存").font(.headline)
                            Text("传输会停止，聊天中的附件将无法打开。另存的文件会保留。")
                                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button(role: .destructive) { confirmingClear = true } label: {
                            MessageLabel(busy ? "正在清理附件" : "清空缓存", systemImage: "trash")
                        }
                        .macAction(.quietDanger)
                        .disabled(busy || refreshing || bytes == nil)
                        .accessibilityIdentifier("clear-attachment-cache")
                    }
                    .padding(.vertical, 4)
                } else if bytes != nil && !didClear {
                    Label("暂无需要清理的附件", systemImage: "checkmark.circle")
                        .foregroundStyle(ChirpTheme.secondary)
                }
                #else
                let warning = Label("清理会停止传输，当前聊天中的附件将无法再打开。另存的文件会保留。", systemImage: "info.circle")
                    .foregroundStyle(ChirpTheme.secondary).fixedSize(horizontal: false, vertical: true)
                if reservation != nil || (bytes ?? 0) > 0 {
                    warning.font(.callout).lineSpacing(2).padding(.vertical, 6)
                }
                Button(role: .destructive) { confirmingClear = true } label: {
                    MessageLabel("清空全部附件缓存", systemImage: "trash")
                        .phoneDestructiveLabel()
                }
                .disabled(busy || bytes == nil)
                .accessibilityIdentifier("clear-attachment-cache")
                .chirpConfirmation("清空所有房间的附件缓存？", isPresented: $confirmingClear) {
                    Button("清空全部附件缓存", role: .destructive, action: clear)
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("这会取消传输，当前聊天中的附件也将无法打开。语音、文字消息和另存的文件会保留。")
                }
                if busy { ProgressView("正在清理附件") }
                #endif
                if didClear {
                    MessageLabel("附件缓存已清空", systemImage: "checkmark.circle").foregroundStyle(ChirpTheme.success.foreground)
                        .accessibilityIdentifier("attachment-cache-cleared")
                }
                if let error { ChirpFailureNotice(error) }
            }
        }
        .messageNavigationTitle("附件缓存")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { if !busy { await measure() } }
        #else
        .toolbar {
            MacRefreshItem(busy: refreshing || busy || bytes == nil) {
                refreshing = true
                didClear = false
                Task {
                    await measure()
                    refreshing = false
                }
            }
        }
        .sheet(isPresented: $confirmingClear) {
            MacDecisionSheet(title: "清空所有房间的附件缓存？", symbol: "trash", tone: ChirpTheme.warning) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("所有房间的附件传输会停止，聊天中的附件将无法再打开。")
                    Text("通话、文字消息和另存的文件会保留。").foregroundStyle(ChirpTheme.secondary)
                }
                .lineSpacing(3)
            } action: {
                Button("清空全部附件缓存", role: .destructive) {
                    confirmingClear = false
                    clear()
                }
                .macAction(.danger).disabled(busy)
            }
        }
        #endif
        .task {
            ClientLog.shared.record(.navigation, "attachmentCache")
            await measure()
        }
    }

    private func measure() async {
        #if os(iOS)
        let snapshot = await Task.detached(priority: .utility) { [cache] in
            (cache.size(), cache.singleRoomReservation)
        }.value
        bytes = snapshot.0
        reservation = snapshot.1
        #else
        let snapshot = await Task.detached(priority: .utility) { [cache] in
            (cache.size(), cache.singleRoomReservation, cache.needsClearAction)
        }.value
        bytes = snapshot.0
        reservation = snapshot.1
        hasActiveCache = snapshot.2
        #endif
    }

    private func clear() {
        // Even an empty disk cache can have transfers in progress.
        guard !busy else { return }
        busy = true
        didClear = false
        error = nil
        Task {
            do {
                try await Task.detached(priority: .utility) { [cache] in try cache.clearAll() }.value
                ClientLog.shared.record(.settings, "clearAttachmentCache", outcome: .succeeded)
                didClear = true
            } catch {
                ClientLog.shared.record(.settings, "clearAttachmentCache", outcome: .failed, failure: ClientFailure(.attachmentCacheFailed))
                self.error = ClientFailure(.attachmentCacheFailed)
            }
            // Leases are revoked even when deleting a file fails.
            NotificationCenter.default.post(name: AttachmentCache.didClear, object: nil)
            await measure()
            busy = false
        }
    }
}

#Preview("附件缓存") {
    NavigationStack {
        AttachmentCacheSettingsView(cache: AttachmentCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    }
}
