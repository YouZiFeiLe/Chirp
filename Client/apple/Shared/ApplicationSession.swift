import Combine
import Foundation
import Observation

/// All windows observe this same application lifetime, rather than owning calls.
@MainActor @Observable
final class ApplicationSession {
    let networkClock: NetworkClock
    let login: LoginSession
    let call: CallController
    let directory: RoomDirectory
    let stateSync: ClientStateSync
    let feedback = ServiceFeedback()
    let identity: DeviceIdentityStore
    let identitySetup: IdentitySetupController
    let social: SocialIdentity
    let roomIdentity: RoomIdentity
    @ObservationIgnored private var cacheCleared: AnyCancellable?

    init(dependencies: CallDependencies, networkClock: NetworkClock = NetworkClock(), loginVault: (any LoginVault)? = nil) {
        self.networkClock = networkClock
        identity = dependencies.identity ?? DeviceIdentityStore(persistence: MemoryIdentityPersistence())
        identitySetup = IdentitySetupController(identity: identity, requireClock: networkClock.requireReady)
        social = SocialIdentity(identity: identity)
        roomIdentity = RoomIdentity(identity: identity, social: social)
        directory = RoomDirectory()
        call = CallController(dependencies: dependencies, directory: directory)
        if dependencies.identity != nil { call.roomIdentity = roomIdentity }
        login = LoginSession(vault: loginVault, restore: { [identity] saved in
            try await saved.restore(identity: identity, clock: networkClock)
        })
        stateSync = ClientStateSync(directory: directory, profiles: login.profiles) { [weak login] reason in login?.clear(reason) }
        stateSync.onSnapshot = { [weak call, weak feedback] window, time in
            feedback?.updateDirectory(window, time: time)
            call?.setMaintenance(window.active)
        }
        stateSync.onReconnect = { [weak feedback] in feedback?.refresh() }
        feedback.clockChanged = { [weak call] time in call?.attachments.serverTime = time }
        call.onAdmissionChange = { [weak feedback] in feedback?.setAdmission($0) }
        call.refreshDirectory = { [weak stateSync] in stateSync?.refresh() }
        identitySetup.onComplete = { [weak login] value, saved in login?.accept(value, savedLogin: saved) }
        social.onRevoked = { [weak login] in login?.clear(ClientFailure(.identityBlacklisted)) }
        social.onChange = { [weak roomIdentity] in roomIdentity?.localTrustChanged() }
        login.onSessionChange = { [weak call, weak stateSync, weak social, weak feedback] value in
            social?.reset(for: value)
            call?.setClientSession(value)
            feedback?.reset(for: value)
            stateSync?.reset(for: value)
        }
        cacheCleared = NotificationCenter.default.publisher(for: AttachmentCache.didClear)
            .sink { [weak call] _ in
                Task { @MainActor [weak call] in call?.attachments.cacheWasCleared() }
            }
    }

    func setVisible(_ window: UUID, _ visible: Bool) {
        stateSync.setVisible(window, visible)
        feedback.setVisible(window, visible)
    }

    func resetAllLocalData() async throws {
        await call.shutdown(); login.clear()
        ClientLog.shared.setEnabled(false)
        try await ClientLog.shared.clear()
        try identitySetup.reset(); try identity.clearAll(); try social.clearAll(); roomIdentity.end()
        try AttachmentCache.shared.clearAll()
        feedback.clearReminders()
        URLCache.shared.removeAllCachedResponses()
        HTTPCookieStorage.shared.cookies?.forEach { HTTPCookieStorage.shared.deleteCookie($0) }
        if let bundleID = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: bundleID) }
        login.server.resetAll(); await call.resetLocalSettings()
    }

}
