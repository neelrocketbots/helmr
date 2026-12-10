import Foundation
import HelmrCore
import Observation

/// One repository in the setup list.
public struct RepoChoice: Identifiable, Equatable, Sendable {
    public var owner: String
    public var name: String
    public var isPrivate: Bool
    /// Helmr already runs a runner for it on this Mac.
    public var hasRunner: Bool
    /// The runner being set up is isolated, so a public repository may be chosen.
    public var allowsPublic: Bool

    public init(owner: String, name: String, isPrivate: Bool, hasRunner: Bool, allowsPublic: Bool = false) {
        self.owner = owner
        self.name = name
        self.isPrivate = isPrivate
        self.hasRunner = hasRunner
        self.allowsPublic = allowsPublic
    }

    public var id: String { "\(owner)/\(name)" }
    public var selectable: Bool { (isPrivate || allowsPublic) && !hasRunner }
    public var note: String {
        if hasRunner { return "already has a runner" }
        if isPrivate { return "private" }
        return allowsPublic ? "public" : "public · needs an isolated runner"
    }
}

@MainActor public struct SetupServices {
    public var gh: GHCLI?
    public var keychain: any TokenStoring
    public var credentials: CredentialSwitch
    /// An account client that signs in with this token, and with nothing else. Setup checks a
    /// candidate credential through it before saving or switching to anything.
    public var makeAccount: (_ token: @escaping @Sendable () async -> String?) -> any GitHubAccountAPI
    public var settings: SettingsStore
    /// This Mac's name, for the default runner name.
    public var hostName: String
    /// Runs the real setup for one runner, reporting each step.
    public var runSetup: @Sendable (RunnerConfig, @escaping @Sendable (RunnerSetup.Step) -> Void) async throws -> Void
    public var onAdded: (RunnerConfig) async -> Void
    /// A credential was checked and is now in use.
    public var onSignedIn: () async -> Void
    /// The engines on this Mac, for the Engine step.
    public var detectEngines: @Sendable () async -> [EngineStatus]
    /// Runs the setup of an isolated runner, reporting each step and the image build's progress.
    /// The flag says the limits are the defaults, to be fitted to the engine (`IsolatedSetup.run`'s
    /// `fitLimits`). Returns the runner as set up and a public repository's fork approval policy.
    public var runIsolatedSetup: @Sendable (RunnerConfig, Bool, @escaping @Sendable (IsolatedSetup.Step) -> Void,
                                            @escaping @Sendable (BuildProgress) -> Void) async throws
        -> IsolatedSetup.Outcome
    /// This Mac's CPUs and memory in GB: the most a container can be given.
    public var machineCPUs: Int
    public var machineMemoryGB: Int

    public init(gh: GHCLI?, keychain: any TokenStoring, credentials: CredentialSwitch,
                makeAccount: @escaping (_ token: @escaping @Sendable () async -> String?) -> any GitHubAccountAPI,
                settings: SettingsStore, hostName: String,
                runSetup: @escaping @Sendable (RunnerConfig, @escaping @Sendable (RunnerSetup.Step) -> Void) async throws -> Void,
                onAdded: @escaping (RunnerConfig) async -> Void,
                onSignedIn: @escaping () async -> Void = {},
                detectEngines: @escaping @Sendable () async -> [EngineStatus] = { [] },
                runIsolatedSetup: @escaping @Sendable (RunnerConfig, Bool, @escaping @Sendable (IsolatedSetup.Step) -> Void,
                                                       @escaping @Sendable (BuildProgress) -> Void)
                    async throws -> IsolatedSetup.Outcome = { config, _, _, _ in
                        IsolatedSetup.Outcome(config: config, forkPolicy: nil)
                    },
                machineCPUs: Int = ProcessInfo.processInfo.activeProcessorCount,
                machineMemoryGB: Int = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)) {
        self.detectEngines = detectEngines
        self.runIsolatedSetup = runIsolatedSetup
        self.machineCPUs = machineCPUs
        self.machineMemoryGB = machineMemoryGB
        self.gh = gh
        self.keychain = keychain
        self.credentials = credentials
        self.makeAccount = makeAccount
        self.settings = settings
        self.hostName = hostName
        self.runSetup = runSetup
        self.onAdded = onAdded
        self.onSignedIn = onSignedIn
    }
}

