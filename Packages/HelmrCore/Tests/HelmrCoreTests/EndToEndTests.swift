import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

/// Isolated runners end to end: setup, Pause, Resume, Remove and a relaunch, driven one level
/// below the panel's buttons (Fleet and IsolatedSetup, as AppModel and SetupModel call them), on
/// the real engines and the real GitHub API. Off unless asked for, and off in CI.
///
///     HELMR_E2E=1 HELMR_E2E_TOKEN="$(gh auth token)" swift test --package-path Packages/HelmrCore --filter EndToEnd
///
/// `HELMR_E2E_REPO_APPLE` and `HELMR_E2E_REPO_DOCKER` name the repositories (default
/// neelrocketbots/algolia-mcp, whose workflows ask only for GitHub's hosted runners).
/// `HELMR_E2E_REPO_KIRI` names the repository the Kiri scenario runs a real job on; it needs a
/// `kiri.yml` workflow, dispatched with a `label` input and `runs-on: [self-hosted, <label>]`,
/// and the scenario is skipped without it. Every runner
/// is named `helmr-e2e-<hex>`, with that name as its one custom label, and lives in a throwaway
/// home and defaults suite. An isolated runner always registers self-hosted, Linux and ARM64 too,
/// so it is online only for the minutes a scenario runs. Before the first scenario, and after
/// each one, every container labelled with a `helmr-e2e-` runner (on the engines that are running)
/// and every `helmr-e2e-` registration on the e2e repositories is deleted, and nothing else. The
/// cleanup runs in a task of its own, so a test cancelled at its time limit still finishes it. Runner images that were on the engine before a scenario are held for a stand-in
/// runner, as the owner's own runners would hold them in the app's one fleet, so no sweep or
/// removal here deletes them. Colima's profile `default` is started with `--activate=false` when
/// stopped, and stopped again only if the scenario started it.
enum EndToEnd {
    static let environment = ProcessInfo.processInfo.environment
    static let enabled = environment["HELMR_E2E"] == "1"
    static let prefix = "helmr-e2e-"
    static let defaultRepository = "neelrocketbots/algolia-mcp"

    static func say(_ text: String) { print("[e2e] \(text)") }

