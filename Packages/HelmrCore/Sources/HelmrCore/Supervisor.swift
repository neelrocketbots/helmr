import Foundation

public enum SupervisorEvent: Equatable, Sendable {
    case reRegistered(lostAt: Date, at: Date)
    case reRegistrationFailed(String)
    case repositoryBecamePublic
    case sessionCreateRemoved
    /// An isolated runner's container ran past GitHub's 6-hour job limit and Helmr stopped it.
    case jobStoppedAtTimeLimit
    /// An isolated runner's container stopped during a job, so GitHub holds the runner's name
    /// until it gives up on that job. Recorded once per registration.
    case containerStoppedDuringJob
    /// A host runner's work folder passed the size limit, so Helmr emptied it between jobs.
    case workFolderCleaned(bytes: Int64)
}

/// What GitHub was told when Helmr removed a runner.
public enum GitHubRemoval: Sendable, Equatable {
    /// GitHub no longer lists the runner: Helmr deleted it there, or it was not listed.
    case deregistered
    /// GitHub could not be asked, or refused; the runner may still be listed there, offline.
    case notTold
    /// GitHub lists a runner with this name that Helmr cannot prove is this Mac's. It was left alone.
    case otherRunnerKept
}

public enum SupervisorError: Error, Equatable {
    /// GitHub was asked, but this Mac's registration files could not be deleted. The runner
    /// stays paused and is never started again; Remove can be pressed again to finish.
    case removalUnfinished(String)
}

/// Why a runner needs the user. Decides which fix the panel offers.
public enum AttentionKind: String, Sendable, Equatable {
    /// GitHub rejected Helmr's token.
    case credentialRejected
    /// A paused or public runner could not be unloaded.
    case cannotStopRunner
    /// Re-registration failed three times for another reason.
    case repairFailed
    /// An isolated runner's engine is not running, and Helmr could not start it.
    case engineNotRunning
    /// An isolated runner's engine is not installed any more.
    case engineMissing
    /// An isolated runner's containers failed to connect to GitHub three times in a row.
    case containerFailing
    /// An isolated runner's image did not build.
    case imageBuildFailed
}

/// The facts behind an isolated runner's state, for Details and for its answer.
public struct IsolatedDetails: Sendable, Equatable {
    public var engine: EngineKind
    public var dockerContext: String?
    /// The image the runner's containers start from, once Helmr knows it.
    public var imageTag: String?
    /// The container running now: waiting for a job, or running one.
    public var containerID: String?
    /// How the last container ended, when the engine said.
    public var containerExitCode: Int32?
    /// For a public repository, which fork pull requests need approval. nil for a private one.
    public var forkApproval: ForkApprovalPolicy?
    /// A problem that clears by itself (a failed image rebuild, a stop that did not finish, a clean-up
    /// that failed). Shown in Details; it does not need the user.
    public var passingProblem: String?
    /// No container runs because the last one stopped during a job, and GitHub keeps the runner's
    /// name until it gives up on that job. A wait, not a problem.
    public var waitingForLostJob: Bool

    public init(engine: EngineKind, dockerContext: String? = nil, imageTag: String? = nil, containerID: String? = nil,
                containerExitCode: Int32? = nil, forkApproval: ForkApprovalPolicy? = nil,
                passingProblem: String? = nil, waitingForLostJob: Bool = false) {
        self.passingProblem = passingProblem
        self.waitingForLostJob = waitingForLostJob
        self.engine = engine
        self.dockerContext = dockerContext
        self.imageTag = imageTag
        self.containerID = containerID
        self.containerExitCode = containerExitCode
        self.forkApproval = forkApproval
    }
}

/// The facts behind a runner's state, for the panel's Details section.
public struct RunnerDetails: Sendable, Equatable {
    /// The launchd job's process, when it is running.
    public var pid: Int?
    public var lastExitCode: Int?
    /// Whether launchd has the agent loaded.
    public var loaded: Bool
    /// GitHub's last answer about this runner.
    public var remote: RemoteResult
    public var remoteCheckedAt: Date?
    /// When each re-registration attempt for the current loss was made.
    public var repairAttempts: [Date]
    /// The newest error line in the runner's own log, until it listens again.
    public var logLine: String?
    /// The runner's own log shows it connected and its requests to GitHub getting through.
    public var listenerPolling: Bool
    /// Set for an isolated runner, nil for a runner on this Mac.
    public var isolated: IsolatedDetails?