/// The setup window's state: connect GitHub, choose a repository, watch it happen.
@MainActor @Observable
public final class SetupModel {
    public enum Stage: Equatable {
        case connect, choose, working, done
        case failed(String)
    }

    /// The pages of the `choose` stage, in order. The Engine page is shown only for an isolated runner.
    public enum Page: Int, CaseIterable, Sendable {
        case runnerType, engine, repository
    }

    public enum RunnerType: Sendable {
        /// On this Mac, as you: macOS jobs, private repositories only.
        case thisMac
        /// A fresh Linux container per job: Linux jobs, public repositories allowed.
        case isolated
    }

    public private(set) var stage: Stage = .connect
    public private(set) var login: String?
    public private(set) var connectError: String?
    public private(set) var isConnecting = false
    public private(set) var repositories: [RepoChoice] = []
    /// The step setup is on while the stage is `working`.
    public private(set) var step: RunnerSetup.Step?
    /// The runner the last setup created.
    public private(set) var added: RunnerConfig?
    /// The runner the current or last setup tried to create. Try Again uses it unchanged.
    public private(set) var attempted: RunnerConfig?
    /// The failed setup could not undo everything it did, or GitHub now lists a runner with the
    /// name that Helmr left alone, and its message says what is left.
    public private(set) var cleanupIncomplete = false
    /// The account the GitHub CLI is signed in to, looked up when the window opens. Shown on
    /// the Connect step; nothing uses it until Continue.
    public private(set) var cliLogin: String?

    public var source: CredentialSource
    public var pastedToken = ""
    public var search = ""
    public var runnerName = ""
    public var labelsText = ""
    public var advancedOpen = false
    /// The Engine page's "Advanced: CPUs and memory", separate from the Repository page's.
    public var engineAdvancedOpen = false
    public private(set) var page: Page = .runnerType
    public var runnerType: RunnerType = .thisMac {
        didSet {
            guard runnerType != oldValue else { return }
            for index in repositories.indices { repositories[index].allowsPublic = runnerType == .isolated }
            if selected?.selectable != true { selectedID = repositories.first(where: \.selectable)?.id }
        }
    }
    public private(set) var engines: [EngineStatus] = []
    public private(set) var isDetectingEngines = false
    public var engineID: EngineKind? {
        didSet {
            guard engineID != oldValue, let engine = chosenEngine else { return }
            let limits = IsolatedSettings.defaults(engine: engine.kind, dockerContext: engine.dockerContext,
                                                   machineCPUs: services.machineCPUs,
                                                   machineMemoryGB: services.machineMemoryGB)
            showLimits(limits.cpus, limits.memoryGB)
            limitsChosen = false
        }
    }
    public var cpus = IsolatedSettings.defaultCPUs {
        didSet { if cpus != oldValue, !showingLimits { limitsChosen = true } }
    }
    public var memoryGB = IsolatedSettings.defaultMemoryGB {
        didSet { if memoryGB != oldValue, !showingLimits { limitsChosen = true } }
    }
    /// The user changed the CPUs or memory since the engine was chosen. Until then the limits are
    /// the defaults, and setup lowers them to what the engine gives containers.
    public private(set) var limitsChosen = false
    /// Helmr, not the user, is setting the limits.
    private var showingLimits = false
    /// Whether the last setup was asked to fit the limits. Try Again asks the same.
    private var attemptedFits = false
    /// The isolated setup's step while the stage is `working`.
    public private(set) var isolatedStep: IsolatedSetup.Step?
    /// How far the isolated setup's image build has got, once it says.
    public private(set) var buildProgress: BuildProgress?
    /// For a public repository just set up: which fork pull requests need approval.
    public private(set) var forkPolicy: ForkApprovalPolicy?
    public var selectedID: String? {
        didSet {
            guard selectedID != oldValue, let choice = selected else { return }
            runnerName = RunnerConfig.defaultRunnerName(hostName: services.hostName, repo: choice.name)
            labelsText = choice.name
        }
    }

