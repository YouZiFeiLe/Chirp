import ChirpMLS
import Foundation
import Testing
#if SWIFT_PACKAGE
@testable import ChirpCore
#else
@testable import Chirp

@MainActor
func chatTranscriptForTesting(_ messages: [ChatMessage], unreadCount: Int = 0,
                              markRead: @escaping (String) -> Void = { _ in }) -> RoomChatTranscript {
    RoomChatTranscript(messages: messages, localIdentity: "me", attachments: .init(), draftIsEmpty: true,
                       unreadCount: unreadCount, markRead: markRead, restore: { _ in }, inspect: { _ in })
}

struct ChatBubbleTests {
    private let time = Date(timeIntervalSince1970: 1000)

    private func incoming(_ text: String) -> ChatMessage {
        ChatMessage(messageID: UUID(), sender: "peer", identity: .friend(label: "Lin", fingerprint: Data(count: 48), account: Data(count: 32)),
                    text: text, time: time, delivery: .received)
    }

    @Test func consecutiveBubblesUpdateBothEndsForEachSender() {
        func outgoing(_ text: String) -> ChatMessage {
            ChatMessage(messageID: UUID(), sender: "me", identity: .own, text: text, time: time, delivery: .sent)
        }
        let messages = [outgoing("1"), outgoing("2"), outgoing("3"), incoming("4"), incoming("5"), outgoing("6")]
        let positions = messages.indices.map { ChatBubblePosition(in: messages, at: $0) }
        #expect(positions.map(\.startsGroup) == [true, false, false, true, false, true])
        #expect(positions.map(\.joinsPrevious) == [false, true, true, false, true, false])
        #expect(positions.map(\.joinsNext) == [true, true, false, true, false, false])
        #expect(ChatBubblePosition(in: [messages[0]], at: 0) != positions[0])

        var sending = outgoing("…")
        sending.delivery = .sending
        #expect(ChatBubblePosition(in: [messages[0], sending], at: 1).joinsPrevious)
        sending.delivery = .failed
        let failed = [messages[0], sending, messages[1]]
        #expect(!ChatBubblePosition(in: failed, at: 0).joinsNext)
        #expect(!ChatBubblePosition(in: failed, at: 2).joinsPrevious)
    }

    @Test func chatGroupsRespectTimeAndCapturedIdentities() {
        let first = incoming("Hello")
        let id = Data(count: 32), fingerprint = Data(count: 48)
        let guest = RoomIdentity.guest(name: "Lin", fingerprint: fingerprint, account: id, newDevice: false)
        func next(after seconds: TimeInterval, identity: RoomIdentity? = nil) -> ChatMessage {
            ChatMessage(messageID: UUID(), sender: first.sender, identity: identity ?? first.identity,
                        text: "Next", time: first.time.addingTimeInterval(seconds), delivery: .received)
        }
        func joins(_ a: ChatMessage, _ b: ChatMessage) -> Bool {
            ChatBubblePosition(in: [a, b], at: 1).joinsPrevious
        }
        #expect(joins(first, next(after: 119)))
        #expect(!joins(first, next(after: 120)))
        #expect(!joins(first, next(after: -1)))
        #expect(!joins(first, next(after: 1, identity: guest)))
        #expect(joins(next(after: 1, identity: guest), next(after: 2, identity: guest)))

        let author = ChatParticipant(entry: id, account: id, device: id, identity: first.identity,
                                     fingerprint: fingerprint, platform: "ios")
        let audience = RoomAudience(sid: id, session: id, members: [])
        var a = first, b = next(after: 1)
        a.scope = ChatScope(audience: audience, author: author, recipients: [])
        b.scope = a.scope
        #expect(joins(a, b))
        var file = b
        file.attachment = AttachmentInfo(audience: audience, id: String(repeating: "1", count: 32),
                                         roomID: "room", sender: b.sender, name: "map.pdf", mimeType: "application/pdf",
                                         size: 100, digest: String(repeating: "0", count: 96), hasThumbnail: false)
        #expect(!ChatBubblePosition(in: [a, file], at: 1).startsGroup)
        #expect(!joins(a, file) && !joins(file, b))
        let other = RoomAudience(sid: id, session: Data(repeating: 1, count: 32), members: [])
        b.scope = ChatScope(audience: other, author: author, recipients: [])
        #expect(!joins(a, b))
    }
}
#endif