    public init(pid: Int? = nil, lastExitCode: Int? = nil, loaded: Bool = false, remote: RemoteResult = .notAsked,
                remoteCheckedAt: Date? = nil, repairAttempts: [Date] = [], logLine: String? = nil,
                listenerPolling: Bool = false, isolated: IsolatedDetails? = nil) {
        self.isolated = isolated
        self.logLine = logLine
        self.listenerPolling = listenerPolling
        self.pid = pid
        self.lastExitCode = lastExitCode
        self.loaded = loaded
        self.remote = remote
        self.remoteCheckedAt = remoteCheckedAt
        self.repairAttempts = repairAttempts
    }

    public static let empty = RunnerDetails()
}

public struct Snapshot: Equatable, Sendable {
    public var state: RunnerState
    /// Things that happened during this tick. Each is delivered once.
    public var events: [SupervisorEvent]
    public var queuedMatchingJobs: Int
    public var checkedAt: Date
    /// Set exactly when `state` is `needsAttention`.
    public var attention: AttentionKind?
    public var details: RunnerDetails

    public init(state: RunnerState, events: [SupervisorEvent], queuedMatchingJobs: Int, checkedAt: Date,
                attention: AttentionKind? = nil, details: RunnerDetails = .empty) {
        self.state = state
        self.events = events
        self.queuedMatchingJobs = queuedMatchingJobs
        self.checkedAt = checkedAt
        self.attention = attention
        self.details = details
    }
}

