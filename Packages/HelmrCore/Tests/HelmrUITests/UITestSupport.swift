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

/// Holds one-shot work until the test fires it, so no test waits for a real timer.
@MainActor final class FakeScheduler: Scheduling {
    final class Item {
        let date: Date
        let work: @MainActor () -> Void
        var done = false
        init(date: Date, work: @escaping @MainActor () -> Void) {
            self.date = date
            self.work = work
        }
    }
    private(set) var items: [Item] = []
    /// When each piece of work that has neither run nor been cancelled is due.
    var pending: [Date] { items.filter { !$0.done }.map(\.date) }

    func schedule(at date: Date, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let item = Item(date: date, work: work)
        items.append(item)
        return ScheduledWork { item.done = true }
    }

    /// Runs the pending work due by `now`, as the timers would.
    func fire(now: Date) {
        for item in items where !item.done && item.date <= now {
            item.done = true
            item.work()
        }
    }
}

/// Stands in for the wait for the network after a wake: the network is up at once.
final class NetworkProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var hook: (@Sendable () -> Void)?
    var waits: Int { lock.withLock { count } }
    /// Runs inside each wait.
    var during: (@Sendable () -> Void)? {
        get { lock.withLock { hook } }
        set { lock.withLock { hook = newValue } }
    }
    func wait() {
        lock.withLock { count += 1 }
        during?()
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

/// Gives the fleet's update stream time to deliver, before checking that something did not happen.
@MainActor func settle() async {
    try? await Task.sleep(for: .milliseconds(200))
}

/// A model on a real fleet with fake GitHub, launchd and registrar, in a throwaway home.
@MainActor final class ModelRig {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-model-\(UUID().uuidString)")
    let paths: HelmrPaths
    let scratch = ScratchDefaults("model-defaults")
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
    let scheduler = FakeScheduler()
    let network = NetworkProbe()
    var onACPower = true
    var opened: [URL] = []
    var revealed: [[URL]] = []
    private(set) var fleet: Fleet
    let engine = FakeContainerEngine(kind: .dockerDesktop)
    let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
                            kind: .isolated(IsolatedSettings(engine: .dockerDesktop)))
    let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let gadget = RunnerConfig(owner: "acme", repo: "gadget", runnerName: "Mac-widget", labels: ["gadget"])

    init() {
        paths = HelmrPaths(home: home)
        defaults = scratch.make()
        settings = SettingsStore(defaults: defaults)
        history = HistoryStore(fileURL: paths.historyFile)
        fleet = Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: registrar, history: history,
            makeGitHub: { [github] _ in github }, now: { [clock] in clock.date }, watchEvents: false,
            makeEngine: { [engine] _ in engine }, containerfile: "FROM ubuntu:24.04\n"))
    }

    /// A new fleet over the same settings and home, as after a relaunch. The next `model()` uses it.
    func relaunchFleet() {
        fleet = Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: registrar, history: history,
            makeGitHub: { [github] _ in github }, now: { [clock] in clock.date }, watchEvents: false,
            makeEngine: { [engine] _ in engine }, containerfile: "FROM ubuntu:24.04\n"))
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
        // A nonisolated deinit may not touch the non-Sendable `defaults`; the Sendable scratch can.
        scratch.discard()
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
            formatTime: { _ in "14:43" }, scheduler: scheduler,
            waitForNetwork: { [network] in network.wait() }))
    }
}