    private let services: SetupServices
    private let startAtChoose: Bool
    private var running: Task<RunnerConfig, any Error>?

    public init(services: SetupServices, startAtChoose: Bool) {
        self.services = services
        self.startAtChoose = startAtChoose
        // The GitHub CLI is the default when it is installed. Without it the token field is the
        // only way in, whatever was used before.
        source = services.gh == nil ? .pastedToken : (services.settings.credentialSource ?? .githubCLI)
    }

    private func showLimits(_ newCPUs: Int, _ newMemoryGB: Int) {
        showingLimits = true
        cpus = newCPUs
        memoryGB = newMemoryGB
        showingLimits = false
    }

    // MARK: Derived

    public var hasCLI: Bool { services.gh != nil }
    public var chosenEngine: EngineStatus? { engines.first { $0.kind == engineID && $0.choosable } }
    public var maxCPUs: Int { services.machineCPUs }
    public var maxMemoryGB: Int { services.machineMemoryGB }

    /// The step bar: the pages this setup goes through, then Set up.
    public var stepTitles: [String] {
        runnerType == .isolated ? ["Runner type", "Engine", "Repository", "Set up"] : ["Runner type", "Repository", "Set up"]
    }

    /// Where the step bar stands.
    public var stepIndex: Int {
        let skipped = runnerType == .isolated ? 0 : 1
        switch stage {
        case .connect: return 0
        case .choose: return page == .runnerType ? 0 : page.rawValue - (page == .repository ? skipped : 0)
        case .working, .done, .failed: return stepTitles.count - 1
        }
    }

    public var canContinue: Bool {
        switch page {
        case .runnerType: !isDetectingEngines
        case .engine: !isDetectingEngines && chosenEngine != nil && cpus >= 1 && memoryGB >= 1
        case .repository: false
        }
    }

    /// What isolation covers, for the Engine page.
    public var isolationNote: String {
        "Each job runs in a fresh Linux container that is deleted afterwards. A job cannot see your files, your Keychain or another job’s files. It can reach your network and the internet. On Docker Desktop, Colima and Kiri the containers share the engine’s virtual machine; on Apple container each one is its own."
    }

    /// The limits line under the engine list.
    public var limitsNote: String {
        "Each job gets up to \(cpus) CPUs and \(memoryGB) GB of memory."
    }
    public var selected: RepoChoice? { repositories.first { $0.id == selectedID } }

