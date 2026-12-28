import SwiftUI

#if os(iOS)
/// Show each device separately, even when two recipients use the same account.
struct PhoneRecipientRow: View {
    let member: CallMember

    var body: some View {
        HStack(spacing: 12) {
            IdentityAvatar(identity: member.identity, size: 42, showVerifiedBadge: true)
            RoomIdentityLabel(identity: member.identity)
                .frame(maxWidth: .infinity, alignment: .leading)
            PlatformBadge(platform: member.platform, compact: true, subtle: true)
        }
        .padding(.vertical, 3)
    }
}
#endif

/// The room can change again while the review is presented. Check both
/// the exact text and the roster again at the point of sealing.
struct ReviewDraftSheet: View {
    @ObservedObject var call: CallController
    let review: DraftReview
    @Environment(\.dismiss) private var dismiss

    private var current: Bool { review.matches(call.chat.draft, audience: call.chatAudience) }
    private var send: some View {
        Button("发送") {
            if call.sendChat(to: review.audience, review: review) { dismiss() }
        }
        .chirpPrimaryAction()
        .disabled(!current || !call.canSendChat)
        .accessibilityIdentifier("room-chat-confirm-recipients")
    }

    var body: some View {
        NavigationStack {
            List {
                #if os(macOS)
                MacPageHeading(title: "核对房间成员", symbol: "person.2").listRowSeparator(.hidden)
                #endif
                Section {
                    #if os(iOS)
                    let notice: LocalizedStringKey = current
                        ? "写草稿后房间成员有变动，请核对后再发送。"
                        : "这次核对已失效，消息未发送。"
                    Label(notice, systemImage: current ? "person.2.badge.gearshape" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                        .font(.subheadline.weight(.medium))
                        .listRowBackground(ChirpTheme.warning.background)
                    #else
                    Label("写草稿后房间成员有变动，请核对后再发送。", systemImage: "person.2.badge.gearshape")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                    #endif
                    #if os(iOS)
                    VStack(alignment: .leading, spacing: 6) {
                        if !current {
                            Text("核对时的草稿")
                                .font(.footnote.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                        }
                        Text(verbatim: review.text).textSelection(.enabled)
                            .font(.body).foregroundStyle(ChirpTheme.ink)
                    }
                    .padding(.vertical, 6)
                    #else
                    Text(verbatim: review.text).textSelection(.enabled)
                    #endif
                }
                Section {
                    if !current {
                        Text("草稿或接收人已变化，请返回重新核对。")
                    } else if call.recipients.isEmpty {
                        Text("消息仅自己可见")
                    } else {
                        ForEach(call.recipients) { member in
                            #if os(iOS)
                            PhoneRecipientRow(member: member)
                            #else
                            HStack {
                                PlatformBadge(platform: member.platform, compact: true)
                                RoomIdentityLabel(identity: member.identity)
                            }
                            #endif
                        }
                    }
                } header: {
                    HStack {
                        #if os(iOS)
                        if current { Text("消息接收人") }
                        if current && !call.recipients.isEmpty {
                            Spacer()
                            MessageText("\(call.recipients.count) 台设备").monospacedDigit()
                        }
                        #else
                        Text("消息接收人")
                        #endif
                    }
                }
            }
            .chirpForm().privacySensitive()
            #if os(macOS)
            .listStyle(.inset)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { dismiss() }
                    send
                }.macSheetFooter()
            }
            .frame(minWidth: 460, idealWidth: 500, minHeight: 360, idealHeight: 460)
            #else
            .navigationTitle("核对房间成员")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", role: .cancel) { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                if current {
                    send.phoneFooter()
                } else {
                    Button("返回聊天") { dismiss() }
                        .chirpPrimaryAction()
                        .accessibilityIdentifier("room-chat-return-to-draft")
                        .phoneFooter()
                }
            }
            #endif
        }
        #if os(iOS)
        .presentationDetents(review.text.count < 100 && call.recipients.count <= 2
                             ? [.height(current ? 492 : 408), .large] : [.large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

struct ChatDetails: View {
    @ObservedObject var call: CallController
    let message: ChatMessage
    let scope: ChatScope
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                #if os(macOS)
                MacPageHeading(title: "消息详情", symbol: "info.circle").listRowSeparator(.hidden)
                #endif
                Section {
                    #if os(iOS)
                    person(scope.author)
                    Label {
                        Text(message.time, format: .dateTime.year().month().day().hour().minute().second())
                            .monospacedDigit()
                    } icon: { Image(systemName: "clock") }
                    .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                    #else
                    Text(message.time, format: .dateTime.year().month().day().hour().minute().second())
                        .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    person(scope.author)
                    #endif
                    DeviceReference(title: "完整指纹", value: scope.author.fingerprint.hexString)
                    #if os(macOS)
                    if scope.author.identity.isPeer { playback }
                    #endif
                } header: { Text("发送设备") }
                Section {
                    if scope.recipients.isEmpty { Text("消息仅自己可见") }
                    ForEach(scope.recipients) { person($0) }
                } header: { Text("当时的接收设备") } footer: {
                    Text("这里保留消息收发时的成员和核验状态。接收名单不代表对方已读。")
                        #if os(iOS)
                        .foregroundStyle(ChirpTheme.secondary)
                        #endif
                }
                #if os(iOS)
                if scope.author.identity.isPeer {
                    Section {
                        playback
                    } header: {
                        HStack(spacing: 6) {
                            Text("当前通话")
                            Text(verbatim: scope.author.identity.label ?? scope.author.fingerprint.prefix(6).hexString)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .textCase(nil).foregroundStyle(ChirpTheme.secondary)
                    }
                }
                #endif
            }
            .chirpForm().privacySensitive()
            #if os(macOS)
            .listStyle(.inset)
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }.macSheetFooter()
            }
            .frame(minWidth: 470, idealWidth: 520, minHeight: 390, idealHeight: 540)
            #else
            .navigationTitle("消息详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            #endif
        }
        #if os(iOS)
        .presentationDetents(scope.author.identity == .own && scope.recipients.count <= 1 ? [.height(690), .large] : [.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    @ViewBuilder private var playback: some View {
        if let member = call.currentAuthor(of: message) {
            MemberPlaybackPanel(call: call, entryID: member.id)
        } else {
            Text("发送这条消息的设备已离开或暂时无法确认。")
                .font(.footnote).foregroundStyle(ChirpTheme.secondary)
        }
    }

    private func badges(_ person: ChatParticipant) -> some View {
        HStack(spacing: 6) {
            PlatformBadge(platform: person.platform)
            switch person.identity {
            case .friend:
                ChirpStatusPill("已核验", symbol: "checkmark.shield.fill", tone: ChirpTheme.success)
            case .guest where !person.identity.isNewDevice:
                ChirpStatusPill("未核验", symbol: "exclamationmark.shield", tone: ChirpTheme.warning)
            default: EmptyView()
            }
        }
    }

    private func person(_ person: ChatParticipant) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            #if os(iOS)
            HStack(spacing: 13) {
                IdentityAvatar(identity: person.identity, size: 48)
                VStack(alignment: .leading, spacing: 6) {
                    RoomIdentityLabel(identity: person.identity).font(.headline)
                    badges(person)
                }
            }
            .padding(.vertical, 6)
            #else
            badges(person)
            RoomIdentityLabel(identity: person.identity)
            #endif
            if person.identity == .own && person.entry != scope.author.entry {
                DeviceReference(title: "完整指纹", value: person.fingerprint.hexString)
            }
        }
    }
}