    static func seconds(_ duration: Duration) -> String {
        String(format: "%.1f s", Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }

    /// Checks `condition` every `every` seconds until it holds or `limit` seconds pass. The time it
    /// took, or nil when it never held.
    static func poll(_ limit: Double, every: Double = 2, _ condition: () async throws -> Bool) async throws -> Duration? {
        let clock = ContinuousClock()
        let start = clock.now
        while true {
            try Task.checkCancellation()
            if try await condition() { return clock.now - start }
            if clock.now - start > .seconds(limit) { return nil }
            try? await Task.sleep(for: .seconds(every))
        }
    }

    static func timed<T>(_ work: () async throws -> T) async rethrows -> (T, Duration) {
        let clock = ContinuousClock()
        let start = clock.now
        let value = try await work()
        return (value, clock.now - start)
    }

    /// A container a scenario made: labelled with a `helmr-e2e-` runner. Other runners' names
    /// never start with the prefix, so the owner's are never matched.
    static func isOurs(_ container: ContainerInfo) -> Bool {
        guard let label = container.labels[ContainerLabels.runner] else { return false }
        return label.contains(".\(prefix)")
    }

    /// Runs `body` in a fresh world, then cleans up whether it passed or not.
    static func scenario(_ name: String, engine kind: EngineKind, repositoryKey: String,
                         _ body: (World) async throws -> Void) async throws {
        // A task of its own: not cancelled with the test.
        await Task { await FirstSweep.shared.run() }.value
        let world = try World(engine: kind, repositoryKey: repositoryKey)
        say("\(name): runner \(world.config.runnerName) on \(world.config.owner)/\(world.config.repo), \(kind.displayName)")
        let clock = ContinuousClock()
        let start = clock.now
        var failure: (any Error)?
        do { try await body(world) } catch { failure = error }
        // A task of its own, so a test cancelled at its time limit still removes its runner: a
        // runner left online carries self-hosted, Linux and ARM64, and a real job could take it.
        await Task { await world.cleanUp() }.value
        say("\(name): \(failure == nil ? "finished" : "threw \(failure!)") in \(seconds(clock.now - start))")
        if let failure { throw failure }
    }

    /// Stops and deletes every container labelled with a `helmr-e2e-` runner on `engine`.
    static func sweepContainers(on engine: any ContainerEngine) async {
        do {
            for container in try await engine.helmrContainers() where isOurs(container) {
                say("sweep: deleting container \(container.id) on \(engine.kind.displayName)")
                try? await engine.stop(container.id)
                try? await engine.delete(container.id)
            }
        } catch {
            Issue.record("could not list \(engine.kind.displayName)'s containers: \(error)")
        }
    }

    /// Deletes every registration named `helmr-e2e-*` on the repository.
    static func sweepRegistrations(owner: String, repo: String, transport: GitHubTransport) async {
        struct Body: Decodable {
            struct Runner: Decodable { let id: Int; let name: String }
            let runners: [Runner]
        }
        let github = GitHubClient(owner: owner, repo: repo, transport: transport)
        do {
            let data = try await transport.send("GET", "repos/\(owner)/\(repo)/actions/runners",
                                                query: [URLQueryItem(name: "per_page", value: "100")])
            for runner in try transport.decode(Body.self, data).runners
            where runner.name.hasPrefix(prefix) {
                say("sweep: deleting registration \(runner.name) on \(owner)/\(repo)")
                do { try await github.deleteRunner(id: runner.id) } catch {
                    Issue.record("could not delete the registration \(runner.name): \(error)")
                }
            }
        } catch {
            Issue.record("could not list \(owner)/\(repo)'s runners: \(error)")
        }
    }
}

/// Before the first scenario: what a crashed or killed run left behind, on the engines that are
/// running (Colima is not started for it) and on the e2e repositories.
actor FirstSweep {
    static let shared = FirstSweep()
    private var done = false

    func run() async {
        guard !done else { return }
        done = true
        let detector = EngineDetector()
        for kind in [EngineKind.appleContainer, .colima, .kiri] {
            let engine = detector.engine(for: IsolatedSettings(engine: kind))
            if engine.isInstalled(), await engine.isRunning() {
                await EndToEnd.sweepContainers(on: engine)
            } else {
                EndToEnd.say("sweep: \(kind.displayName) is not running, not swept")
            }
        }
        guard let token = EndToEnd.environment["HELMR_E2E_TOKEN"], !token.isEmpty else { return }
        let transport = GitHubTransport(token: { token })
        var seen: Set<String> = []
        for key in ["HELMR_E2E_REPO_APPLE", "HELMR_E2E_REPO_DOCKER", "HELMR_E2E_REPO_KIRI"] {
            let text = EndToEnd.environment[key] ?? EndToEnd.defaultRepository
            guard let repository = RunnerConfig.parseRepository(text),
                  seen.insert("\(repository.owner)/\(repository.repo)".lowercased()).inserted else { continue }
            await EndToEnd.sweepRegistrations(owner: repository.owner, repo: repository.repo, transport: transport)
        }
    }
}

/// One runner Helmr launches are run for: its throwaway home and defaults, its GitHub, its engine.
/// Each `launch()` is Helmr starting over that home, with a fleet and image builds of its own.
/// Used by one task at a time: the scenario's, then its cleanup's.
final class World: @unchecked Sendable {
    let config: RunnerConfig
    let paths: HelmrPaths
    let defaults: ScratchDefaults
    let transport: GitHubTransport
    /// The test's own view of GitHub, apart from the fleet's.
    let github: GitHubClient
    let engines = EngineDetector()
    let engine: any ContainerEngine
    private(set) var launches: [Launch] = []
    /// Tags on the engine before the scenario, and the images the owner's running containers use.
    private(set) var existingTags: [String] = []
    private(set) var ownersImages: Set<String> = []
    private var noted = false
    /// The Containerfile setup and the fleet build from: the bundled one, unless a scenario needs
    /// a tag of its own.
    var containerfile: String
    /// Colima was stopped and the scenario started it.
    var startedColima = false

