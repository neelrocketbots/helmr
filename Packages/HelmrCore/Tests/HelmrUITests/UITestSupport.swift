import Foundation
import HelmrCore
@testable import HelmrTestSupport
@testable import HelmrUI

@MainActor final class FakeNotifier: Notifying {
    var posts: [(title: String, body: String)] = []
    func post(title: String, body: String) { posts.append((title, body)) }
}

@MainActor final class FakeLoginItem: LoginItemControlling {
    var isEnabled = false
    var error: (any Error)?
    /// Every change asked for, in order.
    var changes: [Bool] = []
    func setEnabled(_ enabled: Bool) throws {
        changes.append(enabled)
        if let error { throw error }
        isEnabled = enabled
    }
}

/// Waits up to three seconds for something that arrives through the fleet's update stream.
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<150 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// A model on a real fleet with fake GitHub, launchd and registrar, in a throwaway home.
@MainActor final class ModelRig {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-model-\(UUID().uuidString)")
    let paths: HelmrPaths
    let suite = "helmr-model-\(UUID().uuidString)"
    let defaults: UserDefaults
    let settings: SettingsStore
    let history: HistoryStore
    let service = FakeService()
    let registrar = FakeRegistrar()
    let github = FakeGitHub()
    let clock = TestClock()
    let notifier = FakeNotifier()
    let loginItem = FakeLoginItem()
    let asserter = RecordingAsserter()
    var onACPower = true
    var opened: [URL] = []
    var revealed: [[URL]] = []
    let fleet: Fleet
    let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let gadget = RunnerConfig(owner: "acme", repo: "gadget", runnerName: "Mac-widget", labels: ["gadget"])

    init() {
        paths = HelmrPaths(home: home)
        defaults = UserDefaults(suiteName: suite)!
        settings = SettingsStore(defaults: defaults)
        history = HistoryStore(fileURL: paths.historyFile)
        fleet = Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: registrar, history: history,
            makeGitHub: { [github] _ in github }, now: { [clock] in clock.date }, watchEvents: false))
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
        // A nonisolated deinit may not touch the non-Sendable `defaults`; the suite name reaches it.
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    /// Weak, not unowned: work the model started, such as the refresh after `keepAwake` changes,
    /// can still run after a test has ended and dropped its rig.
    func model() -> AppModel {
        AppModel(services: AppServices(
            fleet: fleet, settings: settings, history: history, paths: paths,
            notifier: notifier, loginItem: loginItem,
            sleepGuard: SleepGuard(asserter: asserter, isOnACPower: { [weak self] in self?.onACPower ?? true }),
            isOnACPower: { [weak self] in self?.onACPower ?? true },
            now: { [clock] in clock.date },
            open: { [weak self] in self?.opened.append($0) },
            reveal: { [weak self] in self?.revealed.append($0) },
            formatTime: { _ in "14:43" }))
    }
}
