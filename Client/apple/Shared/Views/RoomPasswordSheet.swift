import SwiftUI

extension EnvironmentValues {
    @Entry var passwordRoom: Binding<RoomOverview?> = .constant(nil)
}

// Keep the request alive when the password sheet closes or the user leaves the room page.
struct RoomJoinPresentation: ViewModifier {
    @Environment(\.locale) private var locale
    @ObservedObject var call: CallController
    @State private var passwordRoom: RoomOverview?
    @State private var passwordError: ClientFailure?
    @State private var submission: Task<Void, Never>?
    @State private var confirmation: NormalJoinConfirmation?

    func body(content: Content) -> some View {
        content
            .environment(\.passwordRoom, $passwordRoom)
            .sheet(item: $passwordRoom, onDismiss: passwordSheetClosed) { room in
                RoomPasswordSheet(call: call, room: room, isSubmitting: submission != nil, errorMessage: $passwordError) {
                    submit(room, password: $0)
                } cancel: {
                    submission?.cancel()
                    passwordRoom = nil
                }
                .environment(\.locale, locale)
            }
            .onChange(of: call.normalJoinConfirmation, initial: true) { _, request in
                // Let the password sheet finish dismissing before presenting the confirmation.
                if request != nil && passwordRoom != nil { passwordRoom = nil }
                else { confirmation = request }
            }
            .onChange(of: confirmation) { previous, current in
                // Swiping the sheet away cancels only a request that is still waiting.
                if let previous, current == nil { call.resolveNormalJoin(previous, join: false) }
            }
            .sheet(item: $confirmation) { request in
                NormalJoinSheet(call: call, request: request)
                    .environment(\.locale, locale)
            }
    }

    private func passwordSheetClosed() {
        passwordError = nil
        confirmation = call.normalJoinConfirmation
    }

    private func submit(_ room: RoomOverview, password: String?) {
        guard submission == nil, !call.maintenanceActive else { return }
        passwordError = nil
        submission = Task {
            defer { submission = nil }
            do {
                try await call.startJoin(room: room, password: password)
                passwordRoom = nil
            } catch is CancellationError {
                passwordRoom = nil
            } catch {
                if passwordRoom != nil {
                    let failure = ClientFailure.capture(error)
                    if failure.code != ClientErrorCode.maintenanceActive.rawValue { passwordError = failure }
                } else if (error as? APIError)?.needsRoomPassword == true {
                    passwordRoom = room
                } else {
                    call.reportJoinError(error)
                }
            }
        }
    }
}

private struct RoomPasswordSheet: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var call: CallController
    let room: RoomOverview
    let isSubmitting: Bool
    @Binding var errorMessage: ClientFailure?
    let join: (String?) -> Void
    let cancel: () -> Void
    @State private var password = ""
    @FocusState private var focused: Bool

    var body: some View {
        #if os(iOS)
        let formHeight: CGFloat = isSubmitting ? 480 : (call.hasSession || errorMessage != nil || call.maintenanceActive ? 348 : 284)
        #endif
        VStack(spacing: 0) {
            #if os(macOS)
            form().padding(24)
            Divider()
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("取消", action: cancel)
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                joinButton.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24).padding(.vertical, 14)
            #else
            GeometryReader { sheet in
                let compact = sheet.size.height < 250
                ScrollView {
                    VStack(spacing: compact ? 10 : 24) {
                        form(compact: compact)
                        joinButton.controlSize(compact ? .regular : .large)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, compact ? 10 : 24)
                    .padding(.bottom, compact ? 8 : 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
            #endif
        }
        .background(ChirpTheme.canvas)
        .tint(ChirpTheme.accent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        #if os(macOS)
        .frame(width: 420)
        .presentationSizing(.fitted)
        #else
        .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.height(formHeight), .large])
        .presentationDragIndicator(.visible)
        #endif
        .interactiveDismissDisabled(isSubmitting)
        .logScreen("roomPassword")
        .task { focused = true }
        .onChange(of: errorMessage) { _, error in if error != nil { focused = true } }
        .onDisappear { password = "" }
    }

    private func form(compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 20) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "lock.fill")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(ChirpTheme.accent)
                    .frame(width: compact ? 40 : 50, height: compact ? 40 : 50)
                    .background(ChirpTheme.hero, in: .rect(cornerRadius: 16))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    MessageText("密码房间").font(.caption.weight(.semibold)).foregroundStyle(ChirpTheme.accent)
                    Text(room.localizedDisplayName(in: locale))
                        .font(.system(.title2, design: .rounded, weight: .semibold))
                        .foregroundStyle(ChirpTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(iOS)
                Button(action: cancel) {
                    MessageLabel("取消", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(ChirpTheme.secondary)
                .accessibilityIdentifier("cancel-room-password")
                #endif
            }
            if call.hasSession {
                MessageText("输入密码即可加入。验证通过前，你会留在当前通话中。")
                    .font(.callout).foregroundStyle(ChirpTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 8) {
                MessageText("房间密码").font(.subheadline.weight(.medium)).foregroundStyle(ChirpTheme.ink)
                    .accessibilityHidden(true)
                SecureField("房间密码", text: $password, prompt: Text("输入密码"))
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(ChirpTheme.ink)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 48)
                    .background(ChirpTheme.surface, in: .rect(cornerRadius: ChirpTheme.Radius.control))
                    .overlay {
                        RoundedRectangle(cornerRadius: ChirpTheme.Radius.control)
                            .strokeBorder(focused ? ChirpTheme.accent : ChirpTheme.border, lineWidth: focused ? 1.5 : 1)
                            .allowsHitTesting(false)
                    }
                    .focused($focused)
                    .disabled(isSubmitting)
                    .onSubmit(submit)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.join)
                    #endif
                    .accessibilityIdentifier("room-password-input")
                if let errorMessage {
                    Label { FailureText(errorMessage) } icon: { Image(systemName: "exclamationmark.circle.fill") }
                        .font(.callout).foregroundStyle(ChirpTheme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("room-password-error")
                }
                if call.maintenanceActive {
                    MessageText("维护中，暂停新入房和发送新附件").foregroundStyle(ChirpTheme.warning)
                } else if isSubmitting, call.preparingRoomID == room.roomID {
                    JoinWaitDetails(call: call)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var joinButton: some View {
        Button(action: submit) {
            HStack(spacing: 8) {
                if isSubmitting { ProgressView().controlSize(.small).accessibilityHidden(true) }
                MessageText(isSubmitting ? call.preparationStatus : "验证并加入").fontWeight(.semibold)
            }
            #if os(iOS)
            .frame(maxWidth: .infinity, minHeight: 32)
            #endif
            .modifier(ChirpProminentLabelStyle())
        }
        .buttonStyle(.glassProminent)
        .disabled(isSubmitting || call.maintenanceActive)
        .accessibilityIdentifier("submit-room-password")
    }

    private func submit() {
        guard !isSubmitting, !call.maintenanceActive else { return }
        guard password.utf8.count <= 512 else { errorMessage = ClientFailure(.passwordTooLong); return }
        focused = false
        join(password.isEmpty ? nil : password)
    }
}
