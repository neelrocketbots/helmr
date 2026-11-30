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

    public init(fleet: Fleet, settings: SettingsStore, history: HistoryStore, paths: HelmrPaths,
                notifier: any Notifying, loginItem: any LoginItemControlling, sleepGuard: SleepGuard,
                isOnACPower: @escaping () -> Bool, now: @escaping () -> Date,
                open: @escaping (URL) -> Void, reveal: @escaping ([URL]) -> Void,
                formatTime: @escaping @Sendable (Date) -> String) {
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
    }
}
