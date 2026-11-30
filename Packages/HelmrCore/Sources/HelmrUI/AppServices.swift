import Foundation
import HelmrCore

/// Posts a user notification.
@MainActor public protocol Notifying: AnyObject {
    func post(title: String, body: String)
}

/// The "open at login" switch of the app itself.
@MainActor public protocol LoginItemControlling: AnyObject {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

/// Cancels work a `Scheduling` holds, if it has not run yet.
@MainActor public final class ScheduledWork {
    private var onCancel: (() -> Void)?
    public init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }
    public func cancel() {
        onCancel?()
        onCancel = nil
    }
}

/// Runs work once, at a given moment, on the main actor.
@MainActor public protocol Scheduling: AnyObject {
    func schedule(at date: Date, _ work: @escaping @MainActor () -> Void) -> ScheduledWork
}

/// A one-shot timer on the main run loop. Its tolerance lets macOS batch the wake-up with others.
@MainActor public final class TimerScheduler: Scheduling {
    public static let tolerance: TimeInterval = 5

    public init() {}

    public func schedule(at date: Date, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let timer = Timer(fire: date, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { work() }
        }
        timer.tolerance = Self.tolerance
        RunLoop.main.add(timer, forMode: .common)
        return ScheduledWork { timer.invalidate() }
    }
}

/// Everything a model needs from outside, in one value, so tests can swap each part.
@MainActor public struct AppServices {
    public var fleet: Fleet
    public var settings: SettingsStore
    public var history: HistoryStore
    public var paths: HelmrPaths
    public var notifier: any Notifying
    public var loginItem: any LoginItemControlling
    public var sleepGuard: SleepGuard
    public var isOnACPower: () -> Bool
    public var now: () -> Date
    /// Opens a web page.
    public var open: (URL) -> Void
    /// Shows files or folders in Finder.
    public var reveal: ([URL]) -> Void
    public var formatTime: @Sendable (Date) -> String
    /// Runs the model's one-shot timers.
    public var scheduler: any Scheduling
    /// Returns once the network is reachable, or gives up. Awaited after a wake.
    public var waitForNetwork: @Sendable () async -> Void

    public init(fleet: Fleet, settings: SettingsStore, history: HistoryStore, paths: HelmrPaths,
                notifier: any Notifying, loginItem: any LoginItemControlling, sleepGuard: SleepGuard,
                isOnACPower: @escaping () -> Bool, now: @escaping () -> Date,
                open: @escaping (URL) -> Void, reveal: @escaping ([URL]) -> Void,
                formatTime: @escaping @Sendable (Date) -> String,
                scheduler: any Scheduling = TimerScheduler(),
                waitForNetwork: @escaping @Sendable () async -> Void = { await Reachability.waitUntilReachable() }) {
        self.fleet = fleet
        self.settings = settings
        self.history = history
        self.paths = paths
        self.notifier = notifier
        self.loginItem = loginItem
        self.sleepGuard = sleepGuard
        self.isOnACPower = isOnACPower
        self.now = now
        self.open = open
        self.reveal = reveal
        self.formatTime = formatTime
        self.scheduler = scheduler
        self.waitForNetwork = waitForNetwork
    }
}
