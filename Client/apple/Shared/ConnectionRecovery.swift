import Foundation
import Network
#if os(macOS)
import AppKit
#endif

/// Route changes are hints, never proof that a tunnel failed. No address,
/// carrier, network name or interface identifier goes into the client log.
@MainActor final class ConnectionPaths {
    enum Route: Equatable {
        case unavailable, wifi, cellular, wired, other

        init(_ path: NWPath) {
            if path.status != .satisfied { self = .unavailable }
            else if path.usesInterfaceType(.wifi) { self = .wifi }
            else if path.usesInterfaceType(.cellular) { self = .cellular }
            else if path.usesInterfaceType(.wiredEthernet) { self = .wired }
            else { self = .other }
        }
    }

    private var monitor: NWPathMonitor?
    #if os(macOS)
    private var notifications = [NSObjectProtocol]()
    #endif
    private var last: Route?
    private var waiter: AsyncStream<Void>.Continuation?
    var available: Bool { last != .unavailable }

    func start(changed: @escaping @MainActor () -> Void,
               sleeping: @escaping @MainActor () -> Void, waking: @escaping @MainActor () -> Void) {
        guard monitor == nil else { return }
        let observer = NWPathMonitor()
        monitor = observer
        observer.pathUpdateHandler = { [weak self, weak observer] path in
            MainActor.assumeIsolated {
                guard let self, let observer, self.monitor === observer else { return }
                if self.update(Route(path)) { changed() }
            }
        }
        observer.start(queue: .main)
        #if os(macOS)
        // A Mac can sleep and wake on the same path without changing the
        // foreground scene. Check the old socket even in that case.
        let center = NSWorkspace.shared.notificationCenter
        notifications = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { sleeping() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { waking() }
            }
        ]
        #endif
    }

    @discardableResult
    func update(_ route: Route) -> Bool {
        let previous = last
        last = route
        if available { waiter?.finish() }
        return previous != nil && previous != route
    }

    /// The enclosing recovery deadline also covers this wait. A background
    /// transition cancels the waiter without consuming a login challenge.
    func waitForRoute() async throws {
        while !available {
            try Task.checkCancellation()
            let pending = AsyncStream<Void>.makeStream()
            waiter = pending.continuation
            for await _ in pending.stream {}
        }
        try Task.checkCancellation()
    }

    func stop() {
        #if os(macOS)
        for token in notifications { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        notifications.removeAll()
        #endif
        monitor?.cancel()
        monitor = nil
        waiter?.finish()
        waiter = nil
        last = nil
    }

    isolated deinit { stop() }
}

/// Shared by every foreground segment of one interruption. Pausing may
/// discard a challenge but cannot buy another attempt or move the deadline.
@MainActor final class RecoveryWindow {
    typealias Instant = ContinuousClock.Instant
    private(set) var deadline: Instant?
    private(set) var attempts = 0
    private(set) var retryAt: Instant?

    func remaining(at now: Instant = .now) throws -> Duration {
        let end = deadline ?? now + .seconds(8)
        guard now < end else { throw URLError(.timedOut) }
        deadline = end
        return now.duration(to: end)
    }

    func begin(at now: Instant = .now) throws {
        _ = try remaining(at: now)
        guard attempts < 2, retryAt.map({ now >= $0 }) ?? true else { throw URLError(.timedOut) }
        attempts += 1
        // Also applies when a background transition interrupts the first attempt.
        retryAt = now + .milliseconds(400)
    }

    func retry(_ error: Error, at now: Instant = .now) -> Bool {
        guard attempts == 1, let deadline, ApplicationSession.transportInterrupted(error),
              now + .milliseconds(400) < deadline else { return false }
        retryAt = now + .milliseconds(400)
        return true
    }
}
