import SwiftUI

struct NetworkClockNotice: View {
    let clock: NetworkClock
    @Environment(\.locale) private var locale

    var body: some View {
        if clock.status != .ready {
            #if os(iOS)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 9) {
                    if clock.status == .checking { ProgressView().controlSize(.small) }
                    else { Image(systemName: "clock.badge.exclamationmark").accessibilityHidden(true) }
                    MessageText(phoneTitle).font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("network-clock-notice")
                if case .outOfSync = clock.status {
                    MessageText("打开 iPhone「设置 → 通用 → 日期与时间」\n开启「自动设置」。")
                        .lineSpacing(3).foregroundStyle(ChirpTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                } else if clock.status == .unavailable {
                    Text("请检查网络连接。Chirp 会自动重试，校时通过后即可登录或授权。")
                        .lineSpacing(3).foregroundStyle(ChirpTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if clock.status != .checking {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            retryHint.fixedSize()
                            Spacer(minLength: 0)
                            retryButton.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            retryHint
                            retryButton
                        }
                    }
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(15)
            .chirpNotice(clock.status == .checking ? ChirpTheme.info : ChirpTheme.warning, radius: 18)
            #else
            VStack(alignment: .leading, spacing: 8) {
                MessageLabel(message, systemImage: "clock")
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("network-clock-notice")
                if case .outOfSync = clock.status {
                    Link(destination: URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!) {
                        Text("打开日期与时间设置").underline()
                    }
                    .chirpPlainHover(padding: 4)
                }
                if clock.status != .checking {
                    Button { Task { await clock.check(manual: true) } } label: {
                        Text("重新校验")
                    }
                    .chirpBorderedButtons()
                    .disabled(!clock.canRetry)
                    .accessibilityIdentifier("retry-network-clock")
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .chirpNotice(clock.status == .checking ? ChirpTheme.info : ChirpTheme.warning)
            #endif
        }
    }

    #if os(iOS)
    private var retryHint: some View {
        let limit = NetworkClock.tolerance.formatted(.number.locale(locale))
        let hint: LocalizedMessage = clock.status == .unavailable
            ? "需允许 NTP（UDP 123）" : "偏差在 \(limit) 秒以内才能登录"
        return MessageText(hint).font(.footnote.weight(.medium))
    }

    private var retryButton: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let remaining = clock.secondsUntilManualRetry
            Button { Task { await clock.check(manual: true) } } label: {
                if let remaining, remaining > 0 {
                    MessageText("\(remaining) 秒后可重试").monospacedDigit()
                } else if remaining == nil {
                    ProgressView().controlSize(.small).accessibilityLabel("正在校验时间")
                } else {
                    Label("重新校验", systemImage: "arrow.clockwise")
                }
            }
            .phoneAction(.neutral).disabled(remaining != 0)
            .accessibilityIdentifier("retry-network-clock")
        }
    }

    private var phoneTitle: LocalizedMessage {
        switch clock.status {
        case .checking, .ready: return "正在核对时间，通过后即可登录或授权设备。"
        case .unavailable: return "无法核对网络时间"
        case .outOfSync(let offset):
            let seconds = abs(offset).formatted(.number.precision(.fractionLength(1)).locale(locale))
            return offset > 0 ? "本机时间快约 \(seconds) 秒" : "本机时间慢约 \(seconds) 秒"
        }
    }
    #else
    private var message: LocalizedMessage {
        switch clock.status {
        case .ready, .checking:
            return "正在核对时间，通过后即可登录或授权设备。"
        case .unavailable:
            return "无法核对网络时间，Chirp 会自动重试。请检查网络是否允许 NTP（UDP 123）。"
        case .outOfSync(let offset):
            let seconds = abs(offset).formatted(.number.precision(.fractionLength(1)).locale(locale))
            let limit = NetworkClock.tolerance.formatted(.number.locale(locale))
            return offset > 0 ? "本机时间比网络时间快约 \(seconds) 秒。请同步系统时间，偏差在 \(limit) 秒以内即可登录或授权设备。"
                : "本机时间比网络时间慢约 \(seconds) 秒。请同步系统时间，偏差在 \(limit) 秒以内即可登录或授权设备。"
        }
    }
    #endif
}

#Preview("Network time") {
    @Previewable @State var offline = NetworkClock(query: { [] })
    @Previewable @State var ahead = NetworkClock(query: {
        [NetworkTimeSample(utc: Date().addingTimeInterval(-12), received: .now, roundTrip: .zero)]
    })
    VStack(spacing: 16) {
        NetworkClockNotice(clock: offline)
        NetworkClockNotice(clock: ahead)
    }
    .padding()
    .task {
        await offline.check()
        await ahead.check()
    }
}
