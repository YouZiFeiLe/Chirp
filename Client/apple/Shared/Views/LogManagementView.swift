import SwiftUI
import UniformTypeIdentifiers

private struct ChirpLogExport: Transferable {
    static let contentType = UTType(exportedAs: "cn.youzifeile.chirp.log", conformingTo: .data)
    let data: Data
    let filename = ClientLog.exportFilename()

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: contentType) { $0.data }
    }
}

struct LogManagementView: View {
    var body: some View {
        ChirpForm {
            LogManagementSections()
        }
        .messageNavigationTitle("日志管理")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { ClientLog.shared.record(.navigation, "logSettings") }
    }
}

struct LogManagementSections: View {
    @AppStorage(ClientLog.preference) private var enabled = false
    @State private var busy = false
    @State private var confirmingClear = false
    @State private var exporting = false
    @State private var document: ChirpLogExport?
    @State private var status: (text: LocalizedMessage, failed: Bool)?

    var body: some View {
        Group {
            Section {
                Toggle(isOn: Binding(get: { enabled }, set: { value in
                    status = nil
                    ClientLog.shared.setEnabled(value)
                })) {
                    #if os(macOS)
                    HStack(spacing: 14) {
                        SettingsArt(pose: .journal, tint: ChirpTheme.hero)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("记录客户端日志").font(.headline).foregroundStyle(ChirpTheme.ink)
                            Text("在本机保留所有账号最近 24 小时的操作和通话性能记录。")
                            Text("日志不包含账号标识、消息、音频和密钥。")
                        }
                        .font(.callout).lineSpacing(2).foregroundStyle(ChirpTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                    }
                    .padding(.vertical, 5)
                    #else
                    MessageLabel("记录客户端日志", systemImage: "doc.text")
                        .labelStyle(PhoneSectionIcon(colors: ChirpTheme.teal, artwork: .journal))
                    #endif
                }
                .accessibilityIdentifier("log-recording")
                #if os(iOS)
                VStack(alignment: .leading, spacing: 10) {
                    Label("在本机保留所有账号最近 24 小时的操作和通话性能记录。", systemImage: "clock")
                    Label("日志不包含账号标识、消息、音频和密钥。", systemImage: "lock.shield")
                }
                .font(.subheadline).lineSpacing(2)
                .foregroundStyle(ChirpTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                #endif
            } footer: {
            }
            Section {
                actions
                #if os(iOS)
                if busy { ProgressView("正在处理，请稍候…") }
                if let status {
                    MessageLabel(status.text, systemImage: status.failed ? "exclamationmark.circle" : "checkmark.circle")
                        .foregroundStyle(status.failed ? ChirpTheme.danger.foreground : ChirpTheme.success.foreground)
                        .accessibilityIdentifier("log-status")
                }
                #endif
            } footer: {
            }
            .fileExporter(isPresented: $exporting, item: document, contentTypes: [ChirpLogExport.contentType],
                          defaultFilename: document?.filename, onCompletion: finishExport) {
                document = nil
                ClientLog.shared.record(.settings, "exportLogs", outcome: .cancelled)
            }
        }
        .disabled(busy)
    }

    #if os(macOS)
    // Turning recording back on clears the status and can immediately create entries.
    // With recording off, only disable actions once the store has confirmed it is empty.
    private var knownEmpty: Bool {
        !enabled && (status?.text == "暂无可导出的日志" || status?.text == "本机日志已清除")
    }

    private var exportFailed: Bool { status?.text == "日志导出失败，请重试。" }

    @ViewBuilder private func feedback(forClear: Bool) -> some View {
        if let status, forClear == (status.text == "本机日志已清除" || status.text == "日志清除失败，请重试。") {
            let empty = status.text == "暂无可导出的日志"
            MessageLabel(status.text, systemImage: empty ? "info.circle" : status.failed ? "exclamationmark.circle" : "checkmark.circle")
                .font(.body.weight(.medium))
                .foregroundStyle(empty ? ChirpTheme.ink : status.failed ? ChirpTheme.danger.foreground : ChirpTheme.success.foreground)
                .accessibilityIdentifier("log-status")
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                feedback(forClear: false)
                if status?.text == "暂无可导出的日志" {
                    if enabled {
                        Text("再试一次刚才的操作，然后导出日志。")
                    } else {
                        Text("如需排查问题，请开启记录，重现问题后再导出。")
                    }
                } else if !exportFailed {
                    Text("导出的 .chirplog 文件可手动发送给支持人员。")
                }
            }
            Spacer(minLength: 0)
            Button(exportFailed ? "重新导出" : "导出日志",
                   systemImage: exportFailed ? "arrow.clockwise" : "square.and.arrow.up", action: prepareExport)
                .macAction(.secondary)
                .disabled(knownEmpty)
                .accessibilityIdentifier("export-client-log")
        }
        .font(.callout).foregroundStyle(ChirpTheme.secondary)
        .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                feedback(forClear: true)
                Text("删除本机所有账号的日志，已导出的文件会保留。")
            }
            .font(.callout).foregroundStyle(ChirpTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("清除日志", systemImage: "trash", role: .destructive) { confirmingClear = true }
                .macAction(.quietDanger)
                .disabled(knownEmpty)
                .accessibilityIdentifier("clear-client-log")
        }
        .sheet(isPresented: $confirmingClear) {
            MacDecisionSheet(title: "清除本机记录的全部日志？", symbol: "trash", tone: ChirpTheme.warning) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("本机所有账号的日志都会被删除。")
                    Text("已导出的文件会保留。").foregroundStyle(ChirpTheme.secondary)
                }
                .lineSpacing(3)
            } action: {
                Button("清除日志", role: .destructive) {
                    confirmingClear = false
                    clear()
                }
                .macAction(.danger)
            }
        }
    }
    #else
    @ViewBuilder private var actions: some View {
        Button(action: prepareExport) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("导出日志").fontWeight(.medium)
                    Text("导出的 .chirplog 文件可手动发送给支持人员。")
                        .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 4)
            } icon: { Image(systemName: "square.and.arrow.up") }
            .labelStyle(PhoneSectionIcon(text: ChirpTheme.link))
        }
            .controlSize(.large)
            .accessibilityIdentifier("export-client-log")
        Button(role: .destructive) { confirmingClear = true } label: {
            MessageLabel("清除日志", systemImage: "trash")
                .phoneDestructiveLabel()
        }
        .accessibilityIdentifier("clear-client-log")
        .chirpConfirmation("清除本机记录的全部日志？", isPresented: $confirmingClear) {
            Button("清除日志", role: .destructive, action: clear)
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机所有账号的日志都会被删除，已导出的文件会保留。")
        }
    }
    #endif

    private func finishExport(_ result: Result<URL, Error>) {
        document = nil
        switch result {
        case .success:
            ClientLog.shared.record(.settings, "exportLogs", outcome: .succeeded)
            status = ("日志已导出", false)
        case .failure:
            ClientLog.shared.record(.settings, "exportLogs", outcome: .failed)
            status = ("日志导出失败，请重试。", true)
        }
    }

    private func prepareExport() {
        busy = true; status = nil
        Task {
            defer { busy = false }
            do {
                document = ChirpLogExport(data: try await ClientLog.shared.export())
                exporting = true
            } catch ChirpLogError.empty { status = ("暂无可导出的日志", true) }
            catch { status = ("日志导出失败，请重试。", true) }
        }
    }

    private func clear() {
        busy = true; status = nil
        Task {
            defer { busy = false }
            do { try await ClientLog.shared.clear(); document = nil; status = ("本机日志已清除", false) }
            catch { status = ("日志清除失败，请重试。", true) }
        }
    }
}
