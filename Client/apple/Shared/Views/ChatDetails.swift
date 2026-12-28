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

    #if os(macOS)
    @State private var showFullDraft = false
    #endif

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
        #if os(macOS)
        MacDetailSheet(title: current ? "核对房间成员" : "这次核对已失效，消息未发送。",
                       symbol: current ? "person.2" : "arrow.triangle.2.circlepath") {
            Section {
                Label(current ? "写草稿后房间成员有变动，请核对后再发送。" : "草稿或接收人已变化，请返回重新核对。",
                      systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(ChirpTheme.warning.foreground)
                    .font(.body.weight(.medium))
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(ChirpTheme.warning.background, in: .rect(cornerRadius: 12))
                    .containerValue(\.macFormRole, .plain)
            }
            if current {
                Section {
                    if call.recipients.isEmpty { Text("消息仅自己可见") }
                    ForEach(call.recipients) { member in
                        MacChatDeviceRow(identity: member.identity, fingerprint: member.identity.fingerprint) {
                            PlatformBadge(platform: member.platform)
                        }
                    }
                } header: {
                    HStack {
                        Text("消息接收人")
                        Spacer()
                        if !call.recipients.isEmpty {
                            MessageText("\(call.recipients.count) 台设备").monospacedDigit()
                                .font(.callout).foregroundStyle(ChirpTheme.secondary)
                        }
                    }
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    let long = review.text.count > 72 || review.text.lazy.filter(\.isNewline).prefix(4).count == 4
                    Text(verbatim: review.text).font(.system(size: 14)).lineSpacing(3)
                        .lineLimit(long && !showFullDraft ? 4 : nil)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if long {
                        Button(showFullDraft ? "收起全文" : "查看草稿全文",
                               systemImage: showFullDraft ? "chevron.up" : "chevron.down") {
                            showFullDraft.toggle()
                        }
                        .macAction(.link, compact: true)
                        .accessibilityIdentifier("chat-review-expand")
                    }
                }
            } header: {
                Text(current ? "即将发送的消息" : "核对时的草稿")
            }
        } actions: {
            if current {
                if showFullDraft || call.recipients.count > 1 {
                    HStack(spacing: 6) {
                        if call.recipients.isEmpty {
                            Text("消息仅自己可见")
                        } else if call.recipients.count == 1, let recipient = call.recipients.first,
                                  case let .friend(label, _, _) = recipient.identity {
                            Text("发送给")
                            Text(verbatim: label).fontWeight(.semibold).lineLimit(1)
                        } else {
                            MessageText("发送至 \(call.recipients.count) 台设备")
                        }
                    }
                    .foregroundStyle(ChirpTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                send
            } else {
                Button("返回聊天") { dismiss() }
                    .macAction(.primary).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("room-chat-return-to-draft")
            }
        }
        .privacySensitive()
        #else
        NavigationStack {
            List {
                Section {
                    let notice: LocalizedStringKey = current
                        ? "写草稿后房间成员有变动，请核对后再发送。"
                        : "这次核对已失效，消息未发送。"
                    Label(notice, systemImage: current ? "person.2.badge.gearshape" : "arrow.triangle.2.circlepath")
                        .foregroundStyle(ChirpTheme.warning.foreground)
                        .font(.subheadline.weight(.medium))
                        .listRowBackground(ChirpTheme.warning.background)
                    VStack(alignment: .leading, spacing: 6) {
                        if !current {
                            Text("核对时的草稿")
                                .font(.footnote.weight(.medium)).foregroundStyle(ChirpTheme.secondary)
                        }
                        Text(verbatim: review.text).textSelection(.enabled)
                            .font(.body).foregroundStyle(ChirpTheme.ink)
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    if !current {
                        Text("草稿或接收人已变化，请返回重新核对。")
                    } else if call.recipients.isEmpty {
                        Text("消息仅自己可见")
                    } else {
                        ForEach(call.recipients) { member in
                            PhoneRecipientRow(member: member)
                        }
                    }
                } header: {
                    HStack {
                        if current { Text("消息接收人") }
                        if current && !call.recipients.isEmpty {
                            Spacer()
                            MessageText("\(call.recipients.count) 台设备").monospacedDigit()
                        }
                    }
                }
            }
            .chirpForm().privacySensitive()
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
        }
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
        #if os(macOS)
        MacDetailSheet(title: "消息详情", symbol: "info.circle", width: 548) {
            Section {
                person(scope.author)
            } header: {
                HStack {
                    Text("发送设备")
                    Spacer()
                    Label {
                        Text(message.time, format: .dateTime.year().month().day().hour().minute().second())
                            .monospacedDigit()
                    } icon: { Image(systemName: "clock") }
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
                }
            }
            Section {
                if scope.recipients.isEmpty { Text("消息仅自己可见") }
                ForEach(scope.recipients) { person($0) }
            } header: {
                Text("当时的接收设备")
            } footer: {
                Text("这里保留消息收发时的成员和核验状态。接收名单不代表对方已读。")
            }
            if scope.author.identity.isPeer {
                Section {
                    playback
                } header: {
                    HStack(spacing: 8) {
                        Text("当前通话")
                        Text(verbatim: scope.author.identity.label ?? scope.author.fingerprint.prefix(6).hexString)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(ChirpTheme.secondary)
                    }
                }
            }
        } actions: {
            Button("完成") { dismiss() }.macAction(.primary).keyboardShortcut(.defaultAction)
        }
        .privacySensitive()
        #else
        NavigationStack {
            List {
                Section {
                    person(scope.author)
                    Label {
                        Text(message.time, format: .dateTime.year().month().day().hour().minute().second())
                            .monospacedDigit()
                    } icon: { Image(systemName: "clock") }
                    .font(.subheadline).foregroundStyle(ChirpTheme.secondary)
                    DeviceReference(title: "完整指纹", value: scope.author.fingerprint.hexString)
                } header: { Text("发送设备") }
                Section {
                    if scope.recipients.isEmpty { Text("消息仅自己可见") }
                    ForEach(scope.recipients) { person($0) }
                } header: { Text("当时的接收设备") } footer: {
                    Text("这里保留消息收发时的成员和核验状态。接收名单不代表对方已读。")
                        .foregroundStyle(ChirpTheme.secondary)
                }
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
            }
            .chirpForm().privacySensitive()
            .navigationTitle("消息详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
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
            if person.identity == .own && person.entry != scope.author.entry {
                DeviceReference(title: "完整指纹", value: person.fingerprint.hexString)
            }
            #else
            MacChatDeviceRow(identity: person.identity, fingerprint: person.fingerprint) { badges(person) }
            #endif
        }
    }
}
