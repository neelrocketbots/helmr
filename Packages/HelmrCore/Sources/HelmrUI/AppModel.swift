import Foundation
import HelmrCore
import Observation

/// What the panel and the settings window show, and the actions they can take.
/// It holds the last statuses the fleet published, so drawing never waits on anything.
@MainActor @Observable
public final class AppModel {
    public struct Runner: Identifiable, Equatable {
        public var status: RunnerStatus
        public var answer: Answer
        public var history: [HistoryEntry]
        public var id: String { status.config.serviceLabel }
        /// The repository's name, which is how the panel names a runner.
        public var name: String { status.config.repo }

        public init(status: RunnerStatus, answer: Answer, history: [HistoryEntry]) {
            self.status = status
            self.answer = answer
            self.history = history
        }
    }

    public private(set) var runners: [Runner] = []
    public private(set) var overall: Answer = AnswerBuilder.overall([])
    public var selectedID: String?
    /// Runners with an action in flight. Their controls are disabled meanwhile.
    public private(set) var busyActions: Set<String> = []
    public var actionError: String?
    public private(set) var openAtLogin: Bool

    public var detailsOpen: Bool { didSet { services.settings.detailsOpen = detailsOpen } }
    public var allowOnBattery: Bool {
        didSet {
            services.settings.allowOnBattery = allowOnBattery
            rebuild()
        }
    }
    public var notify: Bool { didSet { services.settings.notify = notify } }
    public var workFolderLimitGB: Int { didSet { services.settings.workFolderLimitGB = workFolderLimitGB } }
    public var keepAwake: Bool {
        didSet {
            services.settings.keepAwake = keepAwake
            rebuild()
            guard keepAwake != oldValue else { return }
            let fleet = services.fleet
            let value = keepAwake
            // Queued jobs are only looked up while this is on.
            let previous = settingChange
            settingChange = Task { [weak self] in
                await previous?.value
                await fleet.setWatchQueue(value)
                await fleet.refreshAll(forceRemote: true)
                await self?.sync()
            }
        }
    }

    /// Opens the setup window at its Connect step. Set by the app.
    public var onSignIn: (() -> Void)?
    /// Shows why Helmr stops the runner of a public repository. Set by the app.
    public var onExplainPublicBlock: (() -> Void)?

    private let services: AppServices
    private var statuses: [RunnerStatus] = []
    private var repairedAt: [String: Date] = [:]
    /// The tone each runner had in the last update the listener notified about.
    private var lastTone: [String: Answer.Tone] = [:]
    private var listening: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    /// Releases keep-awake when the two minutes after a job end, if no update comes first.
    private var releaseTimer: ScheduledWork?
    private var releaseTimerAt: Date?
    /// The fleet catching up with the last change of `keepAwake`. A refresh waits for it, so its
    /// statuses are never overwritten by older ones this work read before it.
    private var settingChange: Task<Void, Never>?

    public init(services: AppServices) {
        self.services = services
        detailsOpen = services.settings.detailsOpen
        allowOnBattery = services.settings.allowOnBattery
        notify = services.settings.notify
        workFolderLimitGB = services.settings.workFolderLimitGB
        keepAwake = services.settings.keepAwake
        openAtLogin = services.loginItem.isEnabled
    }

    // MARK: What the panel shows

    /// With exactly one runner the panel shows it; otherwise the one the user selected.
    public var shownRunner: Runner? {
        if runners.count == 1 { return runners[0] }
        return runners.first { $0.id == selectedID }
    }
    public var showsList: Bool { shownRunner == nil }
    public var canGoBack: Bool { runners.count > 1 }

    // MARK: Lifecycle

    /// Hands every stored runner to the fleet. Call once at launch, before `start`.
    public func load() async {
        for config in services.settings.runners {
            await services.fleet.add(
                config, paused: services.settings.pausedRunners.contains(config.serviceLabel),
                watchQueue: keepAwake)
        }
        await sync()
    }

    /// Cleans up, then forgets, each isolated runner a host runner for the same repository
    /// shadows (Helmr 0.7.0 added the host one). One whose cleanup fails stays stored, and the next
    /// launch tries again. Call at launch, after `load`.
    public func cleanUpShadowedRunners() async {
        for config in services.settings.shadowedIsolatedRunners {
            if await services.fleet.cleanUpUnsupervised(config) {
                services.settings.forgetShadowed(config)
            }
        }
    }

