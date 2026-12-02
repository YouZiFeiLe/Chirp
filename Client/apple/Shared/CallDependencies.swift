import Foundation
import ChirpMLS

protocol CallRoomAPI: Sendable {
    func joinSequence(for login: ClientSession) async throws -> Int64
    func authorizeRoom(roomID: String, sequence: Int64, login: ClientSession, password: String?) async throws -> JoinResponse
    func freshMediaToken(_ admission: RoomAdmission) async throws -> String
    func leave(_ admission: RoomAdmission) async throws
    func close()
}

protocol SmoothAdmissionAPI: CallRoomAPI {
    func groupConfiguration(roomID: String, login: ClientSession) async throws -> GroupConfiguration
    func preflight(roomID: String, sequence: Int64, password: String?) async throws -> RoomPreflight
    func reserve(roomID: String, sequence: Int64, proof: String) async throws -> RoomReservation
    func join(roomID: String, sequence: Int64, proof: String) async throws -> JoinResponse
}
extension APIClient: SmoothAdmissionAPI {}

struct CallMediaParticipant: Sendable {
    let identity: String
    let microphoneEnabled: Bool
    let speaking: Bool
    let listening: Bool?
}

enum CallMediaEvent: Sendable {
    case connected, reconnecting, reconnected, disconnected
    case participants([CallMediaParticipant])
    case data(Data, sender: String?, encrypted: Bool)
    case audioStatus(LocalizedMessage)
    case audioSystem(CallAudioSystemEvent)
    case trackDiagnostics([CallTrackDiagnostic])
    case failed(ClientFailure)
}

@MainActor
protocol CallEncryptedSender {
    func send(_ data: Data, destinations: [String]) async throws
}

@MainActor
protocol CallMedia: AnyObject {
    var supportsSmoothRotation: Bool { get }
    var isConnected: Bool { get }
    var hasMicrophone: Bool { get }
    func setVoiceActivation(_ control: VoiceActivationControl)
    func connect(url: URL, token: String) async throws
    func authorizeMedia(until deadline: ContinuousClock.Instant?, voiceKeyIndex: Int32?) -> Bool
    func invalidate()
    func suspendSending()
    func stop() async
    func pause() async throws
    func installKeys(_ native: MLSClient, members: [MLSPeer]) async throws
    func installKeys(_ native: MLSClient, members: [MLSPeer], firstSlot: Int32) async throws
    func handoff(_ native: MLSClient, state: GroupSnapshot, deadline: ContinuousClock.Instant, authorized: @escaping @MainActor () -> Bool) async throws
    func prepareKeys(_ native: MLSClient, members: [MLSPeer], index: Int32) async throws
    func switchKeys(index: Int32) async throws
    func retireKeys(index: Int32) throws
    func activate(authorized: @escaping @MainActor () -> Bool) async throws
    func revokeMicrophone()
    func setMicrophone(enabled: Bool, authorized: @escaping @MainActor () -> Bool) async throws
    func releaseMicrophone() async throws
    func applyAudioPreset(_ preset: AudioPreset, microphoneEnabled: Bool) async throws
    func suspendAudio()
    func resumeAudio() async throws
    func setOutputDeviceID(_ id: String?) throws
    func setPlayback(listening: Bool, volumes: [String: Double])
    func encryptedSender(deadline: ContinuousClock.Instant, loginExpiresAt: Date) throws -> any CallEncryptedSender
}

extension CallMedia {
    var supportsSmoothRotation: Bool { false }
    func installKeys(_ native: MLSClient, members: [MLSPeer], firstSlot: Int32) async throws {
        guard firstSlot == 0 else { throw ClientFailure(.secureTransportMissing) }
        try await installKeys(native, members: members)
    }
    func handoff(_ native: MLSClient, state: GroupSnapshot, deadline: ContinuousClock.Instant, authorized: @escaping @MainActor () -> Bool) async throws {
        throw ClientFailure(.secureTransportMissing)
    }
    func prepareKeys(_ native: MLSClient, members: [MLSPeer], index: Int32) async throws { throw ClientFailure(.secureTransportMissing) }
    func switchKeys(index: Int32) async throws { throw ClientFailure(.secureTransportMissing) }
    func retireKeys(index: Int32) throws { throw ClientFailure(.secureTransportMissing) }
}

