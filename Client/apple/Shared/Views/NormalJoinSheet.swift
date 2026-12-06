import SwiftUI

struct NormalJoinSheet: View {
    @ObservedObject var call: CallController
    let request: NormalJoinConfirmation
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @State private var height: CGFloat = 0
    #endif

    var body: some View {
        #if os(iOS)
        ScrollView {
            content
                .padding(.top, 32)
                .padding(.bottom, 12)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([height > 0 ? .height(height) : .medium])
        .presentationDragIndicator(.visible)
        .presentationBackground(ChirpTheme.canvas)
        #else
        content
            .padding(.vertical, 24)
            .frame(width: 400)
            .presentationSizing(.fitted)
            .presentationBackground(ChirpTheme.canvas)
        #endif
    }

    private var content: some View {
        VStack(spacing: 0) {
            soundMark
            MessageText("本次无法平滑入房")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(ChirpTheme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("normal-join-title")
                .padding(.top, 16)
            VStack(spacing: 4) {
                MessageText("可以改用普通方式加入「\(request.roomName)」。")
                    .foregroundStyle(ChirpTheme.ink)
                    .accessibilityIdentifier("normal-join-room")
                MessageText("房间密钥会更新，语音可能短暂中断。")
                    .foregroundStyle(ChirpTheme.secondary)
            }
            .font(.body)
            .lineSpacing(3)
            .padding(.top, 10)
            MessageLabel("身份和密钥校验照常进行", systemImage: "checkmark.shield")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ChirpTheme.accent)
                .padding(.top, 14)
            GlassEffectContainer(spacing: 12) {
                actions
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
            }
            .padding(.top, 24)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
    }

    // A static waveform echoes the room emblem without suggesting that audio is already live.
    private var soundMark: some View {
        HStack(spacing: 10) {
            wave.scaleEffect(x: -1, y: 1)
            Image(systemName: "waveform")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(ChirpTheme.accent)
                .frame(width: 60, height: 60)
                .background(ChirpTheme.hero, in: .circle)
                .padding(6)
                .overlay(Circle().strokeBorder(ChirpTheme.accent.opacity(0.14)))
            wave
        }
        .accessibilityHidden(true)
    }

    private var wave: some View {
        HStack(spacing: 4) {
            ForEach(Array([8, 18, 32, 16, 8, 15, 24, 12, 6, 9, 4].enumerated()), id: \.offset) { index, height in
                Capsule()
                    .fill(ChirpTheme.accent.opacity(0.55 - Double(index) * 0.045))
                    .frame(width: 3, height: CGFloat(height))
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 12) { joinButton; cancelButton }
        } else {
            HStack(spacing: 12) { cancelButton; joinButton }
        }
    }

    private var cancelButton: some View {
        Button(role: .cancel) { call.resolveNormalJoin(request, join: false) } label: {
            MessageText("取消").foregroundStyle(ChirpTheme.ink).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .tint(nil)
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("cancel-normal-join")
    }

    private var joinButton: some View {
        Button { call.resolveNormalJoin(request, join: true) } label: {
            MessageLabel("普通入房", systemImage: "phone.fill")
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
                .modifier(ChirpProminentLabelStyle())
        }
        .buttonStyle(.glassProminent)
        .tint(ChirpTheme.accent)
        .disabled(call.maintenanceActive)
        .keyboardShortcut(.defaultAction)
        .accessibilityIdentifier("continue-normal-join")
    }
}