    /// Listens to the fleet. `runTimer` is false in tests, which drive refreshes themselves.
    public func start(runTimer: Bool = true) {
        guard listening == nil else { return }
        let fleet = services.fleet
        // Subscribed before this returns, so no update published from now on is missed: not
        // the timer's first check, and not a refresh the caller starts next.
        let updates = fleet.updates()
        listening = Task { [weak self] in
            for await update in updates {
                self?.apply(update, notifying: true)
            }
        }
        if runTimer {
            timer = Task { await fleet.run() }
        }
    }

    public func stop() {
        listening?.cancel()
        listening = nil
        timer?.cancel()
        timer = nil
    }

    public func refresh(forceRemote: Bool = false) async {
        await settingChange?.value
        await services.fleet.refreshAll(forceRemote: forceRemote)
        await sync()
    }

    /// The Mac just woke: GitHub's last answers are stale. Asks once the network is back (or
    /// after a while without it), since a Mac rejoins its network some seconds after waking.
    public func didWake() async {
        await services.waitForNetwork()
        await refresh(forceRemote: true)
    }

    /// A runner that setup just created.
    public func added(_ config: RunnerConfig) async {
        services.settings.add(config)
        await services.fleet.add(config, paused: false, watchQueue: keepAwake)
        await services.fleet.refresh(config.serviceLabel, forceRemote: true)
        await sync()
        selectedID = config.serviceLabel
        openAtLoginOnce()
    }

    /// Setup of an isolated runner puts it in the fleet before GitHub confirms it. It is saved at
    /// once too, so a Helmr that quits during that wait adopts or cleans the container at the next
    /// launch. `added` later saves it again, which changes nothing: settings key on the slug.
    /// A runner an earlier setup could not take out again is still in the fleet, paused: it is
    /// resumed, so the setup trying again does not wait on a runner that starts nothing. One with
    /// other settings, such as another engine, is replaced instead, so the fleet runs what is
    /// saved; if it cannot be removed, it is resumed as it is.
    public func setupAdded(_ config: RunnerConfig) async {
        let label = config.serviceLabel
        services.settings.add(config)
        services.settings.setPaused(false, config)
        let fleet = services.fleet
        if let left = await fleet.statuses().first(where: { $0.config.serviceLabel == label })?.config,
           left != config {
            _ = try? await fleet.remove(label, deleteFolder: false)
        }
        if await fleet.statuses().contains(where: { $0.config.serviceLabel == label }) {
            try? await fleet.resume(label)
        } else {
            await fleet.add(config, paused: false, watchQueue: keepAwake)
        }
        await fleet.refresh(label, forceRemote: true)
    }

    /// Setup failed or was cancelled: the runner leaves the fleet and the settings. If the fleet
    /// cannot remove it, it stays stored and paused, so the next launch adopts and cleans it and
    /// Remove can be pressed again; the failure is shown as for any removal.
    /// Returns whether the runner is gone: false when it stays, and a container may still run.
    @discardableResult
    public func setupRemoved(_ config: RunnerConfig) async -> Bool {
        let id = config.serviceLabel
        var finished = false
        services.settings.setPaused(true, config)
        await act(on: id) {
            do {
                _ = try await services.fleet.remove(id, deleteFolder: true)
            } catch let error as SupervisorError {
                services.settings.setRemovalUnfinished(true, config)
                throw error
            }
            services.settings.remove(config)
            finished = true
        }
        return finished
    }

    /// Supervision resumes after a restart only if Helmr opens at login. It is turned on once,
    /// after the first runner; the Settings switch turns it off for good.
    /// Counts as done only once the login item is on: one that macOS refused is tried again
    /// after the next runner.
    private func openAtLoginOnce() {
        guard !services.settings.loginItemRegistered else { return }
        if !services.loginItem.isEnabled, !applyOpenAtLogin(true) { return }
        services.settings.loginItemRegistered = true
    }

    /// The user signed in again: a repair given up on a rejected credential tries again, and
    /// every runner asks GitHub at once.
    public func credentialChanged() async {
        await settingChange?.value
        await services.fleet.credentialChanged()
        await sync()
    }

    // MARK: Updates

    /// Reads the fleet's statuses. Never notifies: the listener does, once per update, so a
    /// change seen here first is not announced twice.
    private func sync() async {
        apply(FleetUpdate(statuses: await services.fleet.statuses(), events: []), notifying: false)
    }

