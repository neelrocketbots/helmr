import Foundation

public struct RunnerStatus: Sendable, Equatable {
    public var config: RunnerConfig
    public var state: RunnerState
    /// The job running right now, with its page on GitHub.
    public var job: JobLink?
    /// When the fleet saw the running job start. Nil when no job runs, and when Helmr attached
    /// to a log in which the job was already running.
    public var jobStartedAt: Date?
    public var queuedMatchingJobs: Int
    public var checkedAt: Date
    /// Set exactly when `state` is `needsAttention`.
    public var attention: AttentionKind?
    public var details: RunnerDetails
    /// The version of GitHub's runner in this runner's folder.
    public var runnerVersion: String?
    /// When the runner's service process started.
    public var processStartedAt: Date?

    public init(config: RunnerConfig, state: RunnerState, job: JobLink? = nil, jobStartedAt: Date? = nil,
                queuedMatchingJobs: Int = 0, checkedAt: Date, attention: AttentionKind? = nil,
                details: RunnerDetails = .empty, runnerVersion: String? = nil, processStartedAt: Date? = nil) {
        self.config = config
        self.state = state
        self.job = job
        self.jobStartedAt = jobStartedAt
        self.queuedMatchingJobs = queuedMatchingJobs
        self.checkedAt = checkedAt
        self.attention = attention
        self.details = details
        self.runnerVersion = runnerVersion
        self.processStartedAt = processStartedAt
    }
}

public struct RunnerEvent: Sendable, Equatable {
    public var config: RunnerConfig
    public var event: SupervisorEvent

    public init(config: RunnerConfig, event: SupervisorEvent) {
        self.config = config
        self.event = event
    }
}

public struct FleetUpdate: Sendable, Equatable {
    public var statuses: [RunnerStatus]
    /// Things that just happened. Each is delivered once.
    public var events: [RunnerEvent]

    public init(statuses: [RunnerStatus], events: [RunnerEvent]) {
        self.statuses = statuses
        self.events = events
    }
}

public struct FleetEnvironment: Sendable {
    public var paths: HelmrPaths
    public var service: any ServiceControlling
    public var registrar: any Registering
    public var history: HistoryStore
    public var makeGitHub: @Sendable (RunnerConfig) -> any GitHubAPI
    public var now: @Sendable () -> Date
    /// False in unit tests that drive `refresh` by hand.
    public var watchEvents: Bool
    /// The engine an isolated runner's settings name.
    public var makeEngine: @Sendable (IsolatedSettings) -> any ContainerEngine
    /// Shared by every isolated runner, and by setup, so an image is built once.
    public var images: ImageBuilds
    /// The Containerfile in Helmr's resources.
    public var containerfile: String?
    /// Whether a runner label belongs to a runner Helmr stores. An isolated runner's image sweep
    /// deletes the exited containers of runners it does not. By default every label does.
    public var isStoredRunner: @Sendable (String) -> Bool
    /// How large a host runner's work folder may grow before Helmr empties it between jobs.
    /// nil means never.
    public var workFolderLimit: @Sendable () -> Int64?

    public init(paths: HelmrPaths, service: any ServiceControlling, registrar: any Registering,
                history: HistoryStore, makeGitHub: @escaping @Sendable (RunnerConfig) -> any GitHubAPI,
                now: @escaping @Sendable () -> Date = { Date() }, watchEvents: Bool = true,
                makeEngine: @escaping @Sendable (IsolatedSettings) -> any ContainerEngine = { EngineDetector().engine(for: $0) },
                images: ImageBuilds? = nil, containerfile: String? = RunnerImage.bundledContainerfile(),
                isStoredRunner: @escaping @Sendable (String) -> Bool = { _ in true },
                workFolderLimit: @escaping @Sendable () -> Int64? = { nil }) {
        self.workFolderLimit = workFolderLimit
        self.isStoredRunner = isStoredRunner
        self.makeEngine = makeEngine
        self.images = images ?? ImageBuilds(contextRoot: paths.imageContextDir)
        self.containerfile = containerfile
        self.paths = paths
        self.service = service
        self.registrar = registrar
        self.history = history
        self.makeGitHub = makeGitHub
        self.now = now
        self.watchEvents = watchEvents
    }
}