/// Watches one runner and repairs it. All decisions live here; the app only shows them.
///
/// An actor lets other calls in at every `await`, so the user's intent (`userStopped`, `removed`)
/// can change in the middle of a tick. Every step that would start the runner checks it again
/// after each `await`, and the user's Stop or Remove wins.
///
/// A stopped runner has no plist on disk: launchd loads every plist in `~/Library/LaunchAgents`
/// at login, so an unload alone would last only until then. Start writes the plist again.
public actor Supervisor {
    /// How often GitHub is asked while something is wrong or still settling.
    public static let activeInterval = RemoteSchedule.activeInterval
    /// How often GitHub is asked while the runner is healthy.
    public static let healthyInterval = RemoteSchedule.healthyInterval
    /// Waits before the second and third re-registration attempts. The first is immediate.
    public static let retryDelays: [TimeInterval] = [60, 300]

    private let config: RunnerConfig
    private let paths: HelmrPaths
    private let github: any GitHubAPI
    private let service: any ServiceControlling
    private let registrar: any Registering
    private let readLog: @Sendable (URL) -> LogSnapshot
    private let workFolderLimit: @Sendable () -> Int64?
    private let measureWork: @Sendable (URL) -> Int64
    private let now: @Sendable () -> Date

    /// Paused or removed. A removed runner is never touched again; `removed` is cleared only when
    /// the removal fails before GitHub was asked, which leaves the runner paused instead.
    private var intent: UserIntent
    /// Why the last removal could not delete the registration files, after GitHub was asked.
    /// While set, the runner is removed but not finished with: Start throws, Remove finishes it.
    private var unfinishedRemoval: String?
    private var watchQueue: Bool
    private var remote: RemoteResult = .notAsked
    private var schedule = RemoteSchedule()
    private var offlineSince: Date?
    private var lostAt: Date?
    private var attempts = 0
    private var nextAttemptAt: Date?
    private var attention: String?
    private var attentionKind: AttentionKind?
    /// Set during a tick when a paused or public runner could not be stopped.
    private var tickAttention: AttentionKind?
    private var attemptTimes: [Date] = []
    /// The launchd status read most recently. Read once per tick; never a second time for details.
    private var lastStatus = ServiceStatus.notLoaded
    private var blockedPublic = false
    /// `SessionCreate` was removed from the plist; the agent must be reloaded to drop it.
    private var reloadOwed = false
    /// The owed reload has unloaded the agent and still has to load it.
    private var unloadedForReload = false
    /// When the work folder is next measured. nil: at the next idle tick.
    private var nextWorkCheck: Date?
    private var queuedMatching = 0
    private var events: [SupervisorEvent] = []
    /// A tick, `start()` or `remove()` is running. Only one of them runs at a time.
    private let turn = OperationTurn()
    private var last: Snapshot?
    private var lastJob: String?

    /// How many calls wait in `acquire()` for their turn. Lets tests queue a call behind a tick.
    var queuedOperationCount: Int { turn.waiting }

    /// The wait before the next GitHub check, given the state the last tick reported.
    public static func interval(after state: RunnerState?) -> TimeInterval {
        RemoteSchedule.interval(after: state)
    }

    public init(config: RunnerConfig, paths: HelmrPaths, github: any GitHubAPI,
                service: any ServiceControlling, registrar: any Registering,
                userStopped: Bool, watchQueue: Bool,
                readLog: @escaping @Sendable (URL) -> LogSnapshot = RunnerLogReader.snapshot(diagDir:),
                workFolderLimit: @escaping @Sendable () -> Int64? = { nil },
                measureWork: @escaping @Sendable (URL) -> Int64 = WorkFolder.size(of:),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.paths = paths
        self.github = github
        self.service = service
        self.registrar = registrar
        intent = UserIntent(userStopped: userStopped)
        self.watchQueue = watchQueue
        self.readLog = readLog
        self.workFolderLimit = workFolderLimit
        self.measureWork = measureWork
        self.now = now
    }

    public func setWatchQueue(_ value: Bool) {
        watchQueue = value
        if !value { queuedMatching = 0 }
    }

    /// The user paused or removed the runner: nothing may start it.
    private var abandoned: Bool { intent.abandoned }

    /// The last snapshot without its events, which were delivered with it already.
    private func currentSnapshot() -> Snapshot {
        var snapshot = last ?? Snapshot(state: .connecting, events: [], queuedMatchingJobs: queuedMatching,
                                        checkedAt: now())
        snapshot.events = []
        return intent.removed ? Self.asRemoved(snapshot) : snapshot
    }

    /// A removed runner is stopped with its agent unloaded, and needs nothing from the user.
    /// GitHub's last answer and the repair attempts are kept as they were.
    private static func asRemoved(_ snapshot: Snapshot) -> Snapshot {
        var snapshot = snapshot
        snapshot.state = .stopped
        snapshot.attention = nil
        snapshot.details.pid = nil
        snapshot.details.lastExitCode = nil
        snapshot.details.loaded = false
        return snapshot
    }

    // MARK: Tick

    public func tick(forceRemote: Bool = false) async -> Snapshot {
        await run(forceRemote: forceRemote, reRegisterRequested: false)
    }

    /// The menu's "Re-register Now": asks GitHub, then forgets earlier failures and registers
    /// again. Refused, returning the current snapshot, when GitHub cannot be reached, the
    /// repository is public, a job is running, the runner is paused or removed, or another
    /// operation is running. A refused request is not remembered.
    public func reRegisterNow() async -> Snapshot {
        await run(forceRemote: true, reRegisterRequested: true)
    }

    private func run(forceRemote: Bool, reRegisterRequested: Bool) async -> Snapshot {
        // A second call arriving at an `await` of a running tick returns at once.
        if intent.removed || !turn.take() { return currentSnapshot() }
        defer { turn.release() }
        tickAttention = nil

        if let repairs = try? service.repairPlist(config), !repairs.isEmpty {
            if repairs.contains(.sessionCreate) { events.append(.sessionCreateRemoved) }
            reloadOwed = true
        }

        let current = now()
        let log = readLog(paths.diagDir(config))
        // The log knows first when a job starts or ends; GitHub's "busy" would be stale otherwise.
        let jobChanged = log.currentJob != lastJob
        lastJob = log.currentJob
        if schedule.claim(at: current, after: last?.state, force: forceRemote || jobChanged) {
            await refreshRemote()
            schedule.answered(at: current)
        }

        if case .runner(let runner) = remote, !runner.isOnline {
            offlineSince = offlineSince ?? current
        } else {
            offlineSince = nil
        }

        var state: RunnerState
        if blockedPublic {
            state = await keepPublicRunnerStopped()
        } else if intent.userStopped {
            state = await keepPausedRunnerStopped()
        } else if reRegisterRequested, mayReRegisterOnRequest(log: log) {
            resetRetries()
            state = await reRegister(at: current, log: log)
        } else if let attention {
            state = .needsAttention(attention)
        } else {
            state = await resolvedState(log: log, at: current)
            if state == .registrationLost, !abandoned {
                if remote == .missing {
                    state = await reRegister(at: current, log: log)
                } else {
                    schedule.askAtNextTick() // only the log says so: ask GitHub before touching anything
                }
            }
        }

        if reloadOwed, !abandoned, !state.isBusy, !blockedPublic {
            await reloadForRepairedPlist()
        }
        await cleanWorkFolderIfDue(state: state, log: log, at: current)

        var kind: AttentionKind?
        if case .needsAttention = state { kind = tickAttention ?? attentionKind ?? .repairFailed }
        var snapshot = Snapshot(
            state: state, events: events, queuedMatchingJobs: queuedMatching, checkedAt: current,
            attention: kind,
            details: RunnerDetails(pid: lastStatus.pid, lastExitCode: lastStatus.lastExitCode,
                                   loaded: lastStatus.loaded, remote: remote,
                                   remoteCheckedAt: schedule.answeredAt, repairAttempts: attemptTimes))
        if intent.removed { snapshot = Self.asRemoved(snapshot) }
        events = []
        last = snapshot
        return snapshot
    }

    private func resolvedState(log: LogSnapshot, at current: Date) async -> RunnerState {
        if intent.removed { return .stopped }
        let status = await service.status(config)
        lastStatus = status
        return StatusResolver.resolve(
            service: status, log: log, remote: remote,
            userStopped: intent.userStopped, offlineFor: offlineSince.map { current.timeIntervalSince($0) })
    }

    /// Re-register Now acts only on a fresh answer from GitHub, and never during a job.
    private func mayReRegisterOnRequest(log: LogSnapshot) -> Bool {
        guard !abandoned, log.currentJob == nil else { return false }
        switch remote {
        case .missing: return true
        case .runner(let runner): return !runner.busy
        case .failed, .notAsked: return false
        }
    }

    private func refreshRemote() async {
        do {
            if case .isPublic = try await RepositoryCheck.visibility(of: github, readForkPolicy: false) {
                if !blockedPublic {
                    blockedPublic = true
                    events.append(.repositoryBecamePublic)
                }
                return
            }
            blockedPublic = false
            if let runner = try await github.runner(named: config.runnerName) {
                remote = .runner(runner)
                // GitHub lists the runner again, so any repair in progress or given up is moot.
                lostAt = nil
                resetRetries()
            } else {
                remote = .missing
            }
        } catch let error as GitHubError {
            remote = .failed(error)
            return
        } catch {
            remote = .failed(.transport(error.localizedDescription))
            return
        }
        if watchQueue {
            // A token without Actions: read must not hide the runner's own status.
            let labels = (try? await github.queuedJobLabels()) ?? []
            queuedMatching = JobMatcher.matchingCount(labels, satisfied: config.satisfiedLabels)
        }
    }

    /// Uninstalls the agent of a public repository on every tick while it is loaded or its
    /// plist is on disk.
    private func keepPublicRunnerStopped() async -> RunnerState {
        do {
            try await uninstallIfPresent()
            return .blockedPublicRepo
        } catch {
            tickAttention = .cannotStopRunner
            return .needsAttention("Helmr could not stop the runner of this public repository: "
                + Self.describe(error))
        }
    }

    /// Uninstalls the agent of a paused runner on every tick while it is loaded or its plist is
    /// on disk, so a Stop that failed, or a load at login, does not leave it running.
    private func keepPausedRunnerStopped() async -> RunnerState {
        do {
            try await uninstallIfPresent()
            return .stopped
        } catch {
            tickAttention = .cannotStopRunner
            return .needsAttention("Helmr could not stop this paused runner: " + Self.describe(error))
        }
    }

    private func uninstallIfPresent() async throws {
        let status = await service.status(config)
        lastStatus = status
        if status.loaded || service.isInstalled(config) {
            try await service.uninstall(config)
            lastStatus = .notLoaded
        }
    }

    /// Loads the agent unless the user paused or removed the runner, and uninstalls it again if
    /// they did so while the load was under way.
    private func loadHonoringIntent() async throws {
        guard !abandoned else { return }
        try await service.load(config)
        if abandoned { try await service.uninstall(config) }
    }

    /// Finishes the reload owed after repairing the plist (`ServiceControlling.repairPlist`). It stays owed until it succeeds,
    /// unless the plist on disk now runs in another folder: that agent is not Helmr's to reload.
    private func reloadForRepairedPlist() async {
        if LaunchAgentPlist.foreignFolder(at: paths.plistURL(config), runnerRoot: paths.runnerRoot(config)) != nil {
            reloadOwed = false
            unloadedForReload = false
            return
        }
        do {
            if !unloadedForReload {
                guard await service.status(config).loaded else {
                    reloadOwed = false // not running: the next load reads the repaired plist
                    return
                }
                try await service.unload(config)
                unloadedForReload = true
            }
            try await loadHonoringIntent()
            guard !abandoned else { return }
            unloadedForReload = false
            reloadOwed = false
        } catch {
            // Still owed: the next tick tries again.
        }
    }

    /// Empties the runner's `_work` folder when it has grown past the limit. Looks at most once
    /// every `WorkFolder.checkInterval`, and only while the runner is running and idle: the
    /// agent is unloaded for the move, so a job must not be under way. The folder is renamed,
    /// not deleted, so the runner is back within a moment; the old folder is deleted in the
    /// background.
    private func cleanWorkFolderIfDue(state: RunnerState, log: LogSnapshot, at current: Date) async {
        // GitHub's busy flag lags a job's start, so the runner's own log must show no job either.
        guard !abandoned, state == .online, log.currentJob == nil, !blockedPublic, lastStatus.pid != nil,
              let limit = workFolderLimit(), current >= (nextWorkCheck ?? .distantPast) else { return }
        nextWorkCheck = current.addingTimeInterval(WorkFolder.checkInterval)
        let work = paths.workDir(config)
        WorkFolder.deleteLeftovers(beside: work)
        let size = measureWork(work)
        // The measure can take seconds; a job may have started since this tick read the log.
        guard size > limit, readLog(paths.diagDir(config)).currentJob == nil else { return }
        do { try await service.unload(config) } catch { return }
        let moved = try? WorkFolder.moveAside(work)
        // If the load fails, the next tick loads again, as after a plist repair.
        reloadOwed = true
        unloadedForReload = true
        if (try? await loadHonoringIntent()) != nil, !abandoned {
            reloadOwed = false
            unloadedForReload = false
        }
        guard let moved else { return }
        events.append(.workFolderCleaned(bytes: size))
        Task.detached(priority: .background) { try? FileManager.default.removeItem(at: moved) }
    }

    private func reRegister(at current: Date, log: LogSnapshot) async -> RunnerState {
        // Re-register Now on an idle runner GitHub still lists. config.sh will not take a name
        // GitHub lists, so Helmr's own runner (the id in `.runner`) is deleted there first. A
        // runner with this name that is not provably Helmr's is left alone, and so is everything here.
        // The plist on disk must be Helmr's too: this rewrites it, and it may be another tool's.
        if let folder = LaunchAgentPlist.foreignFolder(at: paths.plistURL(config), runnerRoot: paths.runnerRoot(config)) {
            let message = ServiceError.notHelmrsMessage(folder)
            attention = message
            attentionKind = .repairFailed
            return .needsAttention(message)
        }
        var ownListedID: Int?
        if case .runner(let listed) = remote {
            guard listed.id == registrar.registeredAgentID(config) else {
                let message = "Another runner named \(config.runnerName) is registered on GitHub. Remove it in the repository's runner settings, or give this runner another name."
                attention = message
                attentionKind = .repairFailed
                return .needsAttention(message)
            }
            ownListedID = listed.id
        }
        if lostAt == nil {
            lostAt = current
            attemptTimes = []
        }
        if let nextAttemptAt, current < nextAttemptAt { return .registrationLost }
        attempts += 1
        attemptTimes.append(current)
        do {
            if let ownListedID {
                // First, so a failure here changes nothing on this Mac.
                try await github.deleteRunner(id: ownListedID)
                guard !abandoned else { return await resolvedState(log: log, at: current) }
            }
            try await service.unload(config)
            guard !abandoned else { return await resolvedState(log: log, at: current) }
            // The server record is gone, so `config.sh remove` has nothing to remove.
            try registrar.clearLocalRegistration(config)
            let token = try await github.registrationToken()
            guard !abandoned else { return await resolvedState(log: log, at: current) }
            try await registrar.configure(config, registrationToken: token)
            guard !abandoned else { return await resolvedState(log: log, at: current) }
            try service.install(config)
            try await loadHonoringIntent()
            guard !abandoned else { return await resolvedState(log: log, at: current) }
            events.append(.reRegistered(lostAt: lostAt ?? current, at: now()))
            lostAt = nil
            resetRetries()
            remote = .notAsked
            schedule.askAtNextTick()
            // The fresh plist was just loaded, so no reload is owed any more.
            reloadOwed = false
            unloadedForReload = false
            lastStatus = ServiceStatus(loaded: true)
            return .connecting
        } catch {
            let message = Self.describe(error)
            if attempts > Self.retryDelays.count {
                attention = message
                attentionKind = (error as? GitHubError) == .unauthorized ? .credentialRejected : .repairFailed
                events.append(.reRegistrationFailed(message))
                return .needsAttention(message)
            }
            nextAttemptAt = current.addingTimeInterval(Self.retryDelays[attempts - 1])
            return .registrationLost
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case let error as GitHubError: error.explanation
        case RegistrarError.configFailed(let output): "config.sh failed: \(output)"
        case ServiceError.launchctl(let detail): "launchd refused the runner service: \(detail)"
        case ServiceError.notHelmrs(let folder): ServiceError.notHelmrsMessage(folder)
        default: error.localizedDescription
        }
    }

    private func resetRetries() {
        attempts = 0
        nextAttemptAt = nil
        attention = nil
        attentionKind = nil
    }

    /// The user signed in again. A repair given up because GitHub rejected the credential may
    /// try again: the next tick looks afresh and, if the registration is still gone, repairs it.
    /// Waits for a running operation. Starts nothing itself, so a paused or removed runner
    /// stays as it is.
    public func credentialChanged() async {
        guard !intent.removed else { return }
        await turn.acquire()
        defer { turn.release() }
        guard attentionKind == .credentialRejected else { return }
        resetRetries()
        schedule.askAtNextTick()
    }

    // MARK: User actions

    /// Waits for a running tick to finish, then installs and loads the agent.
    /// Does nothing while the repository is public, after `remove()`, or when the user pressed
    /// Stop while this call waited.
    public func start() async throws {
        if let unfinishedRemoval { throw SupervisorError.removalUnfinished(unfinishedRemoval) }
        guard !intent.removed else { return }
        let stopsBefore = intent.stopCount
        await turn.acquire()
        defer { turn.release() }
        guard intent.startStillWanted(stopsBefore: stopsBefore) else { return }
        intent.userStopped = false
        resetRetries()
        schedule.askAtNextTick()
        guard !blockedPublic else { return }
        try service.install(config)
        try await loadHonoringIntent()
        guard !abandoned else { return }
        reloadOwed = false
        unloadedForReload = false
    }

    /// Takes effect at once, even during a tick: that tick sees `userStopped` after its next
    /// `await` and loads nothing. Unloads the agent and deletes its plist, so the runner stays
    /// stopped across a login. When that fails, every later tick tries again.
    public func stop() async throws {
        intent.stop()
        try await service.uninstall(config)
        reloadOwed = false
        unloadedForReload = false
    }

    /// Unloads the agent, deregisters on GitHub when it can, and clears the local registration.
    /// Returns what GitHub was told. Only Helmr's own runner is deleted there: the one whose id
    /// `.runner` records. A runner with this name that is not provably Helmr's is left alone.
    /// After this the supervisor never touches the runner again. When it throws before GitHub
    /// was asked, the runner is paused instead, so it never starts by itself and Remove can be
    /// tried again. When only the local registration could not be cleared, it throws
    /// `SupervisorError.removalUnfinished`: the runner stays removed, and Remove can finish it.
    public func remove(deleteFolder: Bool) async throws -> GitHubRemoval {
        intent.remove() // a Start waiting for its turn gives up, even if this removal fails
        do {
            try await service.uninstall(config)
        } catch {
            removalFailed()
            throw error
        }
        // A tick in the middle of config.sh may have registered the runner again; let it end
        // (it loads nothing now) so the registration it made is deregistered below.
        await turn.acquire()
        defer { turn.release() }
        do {
            if await service.status(config).loaded { try await service.uninstall(config) }
        } catch {
            removalFailed()
            throw error
        }
        // Read before the local registration is cleared: it is what makes a runner Helmr's.
        let ownID = registrar.registeredAgentID(config)
        var outcome = GitHubRemoval.notTold
        do {
            if let runner = try await github.runner(named: config.runnerName) {
                if let ownID, runner.id == ownID {
                    try await github.deleteRunner(id: runner.id)
                    outcome = .deregistered
                } else {
                    outcome = .otherRunnerKept
                }
            } else {
                outcome = .deregistered
            }
        } catch {
            outcome = .notTold
        }
        do {
            try registrar.clearLocalRegistration(config)
        } catch {
            let message = Self.describe(error)
            unfinishedRemoval = message
            throw SupervisorError.removalUnfinished(message)
        }
        unfinishedRemoval = nil
        if deleteFolder {
            try? FileManager.default.removeItem(at: paths.runnerRoot(config))
        }
        return outcome
    }

    /// A removal that failed before GitHub was asked: the runner stays, paused.
    private func removalFailed() {
        intent.removalFailed()
        reloadOwed = false
        unloadedForReload = false
    }
}