    private func apply(_ update: FleetUpdate, notifying: Bool) {
        var announced: Set<String> = []
        for event in update.events {
            let id = event.config.serviceLabel
            if case .reRegistered(_, let at) = event.event { repairedAt[id] = at }
            if let text = EventText.notification(for: event, formatTime: services.formatTime) {
                announced.insert(id)
                if notify { services.notifier.post(title: text.title, body: text.body) }
            }
        }
        statuses = update.statuses
        rebuild()

        let known = Set(runners.map(\.id))
        repairedAt = repairedAt.filter { known.contains($0.key) }
        if let selectedID, !known.contains(selectedID) { self.selectedID = nil }
        guard notifying else { return }
        for runner in runners {
            let turnedBad = runner.answer.tone == .bad && lastTone[runner.id] != .bad
            if turnedBad, notify, !announced.contains(runner.id) {
                let text = EventText.turnedBad(repo: runner.name, answer: runner.answer)
                services.notifier.post(title: text.title, body: text.body)
            }
            lastTone[runner.id] = runner.answer.tone
        }
        lastTone = lastTone.filter { known.contains($0.key) }
    }

    /// Rebuilds the answers from the statuses held. Cheap, and never touches the network.
    private func rebuild() {
        let now = services.now()
        let onACPower = services.isOnACPower()
        runners = statuses.map { status in
            let id = status.config.serviceLabel
            let context = AnswerContext(
                job: status.job, repairedAt: repairedAt[id], now: now, onACPower: onACPower,
                keepsAwakeOnBattery: keepAwake && allowOnBattery, formatTime: services.formatTime,
                attention: status.attention, processRunning: status.details.pid != nil,
                listenerPolling: status.details.listenerPolling, isolated: status.details.isolated)
            return Runner(status: status, answer: AnswerBuilder.answer(for: status.state, context: context),
                          history: services.history.entries(for: id))
        }
        overall = AnswerBuilder.overall(runners.map { ($0.name, $0.answer) })
        services.sleepGuard.update(
            enabled: keepAwake, allowOnBattery: allowOnBattery,
            busy: statuses.contains { $0.state.isBusy },
            queuedMatchingJobs: statuses.reduce(0) { $0 + $1.queuedMatchingJobs }, now: now)
        scheduleRelease(at: services.sleepGuard.releaseAt)
    }

    /// One timer while keep-awake lingers after a job, none otherwise. When it fires, the
    /// answers are rebuilt and the assertion is released on time, without waiting for the fleet.
    private func scheduleRelease(at date: Date?) {
        guard date != releaseTimerAt else { return }
        releaseTimer?.cancel()
        releaseTimer = nil
        releaseTimerAt = date
        guard let date else { return }
        releaseTimer = services.scheduler.schedule(at: date) { [weak self] in
            guard let self else { return }
            releaseTimer = nil
            releaseTimerAt = nil
            rebuild()
        }
    }

    // MARK: Actions

