#if os(macOS)
import SwiftUI

/// Keep the transcript mounted at its final width while a chat session is active.
/// Using a single-pass `Layout` avoids `GeometryReader` invalidating `body` and
/// triggering a second layout pass on every frame when the left sidebar animates.
struct MacRoomChatLayout<RoomContent: View, ChatContent: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.roomNeedsVerification) private var needsVerification
    let isPresented: Bool
    var isMounted = true
    @ViewBuilder var room: RoomContent
    @ViewBuilder var chat: ChatContent

    var body: some View {
        let hidden = !isPresented
        MacRoomSplitLayout(isPresented: isPresented) {
            room
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .transaction(value: isPresented) {
                    // Lay out the room once, without interpolating grid columns
                    // or inheriting the chat panel's presentation animation.
                    $0.animation = nil
                    $0.disablesAnimations = true
                }

            if isMounted {
                chat
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(needsVerification ? ChirpTheme.roomVerificationCanvas : ChirpTheme.chatCanvas)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(ChirpTheme.border).frame(width: 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .visualEffect { content, proxy in
                        content.offset(x: hidden ? proxy.size.width : 0)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isPresented)
                    .disabled(!isPresented)
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
            }
        }
        // The room resizes before the panel slides in. Paint the exposed
        // space throughout the transition instead of revealing the host.
        .background(needsVerification ? ChirpTheme.roomVerificationCanvas : ChirpTheme.canvas)
        .clipped()
    }
}

private struct MacRoomSplitLayout: Layout {
    let isPresented: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let room = subviews.first else { return }
        let hasChat = subviews.count > 1
        let chatWidth = min(320, max(280, bounds.width - 380))
        let roomWidth = max(0, bounds.width - (isPresented && hasChat ? chatWidth : 0))

        room.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: roomWidth, height: bounds.height)
        )

        if hasChat {
            subviews[1].place(
                at: CGPoint(x: bounds.maxX - chatWidth, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: chatWidth, height: bounds.height)
            )
        }
    }
}
#endif