@MainActor
protocol CallGroupCoordinating: AnyObject {
    var maySend: Bool { get }
    var groupID: String? { get }
    var firstSlot: Int32 { get }
    var sendingDeadline: ContinuousClock.Instant? { get }
    func prepareConfiguration() async
    func start()
    func cancel()
    func stop() async
    func suspend() async throws
    func refresh() async throws
    func invalidateRosterApproval() async throws
}

extension CallGroupCoordinating { var firstSlot: Int32 { 0 } }

extension GroupSession: CallGroupCoordinating {
    convenience init(login: ClientSession, admission: RoomAdmission, identity: DeviceIdentityStore, callbacks: CallGroupCallbacks) throws {
        try self.init(baseURL: login.connection.endpoints.groupBaseURL, login: login, admission: admission, identity: identity,
                      onPause: callbacks.pause, onInstall: callbacks.install, onReady: callbacks.ready, onFailure: callbacks.failed,
                      onPrepare: callbacks.prepare, onSwitch: callbacks.switchKeys, onRetire: callbacks.retireKeys, onReconnect: callbacks.reconnected,
                      approveRoster: callbacks.approveRoster, authorizationDeadline: callbacks.authorizationDeadline,
                      authorizeMedia: callbacks.authorizeMedia, onRoomInformation: callbacks.roomInformation, smoothJoin: callbacks.smoothJoin)
    }
}

@MainActor
struct CallGroupCallbacks {
    let pause: @MainActor @Sendable () async throws -> Void
    let install: @MainActor @Sendable (MLSClient, [MLSPeer]) async throws -> Void
    let ready: @MainActor @Sendable ([MLSPeer]) async throws -> Void
    let failed: @MainActor @Sendable (ClientFailure) async -> Void
    var smoothJoin: SmoothJoinCallbacks?
    var prepare: (@MainActor @Sendable (MLSClient, [MLSPeer], Int32) async throws -> Void)? = nil
    var switchKeys: (@MainActor @Sendable (Int32) async throws -> Void)? = nil
    var retireKeys: (@MainActor @Sendable (Int32) async throws -> Void)? = nil
    var authorizeMedia: (@MainActor @Sendable (ContinuousClock.Instant?, Int32?) -> Bool)? = nil
    var approveRoster: (@MainActor @Sendable ([MLSPeer]) throws -> String?)? = nil
    var authorizationDeadline: (@MainActor @Sendable () -> ContinuousClock.Instant?)? = nil
    var reconnected: (@MainActor @Sendable () -> Void)? = nil
    var roomInformation: (@MainActor @Sendable (RoomPublicInformation?) -> Void)? = nil
}

@MainActor
struct CallDependencies {
    var identity: DeviceIdentityStore? = nil
    var supportsSmoothJoin = false
    // Dependency for isolated coordinators; the shipping app uses RoomIdentity.
    var authorizeIdentity: @MainActor () -> Bool = { false }
    var validateRoomIdentity: (ClientSession, String) async throws -> Void = { _, _ in }
    var prepare: () async throws -> Void
    var makeAPI: (ClientSession) -> any CallRoomAPI
    var makeMedia: (AudioPreset, @escaping @MainActor (CallMediaEvent) -> Void) throws -> any CallMedia
    var makeGroup: (ClientSession, RoomAdmission, CallGroupCallbacks) throws -> any CallGroupCoordinating
    var validateAudioPreset: (AudioPreset) async throws -> Void
    var makeAudio: () -> (any CallAudioHardware)? = { nil }
    var requestMicrophoneAccess: () async -> Bool = { true }
    var microphoneAccessGranted: () -> Bool = { true }
    var now: () -> ContinuousClock.Instant = { .now }
}
