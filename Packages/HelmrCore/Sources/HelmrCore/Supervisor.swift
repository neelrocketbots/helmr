import Foundation

public enum SupervisorEvent: Equatable, Sendable {
    case reRegistered(lostAt: Date, at: Date)
    case reRegistrationFailed(String)
    case repositoryBecamePublic
    case sessionCreateRemoved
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

    public init(pid: Int? = nil, lastExitCode: Int? = nil, loaded: Bool = false, remote: RemoteResult = .notAsked,
                remoteCheckedAt: Date? = nil, repairAttempts: [Date] = [], logLine: String? = nil,
                listenerPolling: Bool = false) {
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
    public static let activeInterval: TimeInterval = 60
    /// How often GitHub is asked while the runner is healthy.
    public static let healthyInterval: TimeInterval = 300
    /// Waits before the second and third re-registration attempts. The first is immediate.
    public static let retryDelays: [TimeInterval] = [60, 300]

    private let config: RunnerConfig
    private let paths: HelmrPaths
    private let github: any GitHubAPI
    private let service: any ServiceControlling
    private let registrar: any Registering
    private let readLog: @Sendable (URL) -> LogSnapshot
    private let now: @Sendable () -> Date

    private var userStopped: Bool
    /// Counts calls to `stop()`. A `start()` that waited for its turn gives up if a Stop came
    /// in meanwhile, so the user's last action wins.
    private var stopCount = 0
    /// Set by `remove()`: a removed runner is never touched again. Cleared only when the removal
    /// fails before GitHub was asked, which leaves the runner paused instead.
    private var removed = false
    /// Why the last removal could not delete the registration files, after GitHub was asked.
    /// While set, the runner is removed but not finished with: Start throws, Remove finishes it.
    private var unfinishedRemoval: String?
    private var watchQueue: Bool
    private var remote: RemoteResult = .notAsked
    private var lastRemoteCheck: Date?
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
    private var remoteAnsweredAt: Date?
    private var blockedPublic = false
    /// `SessionCreate` was removed from the plist; the agent must be reloaded to drop it.
    private var reloadOwed = false
    /// The owed reload has unloaded the agent and still has to load it.
    private var unloadedForReload = false
    private var queuedMatching = 0
    private var events: [SupervisorEvent] = []
    /// A tick, `start()` or `remove()` is running. Only one of them runs at a time.
    private var working = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var last: Snapshot?
    private var lastJob: String?

    /// How many calls wait in `acquire()` for their turn. Lets tests queue a call behind a tick.
    var queuedOperationCount: Int { idleWaiters.count }

    /// The wait before the next GitHub check, given the state the last tick reported.
    public static func interval(after state: RunnerState?) -> TimeInterval {
        switch state {
        case .online, .busy, .stopped, .blockedPublicRepo: healthyInterval
        default: activeInterval
        }
    }

    public init(config: RunnerConfig, paths: HelmrPaths, github: any GitHubAPI,
                service: any ServiceControlling, registrar: any Registering,
                userStopped: Bool, watchQueue: Bool,
                readLog: @escaping @Sendable (URL) -> LogSnapshot = RunnerLogReader.snapshot(diagDir:),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.paths = paths
        self.github = github
        self.service = service
        self.registrar = registrar
        self.userStopped = userStopped
        self.watchQueue = watchQueue
        self.readLog = readLog
        self.now = now
    }

    public func setWatchQueue(_ value: Bool) {
        watchQueue = value
        if !value { queuedMatching = 0 }
    }

    /// The user paused or removed the runner: nothing may start it.
    private var abandoned: Bool { userStopped || removed }

    // MARK: One operation at a time

    /// Waits until no tick, start or removal is running, then claims the turn.
    private func acquire() async {
        while working {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
        working = true
    }

    private func release() {
        working = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// The last snapshot without its events, which were delivered with it already.
    private func currentSnapshot() -> Snapshot {
        var snapshot = last ?? Snapshot(state: .connecting, events: [], queuedMatchingJobs: queuedMatching,
                                        checkedAt: now())
        snapshot.events = []
        return removed ? Self.asRemoved(snapshot) : snapshot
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
        if working || removed { return currentSnapshot() }
        working = true
        defer { release() }
        tickAttention = nil

        if (try? service.repairSessionCreate(config)) == true {
            events.append(.sessionCreateRemoved)
            reloadOwed = true
        }

        let current = now()
        let log = readLog(paths.diagDir(config))
        // The log knows first when a job starts or ends; GitHub's "busy" would be stale otherwise.
        let jobChanged = log.currentJob != lastJob
        lastJob = log.currentJob
        let interval = Self.interval(after: last?.state)
        let due = lastRemoteCheck.map { current.timeIntervalSince($0) >= interval } ?? true
        if forceRemote || jobChanged || due {
            lastRemoteCheck = current
            await refreshRemote()
            remoteAnsweredAt = current
        }

        if case .runner(let runner) = remote, !runner.isOnline {
            offlineSince = offlineSince ?? current
        } else {
            offlineSince = nil
        }

        var state: RunnerState
        if blockedPublic {
            state = await keepPublicRunnerStopped()
        } else if userStopped {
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
                    lastRemoteCheck = nil // only the log says so: ask GitHub before touching anything
                }
            }
        }

        if reloadOwed, !abandoned, !state.isBusy, !blockedPublic {
            await reloadForRepairedPlist()
        }

        var kind: AttentionKind?
        if case .needsAttention = state { kind = tickAttention ?? attentionKind ?? .repairFailed }
        var snapshot = Snapshot(
            state: state, events: events, queuedMatchingJobs: queuedMatching, checkedAt: current,
            attention: kind,
            details: RunnerDetails(pid: lastStatus.pid, lastExitCode: lastStatus.lastExitCode,
                                   loaded: lastStatus.loaded, remote: remote,
                                   remoteCheckedAt: remoteAnsweredAt, repairAttempts: attemptTimes))
        if removed { snapshot = Self.asRemoved(snapshot) }
        events = []
        last = snapshot
        return snapshot
    }

    private func resolvedState(log: LogSnapshot, at current: Date) async -> RunnerState {
        if removed { return .stopped }
        let status = await service.status(config)
        lastStatus = status
        return StatusResolver.resolve(
            service: status, log: log, remote: remote,
            userStopped: userStopped, offlineFor: offlineSince.map { current.timeIntervalSince($0) })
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
            if try await github.repoInfo().isPrivate == false {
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

    /// Finishes the reload owed after removing `SessionCreate`. It stays owed until it succeeds,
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
            lastRemoteCheck = nil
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
        guard !removed else { return }
        await acquire()
        defer { release() }
        guard attentionKind == .credentialRejected else { return }
        resetRetries()
        lastRemoteCheck = nil
    }

    // MARK: User actions

    /// Waits for a running tick to finish, then installs and loads the agent.
    /// Does nothing while the repository is public, after `remove()`, or when the user pressed
    /// Stop while this call waited.
    public func start() async throws {
        if let unfinishedRemoval { throw SupervisorError.removalUnfinished(unfinishedRemoval) }
        guard !removed else { return }
        let stopsBefore = stopCount
        await acquire()
        defer { release() }
        guard !removed, stopCount == stopsBefore else { return }
        userStopped = false
        resetRetries()
        lastRemoteCheck = nil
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
        userStopped = true
        stopCount += 1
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
        removed = true
        stopCount += 1 // a Start waiting for its turn gives up, even if this removal fails
        do {
            try await service.uninstall(config)
        } catch {
            removalFailed()
            throw error
        }
        // A tick in the middle of config.sh may have registered the runner again; let it end
        // (it loads nothing now) so the registration it made is deregistered below.
        await acquire()
        defer { release() }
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
        removed = false
        userStopped = true
        reloadOwed = false
        unloadedForReload = false
    }
}