    var label: String { config.serviceLabel }
    var settings: SettingsStore { SettingsStore(defaults: defaults.make()) }

    init(engine kind: EngineKind, repositoryKey: String) throws {
        let token = try #require(EndToEnd.environment["HELMR_E2E_TOKEN"].flatMap { $0.isEmpty ? nil : $0 },
                                 "HELMR_E2E_TOKEN is not set")
        let text = EndToEnd.environment[repositoryKey] ?? EndToEnd.defaultRepository
        let repository = try #require(RunnerConfig.parseRepository(text), "\(repositoryKey) is not owner/repo")
        let hex = String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(8))
        let name = EndToEnd.prefix + hex
        config = RunnerConfig(owner: repository.owner, repo: repository.repo, runnerName: name, labels: [name],
                              kind: .isolated(IsolatedSettings(engine: kind, cpus: 1, memoryGB: 2)))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-e2e-home-\(hex)")
        try #require(home.standardizedFileURL != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL)
        paths = HelmrPaths(home: home)
        defaults = ScratchDefaults("e2e-\(hex)")
        transport = GitHubTransport(token: { token })
        github = GitHubClient(owner: repository.owner, repo: repository.repo, transport: transport)
        engine = engines.engine(for: config.isolated!)
        containerfile = try #require(RunnerImage.bundledContainerfile())
        try #require(RunnerConfig.isValidRunnerName(name) && name.hasPrefix(EndToEnd.prefix))
    }

    /// Helmr starts: a new fleet and image builds over the same home, its timer running, and the
    /// stored runners added, as AppModel.load does. Call with the engine running.
    @discardableResult
    func launch() async throws -> Launch {
        if !noted { try await noteEngineBefore() }
        let images = ImageBuilds(contextRoot: paths.imageContextDir)
        // The owner's runners share the image in the app's one fleet: a stand-in holds each tag
        // that was here before, so nothing here deletes it.
        for tag in existingTags {
            _ = await images.use(tag, runner: "e2e-stand-in \(tag)", engineKey: ImageBuilds.engineKey(config.isolated!))
        }
        let transport = transport, engines = engines
        let fleet = Fleet(FleetEnvironment(
            paths: paths, service: FakeService(), registrar: FakeRegistrar(),
            history: HistoryStore(fileURL: paths.historyFile),
            makeGitHub: { GitHubClient(owner: $0.owner, repo: $0.repo, transport: transport) },
            makeEngine: { engines.engine(for: $0) }, images: images, containerfile: containerfile))
        let settings = settings
        for stored in settings.runners {
            await fleet.add(stored, paused: settings.pausedRunners.contains(stored.serviceLabel), watchQueue: false)
        }
        let launch = Launch(fleet: fleet, images: images, timer: Task { await fleet.run() })
        launches.append(launch)
        return launch
    }

    /// Notes the runner images on the engine and the images other runners' containers use. Once.
    func noteEngineBefore() async throws {
        guard !noted else { return }
        try #require(await engine.isRunning(), "\(config.isolated!.engine.displayName) is not running")
        existingTags = try await engine.images(repository: RunnerImage.repository)
        let running = try await engine.helmrContainers().filter { !EndToEnd.isOurs($0) && $0.state == .running }
        ownersImages = Set(running.compactMap { $0.image ?? $0.labels[ContainerLabels.image] })
        noted = true
        EndToEnd.say("before: runner images \(existingTags), used by other runners' containers \(ownersImages.sorted())")
    }

    /// IsolatedSetup.run with the services HelmrApp gives it, the fleet's AppModel calls inlined.
    func setUp(_ launch: Launch, building: @escaping @Sendable (BuildProgress) -> Void = { _ in },
               report: @Sendable (IsolatedSetup.Step) -> Void = { _ in }) async throws -> ForkApprovalPolicy? {
        let fleet = launch.fleet, defaults = defaults, isolated = config.isolated!
        return try await IsolatedSetup.run(config, services: IsolatedSetup.Services(
            github: GitHubClient(owner: config.owner, repo: config.repo, transport: transport),
            engine: engines.engine(for: isolated), images: launch.images,
            containerfile: containerfile,
            add: { config in // AppModel.setupAdded
                SettingsStore(defaults: defaults.make()).add(config)
                await fleet.add(config, paused: false, watchQueue: false)
                await fleet.refresh(config.serviceLabel, forceRemote: true)
            },
            status: { config in
                await fleet.refresh(config.serviceLabel)
                return await fleet.statuses().first { $0.config.serviceLabel == config.serviceLabel }
            },
            remove: { config in // AppModel.setupRemoved
                let settings = SettingsStore(defaults: defaults.make())
                settings.setPaused(true, config)
                do {
                    _ = try await fleet.remove(config.serviceLabel, deleteFolder: true)
                } catch {
                    return false
                }
                settings.remove(config)
                return true
            }), building: building, report: report).forkPolicy
    }

    func containers() async throws -> [ContainerInfo] { try await engine.containers(labelled: label) }

    func listed() async throws -> RemoteRunner? { try await github.runner(named: config.runnerName) }

    /// GitHub's word for the runner: online, offline, or missing.
    func listing() async throws -> String {
        guard let runner = try await listed() else { return "missing" }
        return runner.busy ? "busy" : runner.isOnline ? "online" : "offline"
    }

    func status(_ launch: Launch) async -> RunnerStatus? {
        await launch.fleet.statuses().first { $0.config.serviceLabel == label }
    }

    /// The image a container was started from, as the engine reports it.
    func imageReference(of id: String) async throws -> String {
        let commands = ProcessCommandRunner()
        switch config.isolated!.engine {
        case .appleContainer:
            let result = try await commands.run(AppleContainerEngine.defaultExecutable, ["inspect", id],
                                                environment: [:], cwd: nil, timeout: 30)
            struct Inspect: Decodable {
                struct Configuration: Decodable { struct Image: Decodable { let reference: String }; let image: Image }
                let configuration: Configuration
            }
            return try JSONDecoder().decode([Inspect].self, from: Data(result.stdout.utf8)).first?.configuration.image.reference ?? ""
        default:
            let docker = try #require(DockerCLI.locate())
            let result = try await commands.run(docker, ["--context", config.isolated!.dockerContext!, "inspect",
                                                         "--format", "{{.Config.Image}}", id],
                                                environment: [:], cwd: nil, timeout: 30)
            return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The tag setup builds or finds: the latest Linux runner and `containerfile`.
    func expectedTag() async throws -> String {
        let release = try await github.latestLinuxRunnerRelease()
        return RunnerImage(runnerVersion: release.version, containerfile: containerfile).tag
    }

    /// Removes the runner through the newest fleet, then every container labelled with a
    /// `helmr-e2e-` runner and every `helmr-e2e-` registration, and the throwaway home.
    func cleanUp() async {
        for launch in launches { launch.timer.cancel() }
        if let newest = launches.last, await newest.fleet.statuses().contains(where: { $0.config.serviceLabel == label }) {
            do { _ = try await newest.fleet.remove(label, deleteFolder: true) } catch {
                EndToEnd.say("cleanup: the fleet's remove threw \(error)")
            }
        }
        await EndToEnd.sweepContainers(on: engine)
        await EndToEnd.sweepRegistrations(owner: config.owner, repo: config.repo, transport: transport)
        // A tripwire for this test's own safety, not a check of Helmr: the stand-ins hold these.
        for tag in ownersImages where (try? await engine.imageExists(tag)) == false {
            Issue.record("the image \(tag), used by another runner's container, is gone")
        }
        if startedColima, case .colima = config.isolated!.engine, let colima = DockerCLI.locateColima() {
            let stopped = try? await ProcessCommandRunner().run(colima, ["stop", "--profile", "default"],
                                                               environment: [:], cwd: nil, timeout: 300)
            EndToEnd.say("cleanup: colima stop exited \(stopped.map { String($0.exitCode) } ?? "-")")
        }
        try? FileManager.default.removeItem(at: paths.home)
        defaults.discard()
    }
}

struct Launch: Sendable {
    let fleet: Fleet
    let images: ImageBuilds
    let timer: Task<Void, Never>

    /// Helmr quits: the engine CLIs end, the containers stay, and nothing checks any more.
    func quit() {
        fleet.detachContainers()
        timer.cancel()
    }
}

/// Records what GitHub says about a runner every second, while the test does something else.
final class Observer: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    private var task: Task<Void, Never>?

    init(_ world: World) {
        let github = world.github, name = world.config.runnerName
        task = Task { [weak self] in
            while !Task.isCancelled {
                let word: String
                do {
                    let runner = try await github.runner(named: name)
                    word = runner.map { $0.busy ? "busy" : $0.isOnline ? "online" : "offline" } ?? "missing"
                } catch { word = "error" }
                self?.note(word)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func note(_ word: String) {
        lock.withLock { if seen.last != word { seen.append(word) } }
    }

    /// A scenario that threw before `stop()` must not leave it asking GitHub.
    deinit { task?.cancel() }

    /// The distinct answers in order, each once per run of equal answers.
    func stop() -> [String] {
        task?.cancel()
        return lock.withLock { seen }
    }
}

@Suite(.serialized, .enabled(if: EndToEnd.enabled)) struct EndToEndTests {
    // 1. Setup on Apple container: GitHub lists the runner online, one container, the right image.
    @Test(.timeLimit(.minutes(15))) func appleSetUp() async throws {
        try await EndToEnd.scenario("1 apple setup", engine: .appleContainer, repositoryKey: "HELMR_E2E_REPO_APPLE") { world in
            let launch = try await world.launch()
            let expected = try await world.expectedTag()
            // Setup's own limit, counted from when setup starts, not from when it returns.
            let limit = IsolatedSupervisor.connectTimeout + 60
            let clock = ContinuousClock()
            let setupStart = clock.now
            _ = try await world.setUp(launch)
            let took = clock.now - setupStart
            EndToEnd.say("1: setup returned in \(EndToEnd.seconds(took))")
            let rest = max(0, limit - (Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18))
            let online = try await EndToEnd.poll(rest, every: 1) { try await world.listing() == "online" }
            #expect(online != nil, "GitHub must list the runner online within \(Int(limit)) s of setup starting")
            EndToEnd.say("1: GitHub listed it online \(EndToEnd.seconds(clock.now - setupStart)) after setup started (limit \(Int(limit)) s)")
            let found = try await world.containers()
            #expect(found.count == 1, "one container: \(found.map(\.id))")
            let container = try #require(found.first)
            #expect(container.state == .running)
            #expect(container.labels[ContainerLabels.image] == expected, "the image label")
            #expect(try await world.imageReference(of: container.id).hasSuffix(expected), "the image it runs")
            #expect(RunnerImage.runnerVersion(fromTag: expected) != nil && expected.hasPrefix("helmr-runner:"))
            #expect(await world.status(launch)?.details.isolated?.imageTag == expected)
            EndToEnd.say("1: container \(container.id) from \(expected)")
        }
    }

    // 2. Pause, then Resume, on Apple container.
    @Test(.timeLimit(.minutes(15))) func applePauseAndResume() async throws {
        try await EndToEnd.scenario("2 apple pause/resume", engine: .appleContainer, repositoryKey: "HELMR_E2E_REPO_APPLE") { world in
            let launch = try await world.launch()
            _ = try await world.setUp(launch)
            #expect(try await EndToEnd.poll(60) { try await world.listing() == "online" } != nil)
            let before = try #require(try await world.containers().first).id

            let observer = Observer(world)
            let (_, pauseTook) = try await EndToEnd.timed {
                world.settings.setPaused(true, world.config) // AppModel.pause
                try await launch.fleet.pause(world.label)
            }
            let gone = try await EndToEnd.poll(60, every: 1) {
                guard try await world.containers().isEmpty else { return false }
                return try await world.listed() == nil
            }
            try? await Task.sleep(for: .seconds(2))
            let seen = observer.stop()
            #expect(gone != nil, "within 60 s of Pause: no container, and GitHub does not list the runner")
            EndToEnd.say("2: pause returned in \(EndToEnd.seconds(pauseTook)); container and registration gone \(gone.map(EndToEnd.seconds) ?? "never") after; GitHub said \(seen)")
            #expect(await world.status(launch)?.state == .stopped)

            let (_, resumeTook) = try await EndToEnd.timed {
                try await launch.fleet.resume(world.label) // AppModel.resume
                world.settings.setPaused(false, world.config)
            }
            var after: String?
            let back = try await EndToEnd.poll(240) {
                let found = try await world.containers().filter { $0.state == .running }
                guard found.count == 1 else { return false }
                after = found[0].id
                return try await world.listing() == "online"
            }
            #expect(back != nil, "after Resume: a fresh container, online on GitHub")
            #expect(after != nil && after != before, "a fresh container, not \(before)")
            #expect(try await world.containers().count == 1)
            EndToEnd.say("2: resume returned in \(EndToEnd.seconds(resumeTook)); online again \(back.map(EndToEnd.seconds) ?? "never") after; container \(before) -> \(after ?? "none")")
        }
    }

    // 3. Remove on Apple container: no container, no registration, no issued-ids file. Whether the
    // image goes is not asserted: it is shared with the owner's runner (see the suite's notes).
    @Test(.timeLimit(.minutes(15))) func appleRemove() async throws {
        try await EndToEnd.scenario("3 apple remove", engine: .appleContainer, repositoryKey: "HELMR_E2E_REPO_APPLE") { world in
            let launch = try await world.launch()
            _ = try await world.setUp(launch)
            #expect(try await EndToEnd.poll(60) { try await world.listing() == "online" } != nil)
            #expect(FileManager.default.fileExists(atPath: world.paths.issuedRunnerIDs(world.config).path))
            let tag = try await world.expectedTag()

            // As AppModel.remove, keeping the folder, so the issued-ids file must go by itself.
            world.settings.setPaused(true, world.config)
            let (outcome, took) = try await EndToEnd.timed { try await launch.fleet.remove(world.label, deleteFolder: false) }
            world.settings.remove(world.config)
            #expect(outcome == .deregistered)
            #expect(try await world.containers().isEmpty)
            #expect(try await world.engine.helmrContainers().filter { $0.labels[ContainerLabels.runner] == world.label }.isEmpty)
            #expect(try await world.listed() == nil, "GitHub lists nothing named \(world.config.runnerName)")
            #expect(!FileManager.default.fileExists(atPath: world.paths.issuedRunnerIDs(world.config).path))
            let kept = try await world.engine.imageExists(tag)
            EndToEnd.say("3: remove returned \(outcome) in \(EndToEnd.seconds(took)); \(tag) \(kept ? "kept" : "deleted"); held before: \(world.existingTags)")
        }
    }

    // 4. Colima: setup builds the image, then Remove leaves no container, no registration and no image.
    @Test(.timeLimit(.minutes(40))) func colimaSetUpAndRemove() async throws {
        try await EndToEnd.scenario("4 colima", engine: .colima, repositoryKey: "HELMR_E2E_REPO_DOCKER") { world in
            let engine = world.engine
            try #require(engine.isInstalled(), "Colima and the docker CLI must be installed")
            let docker = try #require(DockerCLI.locate())
            func currentContext() async throws -> String {
                try await ProcessCommandRunner().run(docker, ["context", "show"], environment: [:], cwd: nil, timeout: 15)
                    .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let contextBefore = try await currentContext()
            if !(await engine.isRunning()) {
                // The product's own start (`colima start --activate=false`), before setup, so the
                // images already on Colima can be noted before anything could delete one.
                world.startedColima = true
                let (_, took) = try await EndToEnd.timed { try await engine.start() }
                EndToEnd.say("4: started Colima in \(EndToEnd.seconds(took))")
            }
            #expect(try await currentContext() == contextBefore, "the current Docker context must not change")
            // The scenario must see its own image built and deleted. When the bundled tag is on
            // Colima already (left by an earlier run), it builds a tag of its own instead: the
            // bundled Containerfile plus a comment naming the runner, which changes the hash only.
            try await world.noteEngineBefore()
            let bundled = try await world.expectedTag()
            if world.existingTags.contains(bundled) {
                world.containerfile += "\n# \(world.config.runnerName): a test-only tag\n"
                EndToEnd.say("4: \(bundled) was on Colima already; building a test-only tag")
            }
            let launch = try await world.launch()
            let tag = try await world.expectedTag()
            try #require(!world.existingTags.contains(tag), "the scenario's tag must be new on Colima")

            final class Steps: @unchecked Sendable {
                let lock = NSLock()
                var steps: [(IsolatedSetup.Step, ContinuousClock.Instant)] = []
                var progress: [BuildProgress] = []
            }
            let heard = Steps()
            let (_, took) = try await EndToEnd.timed {
                try await world.setUp(launch, building: { progress in heard.lock.withLock { heard.progress.append(progress) } },
                                      report: { step in heard.lock.withLock { heard.steps.append((step, .now)) } })
            }
            let (steps, progress) = heard.lock.withLock { (heard.steps, heard.progress) }
            let buildStart = steps.first { $0.0 == .buildingImage }?.1
            let buildEnd = steps.first { $0.0 == .startingContainer }?.1
            let build = buildStart.flatMap { start in buildEnd.map { $0 - start } }
            EndToEnd.say("4: setup returned in \(EndToEnd.seconds(took)); image \(tag) built in \(build.map(EndToEnd.seconds) ?? "?")")
            EndToEnd.say("4: build steps heard: \(progress.map { $0.finishing ? "finishing" : "\($0.summary) \($0.label)" })")
            #expect(!progress.isEmpty, "a build reports its steps")

            #expect(try await EndToEnd.poll(60) { try await world.listing() == "online" } != nil, "GitHub lists it online")
            let found = try await world.containers()
            #expect(found.count == 1 && found.first?.state == .running, "one container in context colima: \(found.map(\.id))")
            if let id = found.first?.id { #expect(try await world.imageReference(of: id).hasSuffix(tag)) }

            world.settings.setPaused(true, world.config)
            let (outcome, removeTook) = try await EndToEnd.timed { try await launch.fleet.remove(world.label, deleteFolder: true) }
            world.settings.remove(world.config)
            #expect(outcome == .deregistered)
            #expect(try await world.containers().isEmpty)
            #expect(try await world.listed() == nil)
            #expect(try await !engine.imageExists(tag), "no other runner uses Colima: the image the scenario built goes")
            #expect(try await currentContext() == contextBefore, "the current Docker context must not change")
            let left = try await engine.images(repository: RunnerImage.repository)
            EndToEnd.say("4: remove returned \(outcome) in \(EndToEnd.seconds(removeTook)); runner images left on Colima: \(left)")
        }
    }

    // 6. Kiri: setup, a real job from `kiri.yml` runs on the runner and passes, then Remove leaves
    // no container and no registration, and the current Docker context never changes.
    @Test(.timeLimit(.minutes(40)), .enabled(if: EndToEnd.environment["HELMR_E2E_REPO_KIRI"] != nil))
    func kiriRunsAJob() async throws {
        try await EndToEnd.scenario("6 kiri", engine: .kiri, repositoryKey: "HELMR_E2E_REPO_KIRI") { world in
            let engine = world.engine
            try #require(engine.isInstalled(), "Kiri must be installed")
            let docker = try #require(DockerCLI.locate())
            func currentContext() async throws -> String {
                try await ProcessCommandRunner().run(docker, ["context", "show"], environment: [:], cwd: nil, timeout: 15)
                    .stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let contextBefore = try await currentContext()
            if !(await engine.isRunning()) {
                let (_, took) = try await EndToEnd.timed { try await engine.start() }
                EndToEnd.say("6: started Kiri in \(EndToEnd.seconds(took))")
            }
            let capacity = await engine.capacity()
            EndToEnd.say("6: Kiri gives containers \(capacity.map { "\($0.cpus) CPUs, \($0.memoryGB) GB" } ?? "an unknown size")")
            #expect((capacity?.memoryGB ?? 0) > 1, "Kiri reports its VM's memory")

            let launch = try await world.launch()
            let (_, took) = try await EndToEnd.timed { try await world.setUp(launch) }
            EndToEnd.say("6: setup returned in \(EndToEnd.seconds(took))")
            #expect(try await EndToEnd.poll(60) { try await world.listing() == "online" } != nil, "GitHub lists it online")
            let found = try await world.containers()
            #expect(found.count == 1 && found.first?.state == .running, "one container in context kiri: \(found.map(\.id))")

            // The job: dispatched with the runner's own label, so only this runner can take it.
            let repo = "repos/\(world.config.owner)/\(world.config.repo)"
            let name = world.config.runnerName
            let dispatch = try JSONSerialization.data(withJSONObject: ["ref": "main", "inputs": ["label": name]])
            _ = try await world.transport.send("POST", "\(repo)/actions/workflows/kiri.yml/dispatches", body: dispatch)
            struct Runs: Decodable {
                struct Run: Decodable { let id: Int; let display_title: String; let status: String; let conclusion: String? }
                let workflow_runs: [Run]
            }
            var run: Runs.Run?
            let ran = try await EndToEnd.poll(600, every: 5) {
                let data = try await world.transport.send("GET", "\(repo)/actions/runs",
                                                         query: [URLQueryItem(name: "event", value: "workflow_dispatch"),
                                                                 URLQueryItem(name: "per_page", value: "20")])
                run = try JSONDecoder().decode(Runs.self, from: data).workflow_runs.first { $0.display_title == "kiri on \(name)" }
                return run?.status == "completed"
            }
            EndToEnd.say("6: run \(run.map { String($0.id) } ?? "-") \(run?.conclusion ?? "not finished") after \(ran.map(EndToEnd.seconds) ?? "10 min")")
            #expect(run?.conclusion == "success", "the job passes on Kiri")
            if let id = run?.id {
                struct Jobs: Decodable { struct Job: Decodable { let runner_name: String? }; let jobs: [Job] }
                let data = try await world.transport.send("GET", "\(repo)/actions/runs/\(id)/jobs")
                let runners = try JSONDecoder().decode(Jobs.self, from: data).jobs.map(\.runner_name)
                #expect(runners == [name], "the job ran on this runner: \(runners)")
            }
            // After the job a fresh container waits for the next one.
            #expect(try await EndToEnd.poll(120) { try await world.listing() == "online" } != nil, "online again after the job")

            world.settings.setPaused(true, world.config)
            let (outcome, removeTook) = try await EndToEnd.timed { try await launch.fleet.remove(world.label, deleteFolder: true) }
            world.settings.remove(world.config)
            #expect(outcome == .deregistered)
            #expect(try await world.containers().isEmpty)
            #expect(try await world.listed() == nil)
            #expect(try await currentContext() == contextBefore, "the current Docker context must not change")
            EndToEnd.say("6: remove returned \(outcome) in \(EndToEnd.seconds(removeTook))")
        }
    }

    // 5. Helmr quits and starts again while the container waits for a job: one container, one runner.
    @Test(.timeLimit(.minutes(15))) func appleRelaunchWhileWaiting() async throws {
        try await EndToEnd.scenario("5 apple relaunch", engine: .appleContainer, repositoryKey: "HELMR_E2E_REPO_APPLE") { world in
            let first = try await world.launch()
            _ = try await world.setUp(first)
            #expect(try await EndToEnd.poll(60) { try await world.listing() == "online" } != nil)
            let before = try #require(try await world.containers().first).id
            first.quit()

            let observer = Observer(world)
            let (second, _) = try await EndToEnd.timed { try await world.launch() }
            var most = 0
            var now: [String] = []
            let settled = try await EndToEnd.poll(300) {
                let running = try await world.containers().filter { $0.state == .running }
                most = max(most, running.count)
                now = running.map(\.id)
                guard running.count == 1, await world.status(second)?.state == .online else { return false }
                return try await world.listing() == "online"
            }
            let seen = observer.stop()
            #expect(settled != nil, "after the relaunch: one container, online")
            #expect(most <= 1, "never two running containers for the runner")
            #expect(try await world.containers().count == 1, "the container from before the relaunch is not left behind")
            let adopted = now == [before]
            EndToEnd.say("5: settled \(settled.map(EndToEnd.seconds) ?? "never") after the relaunch; \(adopted ? "adopted \(before)" : "replaced \(before) with \(now)"); most running at once \(most); GitHub said \(seen)")
        }
    }
}