    public var filtered: [RepoChoice] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return repositories }
        return repositories.filter { $0.id.lowercased().contains(query) }
    }

    private var labels: [String] {
        labelsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public var nameProblem: String? {
        RunnerConfig.isValidRunnerName(runnerName) ? nil
            : "Use letters, digits, hyphens, underscores and full stops, up to 64 characters."
    }

    public var canAdd: Bool {
        stage == .choose && selected?.selectable == true && nameProblem == nil
            && (runnerType == .thisMac || chosenEngine != nil)
    }

    public var doneTitle: String {
        let isolated = (added?.isolated ?? nil) != nil
        let place = isolated ? "in a fresh container" : "on this Mac"
        guard let repo = added?.repo, !repo.isEmpty else { return "Your next job will run \(place)" }
        return "Your next \(repo) job will run \(place)"
    }

    /// The line to paste into a workflow, for the runner just added or the one being configured.
    /// An isolated runner runs Linux jobs, so its line says so.
    public var runsOnLine: String {
        let used = added?.labels ?? labels
        let isolated = added.map { $0.isolated != nil } ?? (runnerType == .isolated)
        return "runs-on: [\((["self-hosted"] + (isolated ? ["Linux"] : []) + used).joined(separator: ", "))]"
    }

    /// The warning on the Done page for a public repository whose fork pull requests can run
    /// without the owner's approval.
    public var forkWarning: String? {
        guard let forkPolicy, forkPolicy.isWeakerThanAllExternal else { return nil }
        return AnswerBuilder.forkAdvice(forkPolicy)
    }

    // MARK: Steps

    /// Call when the window opens. With a stored credential it goes straight to the list.
    /// Otherwise it stays on Connect and looks up the GitHub CLI's account.
    public func begin() async {
        if startAtChoose {
            // Set up with the CLI, which has since gone: stay on Connect, which already says to
            // install the CLI or paste a token.
            if services.settings.credentialSource == .githubCLI, services.gh == nil { return }
            await connect()
            guard stage == .connect else { return }
        }
        await lookUpCLIAccount()
    }

    /// Asks GitHub who the CLI is signed in as, through a throwaway account client. It changes
    /// nothing: not the credential in use, the Keychain or the stored source.
    private func lookUpCLIAccount() async {
        guard let gh = services.gh else { return }
        let cli = CredentialProvider(source: .githubCLI, keychain: services.keychain, gh: gh)
        guard await cli.token() != nil else { return }
        cliLogin = try? await services.makeAccount({ await cli.token() }).currentLogin()
    }

    /// Checks the chosen credential, and only then saves it and puts it in use. A credential
    /// GitHub rejects changes nothing: the one in use, the Keychain and the stored source stay.
    public func connect() async {
        guard !isConnecting else { return }
        isConnecting = true
        connectError = nil
        defer { isConnecting = false }

        // The candidate, and what using it would take.
        let provider: CredentialProvider
        let candidate: @Sendable () async -> String?
        var tokenToSave: String?
        switch source {
        case .githubCLI:
            guard let gh = services.gh else {
                connectError = "The GitHub CLI is not installed. Install it with “brew install gh” and run “gh auth login”, or paste a token instead."
                return
            }
            let cli = CredentialProvider(source: .githubCLI, keychain: services.keychain, gh: gh)
            guard await cli.token() != nil else {
                connectError = "The GitHub CLI is not signed in. Run “gh auth login” in Terminal, or paste a token instead."
                return
            }
            provider = cli
            candidate = { await cli.token() }
        case .pastedToken:
            let token = pastedToken.trimmingCharacters(in: .whitespacesAndNewlines)
            let stored = services.keychain.token(account: KeychainTokenStore.account)
            if !token.isEmpty {
                tokenToSave = token
                candidate = { token }
            } else if startAtChoose, let stored {
                candidate = { stored }
            } else {
                connectError = "Paste a token first."
                return
            }
            provider = CredentialProvider(source: .pastedToken, keychain: services.keychain, gh: nil)
        }

        let account = services.makeAccount(candidate)
        let found: [RepoSummary]
        do {
            login = try await account.currentLogin()
            found = try await account.adminRepositories()
        } catch let error as GitHubError {
            fail(error.explanation)
            return
        } catch {
            fail(error.localizedDescription)
            return
        }

        if let tokenToSave {
            do {
                try services.keychain.save(tokenToSave, account: KeychainTokenStore.account)
            } catch {
                fail("The token could not be saved to the Keychain: \(error.localizedDescription)")
                return
            }
            pastedToken = ""
        }
        await services.credentials.use(provider)
        services.settings.credentialSource = source

        // A stored entry this version cannot read still holds its repository's slug.
        let existing = Set(services.settings.runners.map(\.slug)).union(services.settings.unreadableRunnerSlugs)
        repositories = found.map {
            RepoChoice(owner: $0.owner, name: $0.name, isPrivate: $0.isPrivate,
                       hasRunner: existing.contains("\($0.owner)-\($0.name)"),
                       allowsPublic: runnerType == .isolated)
        }
        selectedID = repositories.first(where: \.selectable)?.id
        stage = .choose
        await services.onSignedIn()
    }

    private func fail(_ message: String) {
        login = nil
        connectError = message
        stage = .connect
    }

    /// Continue on the Runner type and Engine pages.
    public func continueToNext() async {
        // A second Continue while engines are being looked for must not start a second look.
        guard stage == .choose, !isDetectingEngines, canContinue else { return }
        switch page {
        case .runnerType:
            guard runnerType == .isolated else {
                page = .repository
                return
            }
            page = .engine
            isDetectingEngines = true
            engines = await services.detectEngines()
            isDetectingEngines = false
            if chosenEngine == nil {
                engineID = (engines.first { $0.availability == .ready } ?? engines.first(where: \.choosable))?.kind
            }
        case .engine:
            page = .repository
        case .repository:
            break
        }
    }

    public func goBack() {
        // The late result of a look for engines belongs to the Engine page.
        guard stage == .choose, !isDetectingEngines else { return }
        switch page {
        case .runnerType: break
        case .engine: page = .runnerType
        case .repository: page = runnerType == .isolated ? .engine : .runnerType
        }
    }

    public func addRunner() async {
        guard canAdd, let choice = selected else { return }
        var kind = RunnerKind.host
        if runnerType == .isolated, let engine = chosenEngine {
            kind = .isolated(IsolatedSettings(engine: engine.kind, dockerContext: engine.dockerContext,
                                              cpus: cpus, memoryGB: memoryGB))
        }
        await run(RunnerConfig(owner: choice.owner, repo: choice.name, runnerName: runnerName, labels: labels,
                               kind: kind),
                  fitLimits: runnerType == .isolated && !limitsChosen)
    }

    /// After a failure, runs setup again for the same repository, runner name and labels.
    public func tryAgain() async {
        guard case .failed = stage, let attempted else { return }
        await run(attempted, fitLimits: attemptedFits)
    }

    private func run(_ config: RunnerConfig, fitLimits: Bool = false) async {
        stage = .working
        step = nil
        isolatedStep = nil
        buildProgress = nil
        forkPolicy = nil
        added = nil
        attempted = config
        attemptedFits = fitLimits
        cleanupIncomplete = false
        let runSetup = services.runSetup
        let runIsolatedSetup = services.runIsolatedSetup
        let task = Task { [weak self] in
            guard config.isolated != nil else {
                try await runSetup(config) { step in
                    Task { @MainActor in self?.step = step }
                }
                return config
            }
            let outcome = try await runIsolatedSetup(config, fitLimits, { step in
                Task { @MainActor in self?.isolatedStep = step }
            }, { progress in
                Task { @MainActor in self?.buildReached(progress) }
            })
            await MainActor.run { self?.forkPolicy = outcome.forkPolicy }
            return outcome.config
        }
        running = task
        do {
            // An isolated runner's limits may have been lowered to the engine's: the runner is
            // kept with them, and the Advanced values show them.
            let config = try await task.value
            if let settings = config.isolated, fitLimits { showLimits(settings.cpus, settings.memoryGB) }
            await services.onAdded(config)
            added = config
            markHasRunner(config)
            stage = .done
        } catch is CancellationError {
            stage = .choose
        } catch let failure as IsolatedSetup.Failure {
            if case .cleanupIncomplete = failure {
                cleanupIncomplete = true
                // The runner stays stored, paused, as a fresh window would show it: only Try Again
                // may set the repository up again, never Back with another engine.
                markHasRunner(config)
            }
            // A cancelled setup may fail on the way out; the person asked to stop, so say nothing.
            stage = task.isCancelled ? .choose : .failed(failure.explanation)
        } catch let failure as RunnerSetup.Failure {
            switch failure {
            case .incompleteCleanup, .nameNowListed: cleanupIncomplete = true
            default: break
            }
            stage = .failed(failure.explanation)
        } catch {
            // Whatever a cancelled setup throws on the way out is not news: the person asked to stop.
            stage = task.isCancelled ? .choose : .failed(error.localizedDescription)
        }
        running = nil
        step = nil
        isolatedStep = nil
        buildProgress = nil
    }

    private func markHasRunner(_ config: RunnerConfig) {
        if let index = repositories.firstIndex(where: { $0.owner == config.owner && $0.name == config.repo }) {
            repositories[index].hasRunner = true
        }
    }

    /// Steps arrive on tasks of their own, maybe out of order: only a higher one counts, and only
    /// while setup works.
    private func buildReached(_ progress: BuildProgress) {
        guard stage == .working, progress.isPast(buildProgress) else { return }
        buildProgress = progress
    }

    /// Cancels a running setup. The stage returns to `choose` once it has cleaned up.
    public func cancel() {
        running?.cancel()
    }

    public func back() {
        if case .failed = stage { stage = .choose }
    }

    public func addAnother() {
        guard stage == .done else { return }
        added = nil
        forkPolicy = nil
        selectedID = repositories.first(where: \.selectable)?.id
        page = .runnerType
        stage = .choose
    }
}