    /// Runs one action for a runner. A second action for the same runner is ignored meanwhile.
    private func act(on id: String, _ work: () async throws -> Void) async {
        guard !busyActions.contains(id) else { return }
        busyActions.insert(id)
        actionError = nil
        do {
            try await work()
        } catch {
            actionError = Self.describe(error)
        }
        busyActions.remove(id)
        await sync()
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case ServiceError.launchctl(let detail): "macOS refused: \(detail)"
        case ServiceError.notHelmrs(let folder): ServiceError.notHelmrsMessage(folder)
        case SupervisorError.removalUnfinished(let detail):
            "Helmr could not finish removing this runner from this Mac: \(detail) It stays paused. \(finishRemoval)"
        case let error as GitHubError: error.explanation
        default: error.localizedDescription
        }
    }

    private func config(_ id: String) -> RunnerConfig? {
        statuses.first { $0.config.serviceLabel == id }?.config
    }

    public func pause(_ id: String) async {
        guard let config = config(id) else { return }
        await act(on: id) {
            // Remember the intent first: a pause that fails is retried by the supervisor.
            services.settings.setPaused(true, config)
            try await services.fleet.pause(id)
        }
    }

    private static let finishRemoval = "Press Remove again to finish."

    public func resume(_ id: String) async {
        guard let config = config(id) else { return }
        // GitHub was told this runner is gone: starting it would only register it again.
        guard !services.settings.unfinishedRemovals.contains(id) else {
            actionError = "Helmr has not finished removing this runner. \(Self.finishRemoval)"
            return
        }
        await act(on: id) {
            try await services.fleet.resume(id)
            services.settings.setPaused(false, config)
        }
    }

    public func reRegister(_ id: String) async {
        await act(on: id) { await services.fleet.reRegister(id) }
    }

    public func remove(_ id: String, deleteFolder: Bool) async {
        guard let config = config(id) else { return }
        var outcome: GitHubRemoval?
        await act(on: id) {
            // Paused first: a removal that fails leaves the runner listed and paused, also
            // after a relaunch, and Remove can be pressed again.
            services.settings.setPaused(true, config)
            do {
                outcome = try await services.fleet.remove(id, deleteFolder: deleteFolder)
            } catch let error as SupervisorError {
                // GitHub was asked already: the runner must never start again, not even by Resume.
                services.settings.setRemovalUnfinished(true, config)
                throw error
            }
            services.settings.remove(config)
        }
        guard actionError == nil else { return }
        switch outcome {
        case .notTold:
            actionError = "GitHub could not be told, so \(config.runnerName) may still be listed there as offline. "
                + "Remove it on the repository’s runner settings page."
        case .otherRunnerKept:
            actionError = "GitHub lists a runner named \(config.runnerName) that may belong to another Mac, so Helmr left it there. "
                + "If it is this Mac’s, remove it on the repository’s runner settings page."
        case .deregistered, nil:
            break
        }
    }

    public func perform(_ fix: FixAction, for id: String) async {
        switch fix {
        case .signInAgain: onSignIn?()
        case .retry: await reRegister(id)
        case .start, .resume: await resume(id)
        // The isolated runner's Try Again starts its engine first.
        case .startEngine: await reRegister(id)
        case .installEngine(let engine): services.open(engine.installURL)
        case .openForkSettings:
            if let config = config(id) { services.open(config.repoURL.appendingPathComponent("settings/actions")) }
        case .keepAwakeOnBattery:
            allowOnBattery = true
            keepAwake = true
        case .explainPublicBlock: onExplainPublicBlock?()
        case .checkAgain:
            await act(on: id) { await services.fleet.refresh(id, forceRemote: true) }
        case .showHistory:
            // The repair is acknowledged: its notice goes and Details open. The page's Recent
            // list already records it.
            repairedAt[id] = nil
            selectedID = id
            detailsOpen = true
            rebuild()
        }
    }

    /// The Settings switch. The user's choice is final: Helmr never turns it on by itself
    /// afterwards, even if its own first try was refused.
    public func setOpenAtLogin(_ enabled: Bool) {
        services.settings.loginItemRegistered = true
        applyOpenAtLogin(enabled)
    }

    /// Returns false when macOS refused the change.
    @discardableResult
    private func applyOpenAtLogin(_ enabled: Bool) -> Bool {
        defer { openAtLogin = services.loginItem.isEnabled }
        do {
            try services.loginItem.setEnabled(enabled)
            return true
        } catch {
            actionError = "macOS did not change the login item: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: Links

    public func openJob(_ runner: Runner) {
        if let url = runner.status.job?.url { services.open(url) }
    }
    public func openRepository(_ runner: Runner) {
        services.open(runner.status.config.repoURL)
    }
    public func openRunnerSettings(_ runner: Runner) {
        services.open(runner.status.config.repoURL.appendingPathComponent("settings/actions/runners"))
    }
    public func open(_ entry: HistoryEntry) {
        if let url = entry.url { services.open(url) }
    }
    public func revealRunnerLog(_ runner: Runner) {
        services.reveal([services.paths.diagDir(runner.status.config)])
    }
    /// An isolated runner keeps its container's output in `container.log`, not in `_diag`.
    public func revealContainerLog(_ runner: Runner) {
        services.reveal([services.paths.containerLog(runner.status.config)])
    }
    public func revealServiceLog(_ runner: Runner) {
        services.reveal([services.paths.logDir(runner.status.config)])
    }
    /// Settings' logs link: the service-log folders of the runners Helmr manages, or Helmr's own
    /// folder while there are none.
    public func revealServiceLogs() {
        let folders = statuses.map { services.paths.logDir($0.config) }
        services.reveal(folders.isEmpty ? [services.paths.helmrDir] : folders)
    }
}