@Test func chatLimitsUseUTF8AndRejectControls() {
    #expect(RoomChat.validText(String(repeating: "🌲", count: 1024)))
    #expect(!RoomChat.validText(String(repeating: "🌲", count: 1024) + "a"))
    #expect(!RoomChat.validText("  \t\n"))
    #expect(!RoomChat.validText("a\u{0}b"))
    #expect(RoomChat.validText("a\tb\nc"))
}

@Test func rejectedPasteCannotSendAnOlderDraftByAccident() {
    let entry = RoomAdmission(roomID: "room", entry: Data(count: 32))
    var chat = RoomChat()
    chat.begin(entry)
    chat.isReady = true
    chat.setDraft("first", entryID: entry.entryID)
    chat.setDraft(String(repeating: "🌲", count: 1025), entryID: entry.entryID)
    #expect(chat.draft == "first")
    #expect(!chat.canSend)
    chat.setDraft("revised", entryID: entry.entryID)
    #expect(chat.canSend)
}

@Test func chatIsBoundToAdmissionAndClearsAllHistoryOnExit() throws {
    let entry = RoomAdmission(roomID: "room", entry: Data(count: 32))
    var chat = RoomChat()
    chat.begin(entry)
    chat.isReady = true
    chat.setDraft("old", entryID: "other")
    #expect(!chat.canSend)
    chat.setDraft("hello", entryID: entry.entryID)
    #expect(chat.canSend)
    for i in 0...RoomChat.maxMessages {
        try chat.receive(sender: String(repeating: "b", count: 64), identity: .friend(label: "peer", fingerprint: Data(count: 48), account: Data(count: 32)), text: String(i), attachment: nil)
    }
    #expect(chat.messages.count == RoomChat.maxMessages)
    #expect(chat.messages.first?.text == "1")
    #expect(chat.messages.last?.text == String(RoomChat.maxMessages))
    #expect(chat.unreadCount == RoomChat.maxMessages)
    chat.end()
    #expect(chat.unreadCount == 0)
    #expect(chat.admission == nil && chat.messages.isEmpty && chat.draft.isEmpty && !chat.isReady)
}

@Test func onlySeeingTheLatestMessageClearsThisAdmissionsUnreadCount() throws {
    var chat = RoomChat()
    let entry = RoomAdmission(roomID: "room", entry: Data(count: 32))
    let peer = RoomIdentity.friend(label: "peer", fingerprint: Data(count: 48), account: Data(count: 32))
    let sender = String(repeating: "b", count: 64)
    chat.begin(entry)
    try chat.receive(sender: sender, identity: peer, text: "first", attachment: nil)
    let first = try #require(chat.messages.last?.id)
    try chat.receive(sender: sender, identity: peer, text: "second", attachment: nil)
    chat.markRead(through: first)
    #expect(chat.unreadCount == 2)
    let latest = try #require(chat.messages.last?.id)
    chat.markRead(through: latest)
    #expect(chat.unreadCount == 0)

    for _ in 0..<(RoomChat.maxMessages - 1) {
        try chat.receive(sender: sender, identity: peer, text: "next", attachment: nil)
    }
    #expect(chat.unreadCount == RoomChat.maxMessages - 1)
    chat.begin(entry)
    try chat.receive(sender: sender, identity: peer, text: "new admission", attachment: nil)
    chat.markRead(through: latest)
    #expect(chat.unreadCount == 1)
}

@Test func microphoneCanAlwaysBeMutedDuringVerificationButCannotBeOpened() {
    for connected in [false, true] {
        for interrupted in [false, true] {
            for changingPreset in [false, true] {
                func action(muted: Bool, changing: Bool = false) -> MicrophoneAction? {
                    .available(isMuted: muted, connected: connected, interrupted: interrupted,
                               changingPreset: changingPreset, changingMicrophone: changing)
                }
                #expect(action(muted: false) == .mute)
                #expect(action(muted: true) == (connected && !interrupted && !changingPreset ? .unmute : nil))
                #expect(action(muted: true, changing: true) == nil)
                #expect(action(muted: false, changing: true) == .mute)
            }
        }
    }
}
