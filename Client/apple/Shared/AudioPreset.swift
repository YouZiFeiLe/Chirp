import Foundation

enum AudioPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case apple
    case appleOnly
    case webRTC

    static let preferenceKey = "audioPreset"
    static let defaultPreset: AudioPreset = .apple
    var id: String { rawValue }
    var usesAppleProcessing: Bool { self != .webRTC }
    var usesRNNoise: Bool { self != .appleOnly }

    var title: LocalizedMessage {
        switch self {
        case .apple: "Apple 系统处理＋RNNoise"
        case .appleOnly: "Apple 系统处理（不使用 RNNoise）"
        case .webRTC: "WebRTC 回声消除＋RNNoise"
        }
    }

    var summary: LocalizedMessage {
        switch self {
        case .apple: "在系统降噪的基础上，再用 RNNoise 过滤背景声。"
        case .appleOnly: "由系统消除回声、降低噪声并自动调节音量。"
        case .webRTC: "由 WebRTC 消除回声并调节音量，RNNoise 负责降噪。"
        }
    }

    var explanation: LocalizedMessage {
        switch self {
        case .apple: "Apple 提供回声消除、系统降噪和音量控制，再由 RNNoise 进一步降噪。Apple 回声消除与系统降噪一起启用。"
        case .appleOnly: "仅使用 Apple 的回声消除、系统降噪和音量控制，不经过 RNNoise。Apple 回声消除与系统降噪一起启用。"
        case .webRTC: "WebRTC 提供回声消除和音量控制，RNNoise 负责降噪；不启用 Apple 系统语音处理。"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> AudioPreset {
        defaults.string(forKey: preferenceKey).flatMap(AudioPreset.init(rawValue:)) ?? defaultPreset
    }

    func save(to defaults: UserDefaults = .standard) { defaults.set(rawValue, forKey: Self.preferenceKey) }
}

#if os(macOS)
extension AudioPreset {
    var macTitle: LocalizedMessage {
        switch self {
        case .apple: "加强降噪"
        case .appleOnly: "Mac 标准处理"
        case .webRTC: "备用回声消除"
        }
    }

    var macSummary: LocalizedMessage {
        switch self {
        case .apple: "周围较吵时，多过滤一层背景声。"
        case .appleOnly: "安静时用 Mac 自带的降噪、回声消除和音量调节。"
        case .webRTC: "如果对方仍听到回声，试试另一种回声消除方式。"
        }
    }
}
#endif

enum AudioProcessingProvider: Sendable {
    case unknown, disabled, apple, webRTC, both
}

enum RNNoiseProcessingState: Sendable {
    case unknown, disabled, initializing, active, failed
}

/// Values read back from the SDK and the installed processor, not the selection.
struct AudioPresetObservation: Sendable {
    let echo: AudioProcessingProvider
    let noise: AudioProcessingProvider
    let gain: AudioProcessingProvider
    let appleEchoActive: Bool
    let appleNoiseActive: Bool
    let rnnoise: RNNoiseProcessingState
    let captureProcessorReady: Bool

    func matches(_ preset: AudioPreset) -> Bool {
        guard captureProcessorReady, rnnoise == (preset.usesRNNoise ? .active : .disabled) else { return false }
        return switch preset {
        case .apple, .appleOnly:
            echo == .apple && noise == .apple && gain == .apple && appleEchoActive && appleNoiseActive
        case .webRTC:
            echo == .webRTC && noise == .disabled && gain == .webRTC && !appleEchoActive && !appleNoiseActive
        }
    }
}