/// One line of the live checklist the setup window shows while it works.
public struct StepRow: Identifiable, Equatable {
    public enum State { case done, current, waiting }
    public var title: String
    public var state: State
    /// How much of a step under way is done, from 0 to 1, when it says.
    public var progress: Double?
    /// The step the row stands for: its title changes as the step goes on, its place does not.
    public var id: String

    public init(title: String, state: State, progress: Double? = nil, id: String? = nil) {
        self.title = title
        self.state = state
        self.progress = progress
        self.id = id ?? title
    }

    /// Rows are alike when they read alike; `id` only keeps a row's place in the list.
    public static func == (lhs: StepRow, rhs: StepRow) -> Bool {
        lhs.title == rhs.title && lhs.state == rhs.state && lhs.progress == rhs.progress
    }
}

public extension SetupModel {
    /// Each step's wording when it is done, under way, and still to come.
    private static let wording: [(step: RunnerSetup.Step, done: String, current: String, waiting: String)] = [
        (.checking, "Checked the repository", "Checking the repository…", "Check the repository"),
        (.installing, "Runner downloaded and verified", "Downloading and verifying the runner…",
         "Download and verify the runner"),
        (.registering, "Registered with GitHub", "Registering with GitHub…", "Register with GitHub"),
        (.starting, "Started the runner", "Starting the runner…", "Start the runner"),
        (.confirming, "GitHub sees the runner", "Waiting for GitHub to see it…", "Wait for GitHub to see it"),
    ]