/// Owns one supervisor per runner, reacts to process and log events, and publishes statuses.
///
/// Refreshes of one runner run one at a time: an actor lets other calls in at every `await`,
/// and a process exit, a log change and the timer can all ask at once. Pause and Remove do not
/// wait their turn, so the user's intent reaches the supervisor at once.
public actor Fleet {
    /// The supervisor reads the log through this; the fleet's tailer writes it before each tick.
    private final class LogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var snapshot = LogSnapshot.empty
        var value: LogSnapshot {
            get { lock.withLock { snapshot } }
            set { lock.withLock { snapshot = newValue } }
        }
    }

    /// Subscribers register here without waiting for the actor, so a caller of `updates()` hears
    /// every update published after the call returns.
    private final class Subscribers: @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [UUID: AsyncStream<FleetUpdate>.Continuation] = [:]
        var all: [AsyncStream<FleetUpdate>.Continuation] { lock.withLock { Array(continuations.values) } }
        func add(_ continuation: AsyncStream<FleetUpdate>.Continuation, id: UUID) {
            lock.withLock { continuations[id] = continuation }
        }
        func remove(_ id: UUID) {
            _ = lock.withLock { continuations.removeValue(forKey: id) }
        }
    }

    /// Where a runner's events come from: the listener's log on this Mac, or a container's output.
    private enum LogSource {
        case file(LogTailer)
        case console(ConsoleFeed)

        func poll() -> (snapshot: LogSnapshot, events: [RunnerLogEvent]) {
            switch self {
            case .file(let tailer): tailer.poll()
            case .console(let feed): feed.poll()
            }
        }

        var currentFile: URL? {
            if case .file(let tailer) = self { tailer.currentFile } else { nil }
        }
    }

    /// What a refresh asks of the supervisor.
    private enum Check {
        case tick(forceRemote: Bool)
        /// The menu's "Re-register Now". Its snapshot carries the repair's events.
        case reRegister
    }

    /// Only ever touched on the actor.
    private final class Entry {
        let config: RunnerConfig
        let github: any GitHubAPI
        let supervisor: any RunnerSupervising
        let log: LogSource
        let logBox: LogBox
        let processWatcher = ProcessWatcher()
        var folderWatcher: FileWatcher?
        var fileWatcher: FileWatcher?
        var watchedFile: URL?
        var watchedPid: Int?
        var logRefreshPending = false
        /// A refresh of this runner is running; others wait in `turnWaiters`.
        var refreshing = false
        var turnWaiters: [CheckedContinuation<Void, Never>] = []
        var status: RunnerStatus
        /// The pid `processStartedAt` was read for. It is read again only when the pid changes.
        var factsPid: Int?
        var factsRead = false
        var processStartedAt: Date?

        init(config: RunnerConfig, github: any GitHubAPI, supervisor: any RunnerSupervising, log: LogSource,
             logBox: LogBox, status: RunnerStatus) {
            self.config = config
            self.github = github
            self.supervisor = supervisor
            self.log = log
            self.logBox = logBox
            self.status = status
        }

        func cancelWatchers() {
            processWatcher.cancel()
            folderWatcher?.cancel()
            fileWatcher?.cancel()
        }
    }

    /// What ends each isolated runner's engine CLIs, reachable without waiting for the actor.
    private final class Detachers: @unchecked Sendable {
        private let lock = NSLock()
        private var byLabel: [String: @Sendable () -> Void] = [:]
        var all: [@Sendable () -> Void] { lock.withLock { Array(byLabel.values) } }
        func set(_ label: String, _ detach: (@Sendable () -> Void)?) { lock.withLock { byLabel[label] = detach } }
    }

    private let environment: FleetEnvironment
    private let detachers = Detachers()
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private let subscribers = Subscribers()
    private var sleeper: Task<Void, Never>?
    /// The wait `run()` is sleeping out right now; 0 while it is not sleeping.
    private var currentWait: TimeInterval = 0

    /// The wait `run()` is sleeping out, or nil. Lets tests see the timer settle.
    var sleepingFor: TimeInterval? { currentWait > 0 ? currentWait : nil }

    public init(_ environment: FleetEnvironment) {
        self.environment = environment
    }

    // MARK: Runners

    public func add(_ config: RunnerConfig, paused: Bool, watchQueue: Bool) {
        let label = config.serviceLabel
        guard entries[label] == nil else { return }
        let github = environment.makeGitHub(config)
        let logBox = LogBox()
        let supervisor: any RunnerSupervising
        let log: LogSource
        switch config.kind {
        case .host:
            supervisor = Supervisor(
                config: config, paths: environment.paths, github: github, service: environment.service,
                registrar: environment.registrar, userStopped: paused, watchQueue: watchQueue,
                readLog: { _ in logBox.value }, workFolderLimit: environment.workFolderLimit,
                now: environment.now)
            log = .file(LogTailer(diagDir: environment.paths.diagDir(config)))
        case .isolated(let settings):
            let feed = ConsoleFeed(file: environment.paths.containerLog(config),
                                   previousFile: environment.paths.previousContainerLog(config), now: environment.now)
            if environment.watchEvents {
                feed.onChange { [weak self] in Task { await self?.logChanged(label) } }
            }
            let isolated = IsolatedSupervisor(
                config: config, paths: environment.paths, github: github, engine: environment.makeEngine(settings),
                images: environment.images, containerfile: environment.containerfile, feed: feed,
                userStopped: paused, watchQueue: watchQueue,
                wake: { [weak self] delay in Task { await self?.checkSoon(label, after: delay) } },
                now: environment.now, isStoredRunner: environment.isStoredRunner)
            detachers.set(label) { isolated.detachAll() }
            supervisor = isolated
            log = .console(feed)
        }
        entries[label] = Entry(
            config: config, github: github, supervisor: supervisor, log: log, logBox: logBox,
            status: RunnerStatus(config: config, state: paused ? .stopped : .connecting, job: nil,
                                 jobStartedAt: nil, queuedMatchingJobs: 0, checkedAt: environment.now()))
        order.append(label)
    }

    /// An isolated runner asks to be checked: its container ended, its image is ready, or its
    /// new container's time to connect is up.
    private func checkSoon(_ label: String, after delay: TimeInterval) {
        guard environment.watchEvents else { return }
        Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await self?.refresh(label)
        }
    }

    public func statuses() -> [RunnerStatus] {
        order.compactMap { entries[$0]?.status }
    }

    public func setWatchQueue(_ value: Bool) async {
        for entry in entries.values { await entry.supervisor.setWatchQueue(value) }
    }

    // MARK: Refreshing

    public func refreshAll(forceRemote: Bool = false) async {
        for label in order { await refresh(label, forceRemote: forceRemote) }
    }

    public func refresh(_ label: String, forceRemote: Bool = false) async {
        await check(label, .tick(forceRemote: forceRemote))
    }

    private func check(_ label: String, _ check: Check) async {
        guard let entry = entries[label] else { return }
        await acquireTurn(entry)
        defer { releaseTurn(entry) }
        guard entries[label] === entry else { return } // removed while it waited
        await process(entry, reading: entry.log.poll(), check: check)
    }

    private func acquireTurn(_ entry: Entry) async {
        while entry.refreshing {
            await withCheckedContinuation { entry.turnWaiters.append($0) }
        }
        entry.refreshing = true
    }

    private func releaseTurn(_ entry: Entry) {
        entry.refreshing = false
        let waiters = entry.turnWaiters
        entry.turnWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Runs only while holding the entry's turn.
    private func process(_ entry: Entry, reading: (snapshot: LogSnapshot, events: [RunnerLogEvent]),
                         check: Check) async {
        let label = entry.config.serviceLabel
        entry.logBox.value = reading.snapshot

        for event in reading.events {
            switch event {
            case .jobStarted:
                entry.status.jobStartedAt = environment.now()
                entry.status.job = (try? await entry.github.currentJob(runnerName: entry.config.runnerName)) ?? nil
            case .jobCompleted(let name, let result):
                let succeeded = result == "Succeeded"
                let finishedAt = environment.now()
                environment.history.append(HistoryEntry(
                    date: finishedAt, kind: succeeded ? .jobSucceeded : .jobFailed,
                    text: "\(name) \(result.lowercased())", url: entry.status.job?.url,
                    duration: entry.status.jobStartedAt.map { finishedAt.timeIntervalSince($0) }), for: label)
                entry.status.job = nil
                entry.status.jobStartedAt = nil
            default:
                break
            }
        }

        // GitHub may still say "online" for a runner whose registration was just deleted: ask it now.
        let deletedNow = reading.events.contains(.registrationDeleted)
        let snapshot = switch check {
        case .tick(let forceRemote): await entry.supervisor.tick(forceRemote: forceRemote || deletedNow)
        case .reRegister: await entry.supervisor.reRegisterNow()
        }
        guard entries[label] === entry else { return } // removed while we were waiting

        var job = entry.status.job
        var jobStartedAt = entry.status.jobStartedAt
        if snapshot.state.isBusy, job == nil {
            // GitHub can assign the job a moment after the log line appears.
            job = (try? await entry.github.currentJob(runnerName: entry.config.runnerName)) ?? nil
            guard entries[label] === entry else { return }
        } else if !snapshot.state.isBusy, reading.snapshot.currentJob == nil {
            job = nil
            jobStartedAt = nil
        }

        for event in snapshot.events {
            environment.history.append(Self.historyEntry(for: event, at: environment.now()), for: label)
        }
        var details = snapshot.details
        details.logLine = reading.snapshot.lastProblem
        details.listenerPolling = reading.snapshot.isPolling(at: environment.now())
        let pid = details.pid
        if !entry.factsRead || pid != entry.factsPid {
            entry.factsRead = true
            entry.factsPid = pid
            entry.processStartedAt = pid.flatMap { ProcessStart.date(pid: $0) }
        }
        // Read every time: the runner updates itself while `runsvc.sh`, and so the pid, stays.
        // An isolated runner's version is its image's.
        let runnerVersion = details.isolated.map { $0.imageTag.flatMap(RunnerImage.runnerVersion(fromTag:)) }
            ?? RunnerVersionReader.version(root: environment.paths.runnerRoot(entry.config))
        entry.status = RunnerStatus(
            config: entry.config, state: snapshot.state, job: job, jobStartedAt: jobStartedAt,
            queuedMatchingJobs: snapshot.queuedMatchingJobs, checkedAt: snapshot.checkedAt,
            attention: snapshot.attention, details: details,
            runnerVersion: runnerVersion, processStartedAt: entry.processStartedAt)

        if environment.watchEvents { armWatchers(entry, pid: pid) }
        publish(snapshot.events.map { RunnerEvent(config: entry.config, event: $0) })

        // A runner just turned unhealthy: do not sleep through its 60-second checks.
        if Self.interval(for: statuses().map(\.state)) < currentWait { sleeper?.cancel() }
    }

    static func historyEntry(for event: SupervisorEvent, at date: Date) -> HistoryEntry {
        switch event {
        case .reRegistered:
            HistoryEntry(date: date, kind: .repaired, text: "Re-registered by Helmr")
        case .sessionCreateRemoved:
            HistoryEntry(date: date, kind: .repaired, text: "Removed SessionCreate from the service")
        case .reRegistrationFailed(let message):
            HistoryEntry(date: date, kind: .problem, text: "Could not re-register: \(message)")
        case .repositoryBecamePublic:
            HistoryEntry(date: date, kind: .problem, text: "Stopped: the repository became public")
        case .jobStoppedAtTimeLimit:
            HistoryEntry(date: date, kind: .problem, text: "Stopped a job that ran past 6 hours")
        case .containerStoppedDuringJob:
            HistoryEntry(date: date, kind: .problem, text: "A container stopped during a job")
        case .workFolderCleaned(let bytes):
            HistoryEntry(date: date, kind: .repaired,
                         text: "Cleaned the work folder (\(String(format: "%.1f GB", Double(bytes) / 1e9)))")
        }
    }

    // MARK: Events

    /// `pid` is the service's process as the supervisor last read it from launchd.
    private func armWatchers(_ entry: Entry, pid: Int?) {
        guard case .file(let tailer) = entry.log else { return } // a container's output calls in itself
        let label = entry.config.serviceLabel
        let logChanged: @Sendable () -> Void = { [weak self] in Task { await self?.logChanged(label) } }
        // A dead runner must not wait for the next timed check to be noticed.
        let processExited: @Sendable () -> Void = { [weak self] in
            Task { await self?.refresh(label, forceRemote: true) }
        }

        if entry.folderWatcher == nil {
            entry.folderWatcher = FileWatcher(url: environment.paths.diagDir(entry.config), onChange: logChanged)
        }
        if tailer.currentFile != entry.watchedFile {
            entry.fileWatcher?.cancel()
            entry.watchedFile = tailer.currentFile
            entry.fileWatcher = entry.watchedFile.flatMap { FileWatcher(url: $0, onChange: logChanged) }
        }
        // Re-arm only for a new pid: a pid that is already gone reports its exit at once.
        if pid != entry.watchedPid {
            entry.watchedPid = pid
            if let pid {
                entry.processWatcher.watch(pid: pid, onExit: processExited)
            } else {
                entry.processWatcher.cancel()
            }
        }
    }

    /// The listener writes many lines Helmr ignores. Wait for the burst to end, then look once.
    private func logChanged(_ label: String) async {
        guard let entry = entries[label], !entry.logRefreshPending else { return }
        entry.logRefreshPending = true
        try? await Task.sleep(for: .milliseconds(500))
        entry.logRefreshPending = false
        guard entries[label] === entry else { return }
        await acquireTurn(entry)
        defer { releaseTurn(entry) }
        guard entries[label] === entry else { return }
        let reading = entry.log.poll()
        // Nothing Helmr knows: no event, the same file, no new error line for Details, and no
        // change in whether the listener's requests are getting through.
        if reading.events.isEmpty, entry.log.currentFile == entry.watchedFile,
           reading.snapshot.lastProblem == entry.status.details.logLine,
           reading.snapshot.isPolling(at: environment.now()) == entry.status.details.listenerPolling { return }
        await process(entry, reading: reading, check: .tick(forceRemote: false))
    }

    // MARK: Subscribers

    /// Subscribed when it returns: nothing published afterwards is missed.
    public nonisolated func updates() -> AsyncStream<FleetUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<FleetUpdate>.makeStream()
        let subscribers = subscribers
        continuation.onTermination = { _ in subscribers.remove(id) }
        subscribers.add(continuation, id: id)
        return stream
    }

    private func publish(_ events: [RunnerEvent]) {
        let update = FleetUpdate(statuses: statuses(), events: events)
        for subscriber in subscribers.all { subscriber.yield(update) }
    }

    // MARK: Controls

    public func pause(_ label: String) async throws {
        guard let entry = entries[label] else { return }
        try await entry.supervisor.stop()
        await refresh(label)
    }

    /// Helmr is quitting: ends the engine CLIs Helmr reads isolated runners' containers through,
    /// so none outlives Helmr. No container is stopped: a relaunched Helmr finds them again.
    /// Synchronous and callable from any thread, for `applicationWillTerminate`.
    public nonisolated func detachContainers() {
        for detach in detachers.all { detach() }
    }

    public func resume(_ label: String) async throws {
        guard let entry = entries[label] else { return }
        try await entry.supervisor.start()
        await refresh(label, forceRemote: true)
    }

    /// The user signed in again: repairs given up on a rejected credential may try again, and
    /// every runner asks GitHub at once.
    public func credentialChanged() async {
        for label in order {
            await entries[label]?.supervisor.credentialChanged()
        }
        await refreshAll(forceRemote: true)
    }

    /// Waits for a refresh in progress, so the request is not refused for it.
    public func reRegister(_ label: String) async {
        await check(label, .reRegister)
    }

    /// Returns what GitHub was told, or nil for an unknown runner. When the removal throws, the
    /// runner stays in the fleet, paused or with its removal unfinished, and its status is read again.
    public func remove(_ label: String, deleteFolder: Bool) async throws -> GitHubRemoval? {
        guard let entry = entries[label] else { return nil }
        let outcome: GitHubRemoval
        do {
            outcome = try await entry.supervisor.remove(deleteFolder: deleteFolder)
        } catch {
            await refresh(label)
            throw error
        }
        entry.cancelWatchers()
        detachers.set(label, nil)
        entries[label] = nil
        order.removeAll { $0 == label }
        environment.history.forget(label)
        publish([])
        return outcome
    }

    /// Removes an isolated runner the fleet does not supervise, as Remove would: stops and
    /// deletes the containers labelled with it, and deletes on GitHub the registration Helmr
    /// issued for it. Its folder and logs stay: a host runner for the same repository (one that
    /// Helmr 0.7.0 added) uses them, and its supervision is not touched.
    /// True only when GitHub was told (or listed a runner Helmr did not issue) and no container
    /// labelled with the runner is left. Refuses a runner the fleet supervises as isolated.
    /// Nobody confirmed this removal, so it never stops a job: unless GitHub answers that no
    /// runner with this name is busy, it touches nothing and returns false, for the next launch.
    public func cleanUpUnsupervised(_ config: RunnerConfig) async -> Bool {
        guard let settings = config.isolated, entries[config.serviceLabel]?.config.isolated == nil else { return false }
        let github = environment.makeGitHub(config)
        do {
            if let listed = try await github.runner(named: config.runnerName), listed.busy { return false }
        } catch {
            return false
        }
        let engine = environment.makeEngine(settings)
        // Never ticked, so it starts nothing; the console stays in memory, off the shared log folder.
        let supervisor = IsolatedSupervisor(
            config: config, paths: environment.paths, github: github, engine: engine,
            images: environment.images, containerfile: environment.containerfile, feed: ConsoleFeed(),
            userStopped: true, watchQueue: false, now: environment.now, isStoredRunner: environment.isStoredRunner)
        guard let outcome = try? await supervisor.remove(deleteFolder: false), outcome != .notTold,
              let left = try? await engine.containers(labelled: config.serviceLabel)
        else { return false }
        return left.isEmpty
    }

    // MARK: The one timer

    /// 300 seconds while every runner is healthy, 60 while any is not.
    public static func interval(for states: [RunnerState]) -> TimeInterval {
        states.map { Supervisor.interval(after: $0) }.min() ?? Supervisor.healthyInterval
    }

    /// Runs until the surrounding task is cancelled.
    public func run() async {
        await refreshAll(forceRemote: true)
        while !Task.isCancelled {
            let wait = Self.interval(for: statuses().map(\.state))
            currentWait = wait
            let sleeper = Task {
                // The tolerance lets macOS batch this wake-up with others. The suspending clock
                // stands still while the Mac sleeps, so this does not fire at wake: the app's
                // wake handler makes that one check, once the network is back.
                _ = try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait / 10), clock: .suspending)
            }
            self.sleeper = sleeper
            await withTaskCancellationHandler {
                await sleeper.value
            } onCancel: {
                sleeper.cancel()
            }
            currentWait = 0
            if Task.isCancelled { break }
            await refreshAll()
        }
    }
}
