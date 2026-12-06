import Foundation

/// What the fleet asks of a runner's supervisor, whichever kind the runner is.
public protocol RunnerSupervising: Actor {
    func tick(forceRemote: Bool) async -> Snapshot
    /// For an isolated runner: Try Again, which also forgets a failed engine start.
    func reRegisterNow() async -> Snapshot
    func start() async throws
    func stop() async throws
    func remove(deleteFolder: Bool) async throws -> GitHubRemoval
    func credentialChanged() async
    func setWatchQueue(_ value: Bool)
}

extension Supervisor: RunnerSupervising {}

/// Runs an isolated runner: one fresh container per job, from an image built on this Mac, with
/// exactly one container waiting for a job at a time. Long work, starting the engine and building
/// the image, runs in the background, so a tick never waits for it.
public actor IsolatedSupervisor: RunnerSupervising {
    /// How long a new container may take to connect to GitHub before Helmr stops it.
    public static let connectTimeout: TimeInterval = 120
    /// Containers in a row that exit without connecting before the runner needs the user.
    public static let failuresBeforeAttention = 3
    /// GitHub cancels a job after 6 hours; a container still busy 10 minutes later is stuck.
    public static let jobLimit: TimeInterval = 6 * 3600 + 600
    /// How often an adopted container is inspected when following its log does not end at exit.
    public static let reattachPoll: TimeInterval = 30
    /// How often Helmr looks for a new runner release, and so a new image.
    public static let releaseCheck: TimeInterval = 6 * 3600
    /// What the runner page says while GitHub keeps the registration of a container that stopped
    /// during a job.
    public static let lostJobWait = "The last container stopped during a job. GitHub keeps the runner until it gives up on that job, usually within 10 minutes. Helmr starts a new container then."

    private struct Running {
        var id: String
        var runnerID: Int
        var startedAt: Date
        var jobStartedAt: Date?
        /// Started before Helmr last launched, and found again.
        var adopted: Bool
        /// The engine CLI Helmr reads the container through: the `run` that started it, or a `follow`.
        var attachment: any ContainerAttachment
        var watcher: Task<Void, Never>
        /// When Helmr last followed it again, after an engine CLI ended while it ran.
        var followedAgainAt: Date?
        /// The exit code of the CLI that ended before it was followed again: kept for when the
        /// engine says the container ended but not with what code.
        var earlierCode: Int32?
    }

    /// Why GitHub refused a registration with a 409: the name is listed.
    private enum NameTaken: Error {
        /// By a runner Helmr did not issue: the user must remove it.
        case byAnotherRunner
        /// By Helmr's own runner, still online, or by one GitHub no longer lists: asked again later.
        case forNow
        /// By Helmr's own runner whose container stopped during a job: GitHub keeps it, busy, and
        /// refuses to delete it, until it gives up on that job. Asked again later.
        case heldByLostJob(runnerID: Int)
    }

    private enum Preparation: Sendable {
        case ready(RunnerRelease, RunnerImage)
        /// `kind` nil: a passing problem, tried again at the next check.
        case failed(AttentionKind?, String)
    }

    private let config: RunnerConfig
    private let settings: IsolatedSettings
    private let paths: HelmrPaths
    private let github: any GitHubAPI
    private let engine: any ContainerEngine
    private let images: ImageBuilds
    private let containerfile: String?
    private let feed: ConsoleFeed
    private let wake: @Sendable (TimeInterval) -> Void
    private let pause: @Sendable (TimeInterval) async -> Void
    private let timeout: @Sendable (TimeInterval) async -> Void
    private let now: @Sendable () -> Date
    private let makeSuffix: @Sendable () -> String
    /// Whether a runner label belongs to a runner Helmr stores. The sweep deletes exited
    /// containers of runners it does not.
    private let isStoredRunner: @Sendable (String) -> Bool

    private var intent: UserIntent
    private let turn = OperationTurn()
    private var schedule = RemoteSchedule()
    private var watchQueue: Bool
    private var queuedMatching = 0
    private var remote: RemoteResult = .notAsked
    private var forkPolicy: ForkApprovalPolicy?
    private var reconciled = false
    private var running: Running? {
        didSet { live.set(running?.attachment) }
    }
    /// The current container's engine CLI, reachable without waiting for the actor, so quitting
    /// Helmr can end it at once.
    private let live = LiveAttachment()
    /// Containers whose engine CLI ended, with its exit code, waiting for the next tick. `confirmed`:
    /// the engine said the container itself ended.
    private var ended: [(id: String, code: Int32?, confirmed: Bool)] = []
    /// A follow that ended at once while its container ran: followed again only from `notBefore`.
    private var deferredEnd: (id: String, code: Int32?, notBefore: Date)?
    private var lastExitCode: Int32?
    /// The runner id of the last container GitHub was asked about after it connected.
    private var askedAfterConnecting: Int?
    private var failuresInARow = 0
    /// Times in a row the engine stopped, or lost the image, before a container connected.
    private var engineLossesInARow = 0
    /// The runner ids Helmr asked GitHub for. Only these are deleted there. Kept on disk too,
    /// oldest first, so a registration whose container went while Helmr was closed is still known.
    private var issued: Set<Int> = []
    private var issuedOrder: [Int] = []
    /// How many issued ids the file keeps.
    private static let issuedKept = 50
    private var ready: (release: RunnerRelease, image: RunnerImage)?
    /// Try Again asked: the next check first makes sure the engine runs and still has `ready`'s image.
    private var checkReady = false
    private var preparing: Task<Void, Never>?
    private var preparingReason: String?
    /// The furthest the current preparation's image build has reported.
    private var building: BuildProgress?
    /// When the last wake asked for by a build step is due, so steps are published at most once a second.
    private var buildWakeAt: Date?
    private var releaseCheckedAt: Date?
    private var attention: (kind: AttentionKind, message: String)?
    /// A problem that clears by itself, such as GitHub out of reach.
    private var passingProblem: String?
    /// The last launch found the name held by a registration whose container stopped during a job.
    private var waitingForLostJob = false
    /// The registration whose lost job is recorded in the history already, so it is recorded once.
    private var lostJobRecorded: Int?
    private var events: [SupervisorEvent] = []
    private var last: Snapshot?

    public init(config: RunnerConfig, paths: HelmrPaths, github: any GitHubAPI, engine: any ContainerEngine,
                images: ImageBuilds, containerfile: String?, feed: ConsoleFeed, userStopped: Bool, watchQueue: Bool,
                wake: @escaping @Sendable (TimeInterval) -> Void = { _ in },
                pause: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                timeout: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
                now: @escaping @Sendable () -> Date = { Date() },
                makeSuffix: @escaping @Sendable () -> String = {
                    String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8))
                },
                isStoredRunner: @escaping @Sendable (String) -> Bool = { _ in true }) {
        self.config = config
        settings = config.isolated ?? IsolatedSettings(engine: .appleContainer)
        self.paths = paths
        self.github = github
        self.engine = engine
        self.images = images
        self.containerfile = containerfile
        self.feed = feed
        intent = UserIntent(userStopped: userStopped)
        self.watchQueue = watchQueue
        self.wake = wake
        self.pause = pause
        self.timeout = timeout
        self.now = now
        self.makeSuffix = makeSuffix
        self.isStoredRunner = isStoredRunner
        if let data = try? Data(contentsOf: paths.issuedRunnerIDs(config)),
           let ids = try? JSONDecoder().decode([Int].self, from: data) {
            issuedOrder = Array(ids.suffix(Self.issuedKept))
            issued = Set(issuedOrder)
        }
    }

    /// Notes a runner id Helmr issued, in memory and on disk. A failed write leaves it in memory.
    private func remember(_ id: Int) {
        guard !issued.contains(id) else { return }
        issued.insert(id)
        issuedOrder.append(id)
        let dropped = issuedOrder.count - Self.issuedKept
        if dropped > 0 {
            issued.subtract(issuedOrder.prefix(dropped))
            issuedOrder.removeFirst(dropped)
        }
        let file = paths.issuedRunnerIDs(config)
        guard let data = try? JSONEncoder().encode(issuedOrder) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    public func setWatchQueue(_ value: Bool) {
        watchQueue = value
        if !value { queuedMatching = 0 }
    }

    private var engineKey: String { ImageBuilds.engineKey(settings) }
    /// In `ImageBuilds`, the runner's service label holds the image its newest container started
    /// from, and this key the image it prepared, so no runner deletes an image another one is
    /// about to start from.
    private var preparedKey: String { config.serviceLabel + " ready" }

    // MARK: Tick

    public func tick(forceRemote: Bool = false) async -> Snapshot {
        await run(forceRemote: forceRemote)
    }

    public func reRegisterNow() async -> Snapshot {
        guard !intent.removed else { return currentSnapshot() }
        attention = nil
        failuresInARow = 0
        engineLossesInARow = 0
        checkReady = true
        schedule.askAtNextTick()
        return await run(forceRemote: true)
    }

    private func run(forceRemote: Bool) async -> Snapshot {
        if intent.removed || live.isClosed || !turn.take() { return currentSnapshot() }
        defer { turn.release() }
        let current = now()
        noteJobStart(at: current)

        let asked = schedule.claim(at: current, after: last?.state, force: forceRemote)
        if asked {
            await refreshRemote()
            schedule.answered(at: current)
        }
        await askOnceConnected(alreadyAsked: asked)
        await enforceLimits(at: current)
        await finishEndedContainers()
        if checkReady {
            checkReady = false
            if let tag = ready?.image.tag, !(await canStart(from: tag)) { ready = nil }
        }
        if intent.userStopped, !intent.removed {
            // A Pause whose stop failed is tried again here.
            do { try await stopWaitingContainer() } catch { passingProblem = engineProblem(error) }
        }
        if attention == nil, !intent.abandoned { startPreparationIfDue(at: current) }
        // Needs the engine: prepared, or for a paused runner, already running. A paused runner
        // never starts its engine.
        if !reconciled, remoteAnswered {
            let engineUp = ready != nil ? true : intent.abandoned ? await engine.isRunning() : false
            // The answer may be from before a long image build, and a waiting container may have
            // taken a job since: ask again, so a busy container is never taken for a waiting one.
            if engineUp {
                let fresh = asked ? true : await refreshRunner()
                if fresh { await reconcile() }
            }
        }
        if reconciled, running == nil, ready != nil, attention == nil, !intent.abandoned {
            await launch(at: current)
        }
        return snapshot(at: current)
    }

    private var remoteAnswered: Bool {
        switch remote {
        case .runner, .missing: true
        case .notAsked, .failed: false
        }
    }

    private func noteJobStart(at date: Date) {
        if running != nil, running?.jobStartedAt == nil, feed.snapshot.currentJob != nil {
            running?.jobStartedAt = date
        }
    }

    private func refreshRemote() async {
        do {
            let visibility = try await RepositoryCheck.visibility(of: github, readForkPolicy: true)
            if case .isPublic(let policy) = visibility { forkPolicy = policy ?? .unknown } else { forkPolicy = nil }
            remote = try await github.runner(named: config.runnerName).map(RemoteResult.runner) ?? .missing
            passingProblem = nil
            if attention?.kind == .credentialRejected { attention = nil }
        } catch {
            let failure = error as? GitHubError ?? .transport(String(describing: error))
            remote = .failed(failure)
            if failure == .unauthorized {
                attention = (.credentialRejected, failure.explanation)
            } else {
                passingProblem = failure.explanation
            }
        }
        if watchQueue {
            let labels = (try? await github.queuedJobLabels()) ?? []
            queuedMatching = JobMatcher.matchingCount(labels, satisfied: config.satisfiedLabels)
        }
    }

    /// GitHub lists a new container's runner offline until it connects. Once the console shows it
    /// connected, GitHub is asked about it again, once, so Details does not keep the answer from
    /// before. A tick that asked anyway counts. When GitHub does not answer, the next tick asks
    /// again, once per tick, until it does.
    private func askOnceConnected(alreadyAsked: Bool) async {
        guard let running, feed.snapshot.sessionCreatedAt != nil, askedAfterConnecting != running.runnerID else { return }
        let answered = alreadyAsked ? remoteAnswered : await refreshRunner()
        if answered { askedAfterConnecting = running.runnerID }
    }

    /// Asks GitHub about the runner alone. false when GitHub did not answer.
    private func refreshRunner() async -> Bool {
        do {
            remote = try await github.runner(named: config.runnerName).map(RemoteResult.runner) ?? .missing
            schedule.answered(at: now())
            return true
        } catch {
            return false
        }
    }

    // MARK: Containers

    /// Stops a container that never connected, or that ran past GitHub's limit for a job.
    private func enforceLimits(at current: Date) async {
        guard let running else { return }
        let pastJobLimit = running.jobStartedAt.map { current.timeIntervalSince($0) > Self.jobLimit } ?? false
        if !pastJobLimit, running.jobStartedAt != nil || feed.snapshot.sessionCreatedAt != nil
                            || current.timeIntervalSince(running.startedAt) <= Self.connectTimeout {
            return
        }
        do {
            try await engine.stop(running.id)
        } catch {
            // The container may still run, and its watcher with it: tried again at the next tick.
            passingProblem = engineProblem(error)
            return
        }
        if pastJobLimit { events.append(.jobStoppedAtTimeLimit) }
        await waitForEnd(of: running) // its process ends with the container, and reports it
    }

    /// Waits for the watcher of a container Helmr just stopped, at most twice `reattachPoll`, so an
    /// engine that never answers cannot hold the turn. When the wait runs out, the engine CLI is
    /// detached and the watcher stops looking; the end is confirmed at the next check.
    private func waitForEnd(of running: Running) async {
        // Helmr stopped it: an end put off for a follow that ended at once is due now.
        if deferredEnd?.id == running.id { deferredEnd?.notBefore = .distantPast }
        if await Bounded.ends(running.watcher, within: 2 * Self.reattachPoll, timer: timeout) { return }
        running.watcher.cancel()
        running.attachment.detach()
        passingProblem = "\(settings.engine.displayName) did not say whether container \(running.id) stopped. Helmr looks again at the next check."
    }

    private func engineProblem(_ error: any Error) -> String {
        (error as? EngineError)?.explanation(settings.engine) ?? String(describing: error)
    }

    /// Called by a container's watcher when its process ended.
    private func containerEnded(_ id: String, code: Int32?, confirmed: Bool) {
        ended.append((id, code, confirmed))
        wake(0)
    }

    private func finishEndedContainers() async {
        // Helmr is quitting: a CLI it ended says nothing about the container.
        guard !live.isClosed else { return }
        if let deferred = deferredEnd, now() >= deferred.notBefore {
            deferredEnd = nil
            ended.append((deferred.id, deferred.code, false))
        }
        while !ended.isEmpty {
            var (id, code, confirmed) = ended.removeFirst()
            guard let finished = running, finished.id == id else { continue }
            // Whether the engine said the container's exit code: the CLI's may not be it.
            var engineSaidCode = confirmed && code != nil
            if !confirmed {
                // The CLI ended; the container may not have, and Docker's `logs` reports 0 whatever it exited with.
                do {
                    switch try await engine.inspect(id)?.state {
                    case .running?:
                        if let followed = finished.followedAgainAt, now().timeIntervalSince(followed) < Self.reattachPoll {
                            // The follow ended at once: followed again a while later, not at every wake.
                            deferredEnd = (id, code, followed.addingTimeInterval(Self.reattachPoll))
                            wake(Self.reattachPoll)
                            continue
                        }
                        if await followAgain(finished, code: code) { continue }
                        // Not followed: the next check finds it again, as after a relaunch.
                        running = nil
                        reconciled = false
                        continue
                    case .exited(let exit?)?:
                        code = exit
                        engineSaidCode = true
                    default: break
                    }
                } catch {
                    passingProblem = "Helmr could not ask whether container \(id) ended: " + engineProblem(error)
                }
            }
            if !engineSaidCode, let earlier = finished.earlierCode { code = earlier }
            if deferredEnd?.id == id { deferredEnd = nil }
            running = nil
            lastExitCode = code
            let connected = finished.adopted || feed.snapshot.sessionCreatedAt != nil || finished.jobStartedAt != nil
            try? await engine.delete(id)
            // A runner that ran a job is gone from GitHub already; one that never connected is not.
            try? await github.deleteRunner(id: finished.runnerID)
            if case .runner(let listed) = remote, listed.id == finished.runnerID { remote = .missing }
            if connected {
                failuresInARow = 0
                engineLossesInARow = 0
            } else if let tag = ready?.image.tag, !(await canStart(from: tag)) {
                // The engine stopped, or lost the image: not the container's fault. The next check
                // prepares again, which starts the engine or builds the image. An engine that keeps
                // stopping before any container connects needs the user.
                ready = nil
                failuresInARow = 0
                engineLossesInARow += 1
                if engineLossesInARow >= Self.failuresBeforeAttention {
                    let name = settings.engine.displayName
                    attention = (.engineNotRunning,
                                 "\(name) stopped three times in a row before a container connected to GitHub. Check \(name), then Try Again.")
                }
            } else {
                failuresInARow += 1
                if failuresInARow >= Self.failuresBeforeAttention {
                    let said = feed.snapshot.lastProblem ?? code.map { "It exited with code \($0)." } ?? ""
                    attention = (.containerFailing,
                                 "Three containers in a row stopped before connecting to GitHub. \(said)"
                                     .trimmingCharacters(in: .whitespaces))
                }
            }
        }
    }

    /// The engine runs and has the image `tag`.
    private func canStart(from tag: String) async -> Bool {
        guard await engine.isRunning() else { return false }
        return (try? await engine.imageExists(tag)) == true
    }

    /// Once, after Helmr launches: deletes stopped containers, adopts the one running a job, and
    /// stops any other, with its registration.
    private func reconcile() async {
        guard let found = try? await engine.containers(labelled: config.serviceLabel) else { return }
        for info in found {
            let runnerID = info.labels[ContainerLabels.runnerID].flatMap { Int($0) }
            if let runnerID { remember(runnerID) }
            guard info.state == .running else {
                try? await engine.delete(info.id)
                continue
            }
            if running == nil, let runnerID, case .runner(let listed) = remote, listed.id == runnerID, listed.busy {
                // Not reconciled until it is followed: a launch now would put a second container beside it.
                guard await adopt(info, runnerID: runnerID) else { return }
                continue
            }
            try? await engine.stop(info.id)
            try? await engine.delete(info.id)
            if let runnerID { try? await github.deleteRunner(id: runnerID) }
        }
        reconciled = true
        await sweepImages()
    }

    /// Follows the container again: its engine CLI ended, the container did not. false when the
    /// engine would not follow it.
    private func followAgain(_ current: Running, code: Int32?) async -> Bool {
        let attachment: any ContainerAttachment
        do {
            attachment = try await engine.follow(current.id)
        } catch {
            passingProblem = "Helmr cannot follow container \(current.id) and tries again: " + engineProblem(error)
            return false
        }
        feed.rejoin()
        var next = current
        next.attachment = attachment
        next.followedAgainAt = now()
        // Only the `run` that started the container exits with its code; a `follow` does not.
        if !current.adopted, current.followedAgainAt == nil { next.earlierCode = code }
        next.watcher = watch(current.id, attachment, inspecting: !engine.followEndsWhenContainerExits)
        running = next
        return true
    }

    /// Follows a container that runs a job. false when the engine would not follow it.
    private func adopt(_ info: ContainerInfo, runnerID: Int) async -> Bool {
        let attachment: any ContainerAttachment
        do {
            attachment = try await engine.follow(info.id)
        } catch {
            passingProblem = "Helmr cannot follow container \(info.id), which runs a job, and tries again: "
                + engineProblem(error)
            return false
        }
        feed.begin()
        if let tag = info.labels[ContainerLabels.image] {
            // Held for the runner until its next container starts, as a container it started is.
            _ = await images.use(tag, runner: config.serviceLabel, engineKey: engineKey)
        }
        let startedAt = info.labels[ContainerLabels.startedAt].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        running = Running(id: info.id, runnerID: runnerID, startedAt: startedAt ?? now(), jobStartedAt: now(),
                          adopted: true, attachment: attachment,
                          watcher: watch(info.id, attachment, inspecting: !engine.followEndsWhenContainerExits))
        return true
    }

    private func launch(at current: Date) async {
        guard let image = ready?.image else { return }
        waitingForLostJob = false
        let jit: JITConfig
        do {
            jit = try await registerForOneJob()
        } catch NameTaken.heldByLostJob(let runnerID) {
            // Not a problem: GitHub frees the name by itself, and the next check asks again.
            waitingForLostJob = true
            if lostJobRecorded != runnerID {
                lostJobRecorded = runnerID
                events.append(.containerStoppedDuringJob)
            }
            return
        } catch NameTaken.byAnotherRunner {
            attention = (.repairFailed,
                         "GitHub already lists a runner named \(config.runnerName) that Helmr did not start. Remove it in the repository’s runner settings, then Try Again.")
            return
        } catch NameTaken.forNow {
            passingProblem = "GitHub still lists a runner named \(config.runnerName) from this Mac. Helmr asks again at the next check."
            return
        } catch let failure as GitHubError {
            if failure == .unauthorized {
                attention = (.credentialRejected, failure.explanation)
            } else {
                passingProblem = failure.explanation
            }
            return
        } catch {
            passingProblem = String(describing: error)
            return
        }
        remember(jit.runnerID)
        guard !intent.abandoned else {
            try? await github.deleteRunner(id: jit.runnerID)
            return
        }
        let name = "helmr-\(config.slug.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce(into: "") { $0.append($1) })-\(makeSuffix())"
        let spec = ContainerSpec(
            name: name, image: image.tag,
            labels: [ContainerLabels.runner: config.serviceLabel, ContainerLabels.runnerID: String(jit.runnerID),
                     ContainerLabels.startedAt: String(Int(current.timeIntervalSince1970)),
                     ContainerLabels.image: image.tag],
            environment: ["HELMR_JITCONFIG": jit.encoded], cpus: settings.cpus, memoryGB: settings.memoryGB)
        feed.begin()
        do {
            let attachment = try await engine.run(spec)
            running = Running(id: name, runnerID: jit.runnerID, startedAt: current, jobStartedAt: nil, adopted: false,
                              attachment: attachment, watcher: watch(name, attachment, inspecting: false))
            remote = .runner(RemoteRunner(id: jit.runnerID, name: config.runnerName, isOnline: false, busy: false))
            wake(Self.connectTimeout + 1)
        } catch {
            try? await github.deleteRunner(id: jit.runnerID)
            ready = nil // the engine may have stopped, or lost the image: prepare again
            passingProblem = engineProblem(error)
            return
        }
        // The container before this one is deleted: its image goes unless a runner holds it,
        // started or prepared.
        _ = await images.use(image.tag, runner: config.serviceLabel, engineKey: engineKey)
        await sweepImages()
    }

    /// A 409 means GitHub still lists a runner with this name. When it is one Helmr issued and it
    /// is offline, it is a leftover: deleted, and the registration asked for again. One Helmr
    /// issued that is still online, or one GitHub no longer lists, is asked about again later.
    /// One Helmr issued that is busy had its container stop during a job: GitHub keeps it, and
    /// refuses to delete it (422), until it gives up on that job, so it is not deleted.
    private func registerForOneJob() async throws -> JITConfig {
        do {
            return try await github.generateJITConfig(name: config.runnerName, labels: config.registeredLabels)
        } catch GitHubError.http(409) {
            guard let listed = try await github.runner(named: config.runnerName) else { throw NameTaken.forNow }
            guard issued.contains(listed.id) else { throw NameTaken.byAnotherRunner }
            if listed.busy { throw NameTaken.heldByLostJob(runnerID: listed.id) }
            guard !listed.isOnline else { throw NameTaken.forNow }
            do {
                try await github.deleteRunner(id: listed.id)
            } catch GitHubError.http(422) {
                throw NameTaken.heldByLostJob(runnerID: listed.id)
            }
            return try await github.generateJITConfig(name: config.runnerName, labels: config.registeredLabels)
        }
    }

    private func watch(_ id: String, _ attachment: any ContainerAttachment, inspecting: Bool) -> Task<Void, Never> {
        let feed = feed
        let engine = engine
        let pause = pause
        let live = live
        return Task { [weak self] in
            let cliEnded = Latch()
            let reader = Task {
                for await line in attachment.lines { feed.append(line) }
                cliEnded.set()
            }
            var code: Int32?
            // Cancelled when a wait for it ran out: the end is then not confirmed.
            var confirmed = inspecting
            if inspecting {
                // `logs --follow` keeps going after the container exits: ask the engine instead.
                // An engine that does not answer says nothing about the container: look again.
                // Only a container that is gone or has exited has ended.
                while true {
                    await pause(Self.reattachPoll)
                    if Task.isCancelled || live.isClosed {
                        confirmed = false
                        attachment.detach()
                        break
                    }
                    let info: ContainerInfo?
                    do { info = try await engine.inspect(id) } catch { continue }
                    if let info {
                        guard case .exited(let exit) = info.state else {
                            // The follow ended by itself while the container runs: what it prints
                            // next would be lost. Reported as an end the engine did not confirm,
                            // so the container is followed again and its log read on from there.
                            if info.state == .running, cliEnded.isSet {
                                confirmed = false
                                attachment.detach()
                                break
                            }
                            continue
                        }
                        code = exit
                    }
                    attachment.detach()
                    break
                }
            } else {
                code = await attachment.exitCode()
            }
            await reader.value
            await self?.containerEnded(id, code: code, confirmed: confirmed)
        }
    }

    // MARK: Preparation

    private func startPreparationIfDue(at current: Date) {
        guard preparing == nil else { return }
        let releaseDue = releaseCheckedAt.map { current.timeIntervalSince($0) >= Self.releaseCheck } ?? true
        guard ready == nil || releaseDue else { return }
        releaseCheckedAt = current
        if ready == nil { preparingReason = "Starting \(settings.engine.displayName)." }
        building = nil
        let engine = engine, github = github, images = images, containerfile = containerfile
        let engineKey = engineKey
        preparing = Task { [weak self] in
            let report: @Sendable (String) async -> Void = { [weak self] reason in await self?.preparingSays(reason) }
            let building: @Sendable (BuildProgress) -> Void = { [weak self] progress in
                Task { await self?.buildReached(progress) }
            }
            let outcome = await Self.prepare(engine: engine, github: github, images: images,
                                             containerfile: containerfile, engineKey: engineKey, report: report,
                                             building: building)
            await self?.preparationEnded(outcome)
        }
    }

    private func preparingSays(_ reason: String) {
        if ready == nil { preparingReason = reason }
    }

    /// Steps arrive on tasks of their own, maybe out of order: only a further one counts, and none
    /// once the preparation ended.
    private func buildReached(_ progress: BuildProgress) {
        guard preparing != nil, progress.isPast(building) else { return }
        building = progress
        let before = preparingReason
        preparingSays(Self.buildingReason(progress))
        if preparingReason != before { publishBuildStep() }
    }

    /// Asks the fleet to look, so the runner page shows a new build step within a second, and at
    /// most once a second: a wake still to come shows the latest step anyway.
    private func publishBuildStep() {
        let current = now()
        if let due = buildWakeAt, due > current { return }
        let at = max(current, (buildWakeAt ?? .distantPast).addingTimeInterval(1))
        buildWakeAt = at
        wake(at.timeIntervalSince(current))
    }

    /// What the runner page says while the image builds.
    static func buildingReason(_ progress: BuildProgress?) -> String {
        guard let progress else { return "Building the runner image. The first build takes a few minutes." }
        if progress.finishing { return "Finishing the runner image." }
        return "Building the runner image: \(progress.summary)."
    }

    private static func prepare(engine: any ContainerEngine, github: any GitHubAPI, images: ImageBuilds,
                                containerfile: String?, engineKey: String,
                                report: @Sendable (String) async -> Void,
                                building: @escaping @Sendable (BuildProgress) -> Void) async -> Preparation {
        let name = engine.kind.displayName
        guard engine.isInstalled() else { return .failed(.engineMissing, "\(name) is not installed on this Mac.") }
        if !(await engine.isRunning()) {
            await report("Starting \(name).")
            do { try await engine.start() } catch {
                return .failed(.engineNotRunning, (error as? EngineError)?.explanation(engine.kind)
                    ?? "\(name) did not start.")
            }
        }
        guard let containerfile else {
            return .failed(.imageBuildFailed, "This copy of Helmr lacks its runner image recipe. Install Helmr again.")
        }
        let release: RunnerRelease
        do {
            release = try await github.latestLinuxRunnerRelease()
        } catch {
            let failure = error as? GitHubError ?? .transport(String(describing: error))
            return .failed(failure == .unauthorized ? .credentialRejected : nil, failure.explanation)
        }
        let image = RunnerImage(runnerVersion: release.version, containerfile: containerfile)
        if (try? await engine.imageExists(image.tag)) != true {
            await report(buildingReason(nil))
        }
        do {
            try await images.ensure(image, containerfile: containerfile, release: release, on: engine, engineKey: engineKey,
                                    progress: building)
        } catch {
            return .failed(.imageBuildFailed, "The runner image did not build. "
                + ((error as? EngineError)?.explanation(engine.kind) ?? String(describing: error)))
        }
        return .ready(release, image)
    }

    /// A prepared image is held under `preparedKey`; the waiting container's image stays held under
    /// the service label until the next container starts, in `launch`.
    private func preparationEnded(_ outcome: Preparation) async {
        preparing = nil
        guard !intent.removed else {
            // Removed while this ran: the image it made is not the runner's either.
            if case .ready(_, let image) = outcome { await dropImages(prepared: image.tag) }
            return
        }
        switch outcome {
        case .ready(let release, let image):
            ready = (release, image)
            preparingReason = nil
            passingProblem = nil
            // The image prepared before is deleted only if no runner holds it, prepared or started.
            _ = await images.use(image.tag, runner: preparedKey, engineKey: engineKey)
            await sweepImages()
            wake(0)
        case .failed(let kind, let message):
            preparingReason = nil
            if ready != nil {
                // A new release failed to build; the image the runner has still works. Tried again
                // at the next release check.
                passingProblem = message
            } else if let kind {
                attention = (kind, message)
            } else {
                passingProblem = message
                releaseCheckedAt = nil // try again at the next check
            }
            wake(RemoteSchedule.activeInterval)
        }
    }

    /// Deletes every `helmr-runner` image on this engine that no runner holds in `images` and that
    /// no container with Helmr's runner label, for any runner, started from: images from before a
    /// relaunch, a cancelled setup or an older Containerfile too. A failure is a passing problem.
    /// First deletes the exited containers of runners Helmr no longer stores, such as one removed
    /// while its engine was stopped: only exited ones, and only those labelled with a runner's
    /// service label. Others' containers, and running ones, stay.
    private func sweepImages() async {
        let tags: [String], containers: [ContainerInfo]
        do {
            tags = try await engine.images(repository: RunnerImage.repository)
            guard !tags.isEmpty else { return }
            containers = try await engine.helmrContainers()
        } catch {
            passingProblem = "Helmr could not look for runner images no runner uses: " + engineProblem(error)
            return
        }
        var started: Set<String> = []
        for container in containers {
            if case .exited = container.state, let label = container.labels[ContainerLabels.runner],
               label.hasPrefix("actions.runner."), label != config.serviceLabel, !isStoredRunner(label),
               (try? await engine.delete(container.id)) != nil {
                continue
            }
            // What the engine says the container started from, and what Helmr's label says: both
            // count, so a spelling of one that matches no tag never lets the other's image go.
            // Unknown by both: anything may be in use, so nothing goes.
            let named = [container.image, container.labels[ContainerLabels.image]].compactMap { $0 }
            guard !named.isEmpty else { return }
            started.formUnion(named)
        }
        let held = await images.held(engineKey: engineKey)
        for tag in tags where RunnerImage.runnerVersion(fromTag: tag) != nil && !held.contains(tag) && !started.contains(tag) {
            do {
                try await engine.deleteImage(tag)
            } catch {
                passingProblem = "Helmr could not delete the unused runner image \(tag): " + engineProblem(error)
            }
        }
    }

    /// The runner is gone and so are its containers: deletes the images no runner uses any more,
    /// `prepared` among them.
    private func dropImages(prepared: String?) async {
        var unused: [String] = []
        if let prepared { unused += await images.use(prepared, runner: preparedKey, engineKey: engineKey) }
        unused += await images.forget(runner: preparedKey, engineKey: engineKey)
        unused += await images.forget(runner: config.serviceLabel, engineKey: engineKey)
        for tag in Set(unused) { try? await engine.deleteImage(tag) }
    }

    // MARK: Snapshot

    private func state(_ log: LogSnapshot) -> RunnerState {
        if intent.removed { return .stopped }
        if let attention { return .needsAttention(attention.message) }
        if let running {
            if let job = log.currentJob { return .busy(job: job) }
            if case .runner(let listed) = remote, listed.id == running.runnerID {
                if listed.busy { return .busy(job: nil) }
                if listed.isOnline { return .online }
            }
            return log.sessionCreatedAt != nil ? .online : .connecting
        }
        if intent.userStopped { return .stopped }
        if waitingForLostJob { return .preparing(Self.lostJobWait) }
        if let passingProblem { return .unknown(passingProblem) }
        return .preparing(preparingReason ?? "Starting a fresh container.")
    }

    private func snapshot(at current: Date) -> Snapshot {
        let log = feed.snapshot
        let state = state(log)
        let details = RunnerDetails(
            remote: remote, remoteCheckedAt: schedule.answeredAt, logLine: log.lastProblem,
            listenerPolling: log.isPolling(at: current),
            isolated: IsolatedDetails(engine: settings.engine, dockerContext: settings.dockerContext,
                                      imageTag: ready?.image.tag, containerID: running?.id,
                                      containerExitCode: lastExitCode, forkApproval: forkPolicy,
                                      passingProblem: passingProblem,
                                      waitingForLostJob: running == nil && waitingForLostJob))
        var kind: AttentionKind?
        if case .needsAttention = state { kind = attention?.kind }
        let snapshot = Snapshot(state: state, events: events, queuedMatchingJobs: queuedMatching, checkedAt: current,
                                attention: kind, details: details)
        events = []
        last = snapshot
        return snapshot
    }

    private func currentSnapshot() -> Snapshot {
        var snapshot = last ?? Snapshot(state: .connecting, events: [], queuedMatchingJobs: queuedMatching,
                                        checkedAt: now())
        snapshot.events = []
        if intent.removed {
            snapshot.state = .stopped
            snapshot.attention = nil
            snapshot.details.isolated?.containerID = nil
        }
        return snapshot
    }

    // MARK: User actions

    /// Helmr is quitting: ends the engine CLI Helmr reads the container through, without stopping
    /// the container, which a relaunched Helmr finds again. The runner does nothing more afterwards.
    /// Synchronous, so `applicationWillTerminate` can call it.
    public nonisolated func detachAll() {
        live.detachAll()
    }

    public func credentialChanged() async {
        guard !intent.removed else { return }
        await turn.acquire()
        defer { turn.release() }
        guard attention?.kind == .credentialRejected else { return }
        attention = nil
        schedule.askAtNextTick()
    }

    public func start() async throws {
        guard !intent.removed else { return }
        let stopsBefore = intent.stopCount
        await turn.acquire()
        defer { turn.release() }
        guard intent.startStillWanted(stopsBefore: stopsBefore) else { return }
        intent.userStopped = false
        attention = nil
        failuresInARow = 0
        engineLossesInARow = 0
        schedule.askAtNextTick()
        wake(0)
    }

    /// The waiting container goes, with its registration. A container running a job finishes it.
    public func stop() async throws {
        intent.stop()
        await turn.acquire()
        defer { turn.release() }
        try await stopWaitingContainer()
    }

    /// Stops the container if it waits for a job, and deletes its registration. One the console or
    /// GitHub calls busy is left to finish its job. GitHub is asked first: it may have just given the
    /// container a job the console has not printed yet. When it does not answer, its last answer counts.
    private func stopWaitingContainer() async throws {
        guard let running, running.jobStartedAt == nil, feed.snapshot.currentJob == nil else { return }
        _ = await refreshRunner()
        if case .runner(let listed) = remote, listed.id == running.runnerID, listed.busy { return }
        guard feed.snapshot.currentJob == nil else { return }
        try await engine.stop(running.id)
        await waitForEnd(of: running)
        await finishEndedContainers()
    }

    /// Stops the runner's containers whatever they do, deregisters it, and deletes the images no
    /// runner uses any more.
    public func remove(deleteFolder: Bool) async throws -> GitHubRemoval {
        intent.remove()
        await turn.acquire()
        defer { turn.release() }
        preparing?.cancel()
        if let running {
            do {
                try await engine.stop(running.id)
            } catch {
                // GitHub was not asked yet: the runner stays, paused, and Resume may start it.
                intent.removalFailed()
                throw error
            }
            await waitForEnd(of: running)
            await finishEndedContainers()
        }
        for leftover in (try? await engine.containers(labelled: config.serviceLabel)) ?? [] {
            if let id = leftover.labels[ContainerLabels.runnerID].flatMap({ Int($0) }) { remember(id) }
            try? await engine.stop(leftover.id)
            try? await engine.delete(leftover.id)
        }
        var outcome = GitHubRemoval.notTold
        do {
            if let listed = try await github.runner(named: config.runnerName) {
                if issued.contains(listed.id) {
                    try await github.deleteRunner(id: listed.id)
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
        await dropImages(prepared: ready?.image.tag)
        // Images no runner uses, from before a relaunch too: this may have been the last runner.
        await sweepImages()
        if outcome == .deregistered { try? FileManager.default.removeItem(at: paths.issuedRunnerIDs(config)) }
        if deleteFolder {
            try? FileManager.default.removeItem(at: paths.logDir(config))
            try? FileManager.default.removeItem(at: paths.runnerRoot(config))
        }
        return outcome
    }
}

public extension HelmrPaths {
    /// The runner ids Helmr issued for an isolated runner, so a relaunched Helmr still knows them.
    func issuedRunnerIDs(_ config: RunnerConfig) -> URL {
        runnerRoot(config).appendingPathComponent("issued-runner-ids.json")
    }
}

/// Set once, read from any task.
final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// The engine CLI an isolated runner reads its current container through. Once closed, every CLI
/// set is ended at once.
final class LiveAttachment: @unchecked Sendable {
    private let lock = NSLock()
    private var current: (any ContainerAttachment)?
    private var closed = false

    var isClosed: Bool { lock.withLock { closed } }

    func set(_ attachment: (any ContainerAttachment)?) {
        let detachNow = lock.withLock { () -> (any ContainerAttachment)? in
            current = attachment
            return closed ? attachment : nil
        }
        detachNow?.detach()
    }

    func detachAll() {
        let attachment = lock.withLock { () -> (any ContainerAttachment)? in
            closed = true
            return current
        }
        attachment?.detach()
    }
}