    private static let isolatedWording: [(step: IsolatedSetup.Step, done: String, current: String, waiting: String)] = [
        (.checking, "Checked the repository", "Checking the repository…", "Check the repository"),
        (.startingEngine, "The engine is running", "Starting the engine…", "Start the engine"),
        (.buildingImage, "Runner image ready", "Building the runner image. The first build takes a few minutes…",
         "Build the runner image"),
        (.startingContainer, "Started the first container", "Starting the first container…",
         "Start the first container"),
        (.confirming, "GitHub sees the runner", "Waiting for GitHub to see it…", "Wait for GitHub to see it"),
    ]

    /// The checklist of an isolated runner's setup. While the image builds, its row says the
    /// step the build has reached, once it says one.
    static func isolatedChecklist(current: IsolatedSetup.Step?, building: BuildProgress? = nil) -> [StepRow] {
        let position = current?.rawValue ?? 0
        return isolatedWording.map { item in
            let id = "isolated.\(item.step)"
            if item.step.rawValue < position { return StepRow(title: item.done, state: .done, id: id) }
            if item.step.rawValue == position {
                if item.step == .buildingImage, let building {
                    let title = building.finishing ? "Finishing the runner image…"
                        : "Building the runner image: \(building.summary)…"
                    return StepRow(title: title, state: .current, progress: building.fraction, id: id)
                }
                return StepRow(title: item.current, state: .current, id: id)
            }
            return StepRow(title: item.waiting, state: .waiting, id: id)
        }
    }

    /// The checklist the working page shows.
    var currentChecklist: [StepRow] {
        attempted?.isolated != nil ? Self.isolatedChecklist(current: isolatedStep, building: buildProgress)
            : Self.checklist(current: step)
    }

    /// Before the first step is reported, the first line counts as under way.
    static func checklist(current: RunnerSetup.Step?) -> [StepRow] {
        let position = current?.rawValue ?? 0
        return wording.map { item in
            let id = "host.\(item.step)"
            if item.step.rawValue < position { return StepRow(title: item.done, state: .done, id: id) }
            if item.step.rawValue == position { return StepRow(title: item.current, state: .current, id: id) }
            return StepRow(title: item.waiting, state: .waiting, id: id)
        }
    }
}
