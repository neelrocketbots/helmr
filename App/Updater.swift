import AppKit
import HelmrUI
import Sparkle

/// Sparkle's updater, and the only file that imports Sparkle. Info.plist holds its settings
/// (project.yml): the feed each release attaches, the EdDSA key updates are signed with, a daily
/// check that only offers an update in Sparkle's window, and no system profile.
///
/// Not started by a launch check or the gallery, nor by a Debug build unless `HELMR_UPDATES=1`,
/// so none of them asks GitHub for anything.
@MainActor
final class AppUpdater: NSObject {
    private let controller: SPUStandardUpdaterController
    private let userDriver = GentleReminders()
    private var observations: [NSKeyValueObservation] = []

    #if DEBUG
    private static let isDebugBuild = true
    #else
    private static let isDebugBuild = false
    #endif

    /// Starts the updater and ties it to `updates`, or returns nil when this run must not check.
    static func start(updates: UpdatesModel, inert: Bool,
                      environment: [String: String] = ProcessInfo.processInfo.environment) -> AppUpdater? {
        guard !inert, !isDebugBuild || environment["HELMR_UPDATES"] == "1" else { return nil }
        let updater = AppUpdater()
        updater.attach(updates)
        return updater
    }

    private override init() {
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil,
                                                  userDriverDelegate: userDriver)
        super.init()
    }

    private func attach(_ updates: UpdatesModel) {
        let updater = controller.updater
        // The request names the app and its version (Sparkle's User-Agent) and nothing about the
        // user: not even the Mac's languages, which the system would otherwise add.
        updater.httpHeaders = ["Accept-Language": "en"]
        updates.onCheckNow = { [weak controller] in controller?.checkForUpdates(nil) }
        updates.onSetAutomatic = { [weak updater] on in updater?.automaticallyChecksForUpdates = on }
        observations = [
            // Sparkle changes both on the main thread, where KVO calls back.
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak updates] updater, _ in
                MainActor.assumeIsolated {
                    let can = updater.canCheckForUpdates
                    if updates?.canCheck != can { updates?.canCheck = can }
                }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak updates] updater, _ in
                MainActor.assumeIsolated {
                    let on = updater.automaticallyChecksForUpdates
                    if updates?.automaticallyChecks != on { updates?.automaticallyChecks = on }
                }
            },
        ]
        controller.startUpdater()
    }
}

/// Sparkle's standard window for a menu bar app: a scheduled check that finds an update shows it
/// without taking the focus from the app in front (Sparkle's gentle reminders).
private final class GentleReminders: NSObject, SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }
}
