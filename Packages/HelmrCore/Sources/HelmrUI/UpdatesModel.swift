import Observation

/// What Settings shows and does about updates. The app connects it to Sparkle; HelmrUI never
/// imports Sparkle, so the tests and the gallery run without it.
@MainActor @Observable
public final class UpdatesModel {
    /// False while a check is under way, or before the updater has started.
    public var canCheck = false
    /// Sparkle's daily background check.
    public var automaticallyChecks = false
    /// Set by the app: checks now and shows the result in Sparkle's window.
    public var onCheckNow: () -> Void = {}
    /// Set by the app: turns the daily check on or off.
    public var onSetAutomatic: (Bool) -> Void = { _ in }

    public init() {}

    public func checkNow() {
        onCheckNow()
    }

    public func setAutomatic(_ on: Bool) {
        automaticallyChecks = on
        onSetAutomatic(on)
    }
}
