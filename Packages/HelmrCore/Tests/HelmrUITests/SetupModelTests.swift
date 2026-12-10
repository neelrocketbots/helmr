import Foundation
import Testing
import HelmrCore
@testable import HelmrTestSupport
@testable import HelmrUI

/// Remembers the token every candidate account offered, in order.
private final class TokenLog: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String?] = []
    var all: [String?] { lock.withLock { tokens } }
    func append(_ token: String?) { lock.withLock { tokens.append(token) } }
}

/// The rig's fake account, reached through the candidate credential setup is checking.
private struct CandidateAccount: GitHubAccountAPI {
    let base: FakeAccount
    let token: @Sendable () async -> String?
    let log: TokenLog
    func currentLogin() async throws -> String {
        log.append(await token())
        return try await base.currentLogin()
    }
    func adminRepositories() async throws -> [RepoSummary] { try await base.adminRepositories() }
}

@MainActor private final class SetupRig {
    let scratch = ScratchDefaults("setup")
    let defaults: UserDefaults
    let settings: SettingsStore
    let keychain = InMemoryTokenStore()
    let credentials = CredentialSwitch()
    let account = FakeAccount()
    let ghCommands = FakeCommands()
    var hasCLI = true
    var setupCalls: [RunnerConfig] = []
    var setupError: (any Error)?
    /// When set, setup waits at it after its first step, so a test can act while it works.
    var setupGate: Gate?
    var added: [RunnerConfig] = []
    var signedIn = 0
    let candidates = TokenLog()
    var engines = [
        EngineStatus(kind: .appleContainer, availability: .notRunning),
        EngineStatus(kind: .dockerDesktop, availability: .notInstalled, dockerContext: "desktop-linux"),
        EngineStatus(kind: .colima, availability: .ready, dockerContext: "colima-work"),
    ]
    var isolatedCalls: [RunnerConfig] = []
    /// Whether each isolated setup was asked to fit the limits to the engine.
    var isolatedFits: [Bool] = []
    /// What the engine gives containers: an isolated setup asked to fit the limits lowers them to it.
    var engineCapacity: (cpus: Int, memoryGB: Int)?
    var isolatedAnswer: Result<ForkApprovalPolicy?, IsolatedSetup.Failure> = .success(nil)
    /// When set, an isolated setup waits at it, then answers even if it was cancelled meanwhile.
    var isolatedGate: Gate?
    /// Thrown by an isolated setup after its gate, when set.
    var isolatedError: (any Error)?
    /// What an isolated setup's image build reports, before its gate.
    var isolatedProgress: [BuildProgress] = []
    /// When set, looking for engines waits at it.
    var detectGate: Gate?
    let detectCalls = DetectCounter()

    init() {
        defaults = scratch.make()
        settings = SettingsStore(defaults: defaults)
        ghCommands.result = CommandResult(exitCode: 0, stdout: "gho_example\n")
        account.repos = .success([
            RepoSummary(owner: "acme", name: "widget", isPrivate: true),
            RepoSummary(owner: "acme", name: "gadget", isPrivate: true),
            RepoSummary(owner: "acme", name: "site", isPrivate: false),
        ])
    }

    deinit { scratch.discard() }

    func model(startAtChoose: Bool = false) -> SetupModel {
        let gh = hasCLI ? GHCLI(executable: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), commands: ghCommands) : nil
        return SetupModel(services: SetupServices(
            gh: gh, keychain: keychain, credentials: credentials,
            makeAccount: { [account, candidates] token in CandidateAccount(base: account, token: token, log: candidates) },
            settings: settings,
            hostName: "Example’s MacBook Pro",
            // Runs on the main actor, so it can read and write the rig directly.
            runSetup: { @MainActor [weak self] config, progress in
                guard let self else { return }
                self.setupCalls.append(config)
                progress(.installing)
                if let gate = self.setupGate { try await gate.pass() }
                if let error = self.setupError { throw error }
            },
            onAdded: { [weak self] in self?.added.append($0) },
            onSignedIn: { [weak self] in self?.signedIn += 1 },
            detectEngines: { [engines, detectGate, detectCalls] in
                detectCalls.bump()
                // Only a later look is held, so a test can have visited the Engine page before.
                if detectCalls.count > 1 { try? await detectGate?.pass() }
                return engines
            },
            runIsolatedSetup: { @MainActor [weak self] config, fitLimits, progress, building in
                guard let self else { return IsolatedSetup.Outcome(config: config, forkPolicy: nil) }
                self.isolatedCalls.append(config)
                self.isolatedFits.append(fitLimits)
                progress(.buildingImage)
                for step in self.isolatedProgress { building(step) }
                if let gate = self.isolatedGate { try? await gate.pass() }
                if let error = self.isolatedError { throw error }
                var fitted = config
                if fitLimits, let capacity = self.engineCapacity, var settings = config.isolated {
                    settings.cpus = min(settings.cpus, capacity.cpus)
                    settings.memoryGB = min(settings.memoryGB, capacity.memoryGB)
                    fitted.kind = .isolated(settings)
                }
                return IsolatedSetup.Outcome(config: fitted, forkPolicy: try self.isolatedAnswer.get())
            },
            machineCPUs: 10, machineMemoryGB: 16), startAtChoose: startAtChoose)
    }
}

@MainActor @Test func connectingWithTheCLIListsRepositories() async {
    let rig = SetupRig()
    rig.settings.add(RunnerConfig(owner: "acme", repo: "gadget", runnerName: "Mac-gadget", labels: ["gadget"]))
    let model = rig.model()
    #expect(model.stage == .connect)
    #expect(model.source == .githubCLI)

    await model.connect()
    #expect(model.stage == .choose)
    #expect(model.login == "acme")
    #expect(model.repositories.map(\.note) == ["private", "already has a runner", "public · needs an isolated runner"])
    #expect(model.repositories.map(\.selectable) == [true, false, false])
    #expect(model.selectedID == "acme/widget") // the first one that can be chosen
    #expect(model.runnerName == "Examples-MacBook-Pro-widget")
    #expect(model.labelsText == "widget")
    #expect(model.canAdd)
    #expect(rig.settings.credentialSource == .githubCLI)
    #expect(await rig.credentials.token() == "gho_example")
    #expect(rig.signedIn == 1) // the app is told, so the fleet looks again
}

@MainActor @Test(.timeLimit(.minutes(1))) func aSecondConnectDuringTheFirstIsIgnored() async {
    let rig = SetupRig()
    let gate = Gate()
    rig.account.gate = gate
    let model = rig.model()
    async let first: Void = model.connect()
    await gate.reached()
    #expect(model.isConnecting)
    await model.connect() // returns at once
    #expect(model.stage == .connect) // the first has not finished
    gate.open()
    await first
    #expect(model.stage == .choose)
    #expect(rig.signedIn == 1) // signed in once, not twice
    #expect(rig.candidates.all == ["gho_example"])
}

@MainActor @Test func connectWithoutACredentialExplains() async {
    let rig = SetupRig()
    rig.hasCLI = false
    var model = rig.model()
    #expect(model.source == .pastedToken) // no CLI: the token field is the way in
    await model.connect()
    #expect(model.stage == .connect)
    #expect(model.connectError == "Paste a token first.")

    model.source = .githubCLI
    await model.connect()
    #expect(model.connectError?.contains("GitHub CLI is not installed") == true)

    rig.hasCLI = true
    rig.ghCommands.result = CommandResult(exitCode: 1, stderr: "no oauth token found")
    model = rig.model()
    await model.connect()
    #expect(model.stage == .connect)
    #expect(model.connectError?.contains("not signed in") == true)
    #expect(rig.settings.credentialSource == nil) // nothing is remembered until it works
}

@MainActor @Test func aPastedTokenGoesToTheKeychainOnly() async {
    let rig = SetupRig()
    let model = rig.model()
    model.source = .pastedToken
    model.pastedToken = "  github_pat_example \n"
    await model.connect()
    #expect(model.stage == .choose)
    #expect(rig.keychain.token(account: KeychainTokenStore.account) == "github_pat_example")
    #expect(model.pastedToken.isEmpty) // not kept in memory after use
    #expect(rig.settings.credentialSource == .pastedToken)
    #expect(await rig.credentials.token() == "github_pat_example")
    #expect(rig.candidates.all == ["github_pat_example"]) // checked before it was saved
    #expect(rig.signedIn == 1)
    let stored = rig.defaults.persistentDomain(forName: rig.scratch.suite) ?? [:]
    #expect(!stored.values.contains { "\($0)".contains("github_pat_example") })
}

@MainActor @Test func aRejectedTokenExplainsAndStays() async throws {
    let rig = SetupRig()
    // A working pasted token is in use.
    try rig.keychain.save("github_pat_old", account: KeychainTokenStore.account)
    rig.settings.credentialSource = .pastedToken
    await rig.credentials.use(CredentialProvider(source: .pastedToken, keychain: rig.keychain, gh: nil))
    rig.account.login = .failure(.unauthorized)
    let model = rig.model()

    model.source = .pastedToken
    model.pastedToken = "github_pat_wrong"
    await model.connect()
    #expect(model.stage == .connect)
    #expect(model.connectError == GitHubError.unauthorized.explanation)
    #expect(rig.candidates.all == ["github_pat_wrong"]) // the new token was the one checked
    #expect(rig.keychain.token(account: KeychainTokenStore.account) == "github_pat_old")
    #expect(await rig.credentials.token() == "github_pat_old")
    #expect(rig.settings.credentialSource == .pastedToken)

    model.source = .githubCLI
    await model.connect()
    #expect(model.stage == .connect)
    #expect(rig.candidates.all.last == "gho_example")
    #expect(await rig.credentials.token() == "github_pat_old") // still the old credential
    #expect(rig.keychain.token(account: KeychainTokenStore.account) == "github_pat_old")
    #expect(rig.settings.credentialSource == .pastedToken)
    #expect(rig.signedIn == 0)
}

@MainActor @Test func withoutTheCLIATokenCanAlwaysBePasted() async {
    let rig = SetupRig()
    rig.hasCLI = false
    rig.settings.credentialSource = .githubCLI // set up with the CLI, which has since gone
    let model = rig.model(startAtChoose: true)
    #expect(model.source == .pastedToken)
    await model.begin()
    #expect(model.stage == .connect)
    #expect(!model.hasCLI) // the Connect step says to install the CLI or paste a token
    #expect(model.connectError == nil) // and says it once

    model.pastedToken = "github_pat_example"
    await model.connect()
    #expect(model.stage == .choose)
    #expect(rig.settings.credentialSource == .pastedToken)
}

@MainActor @Test func startingAtChooseConnectsQuietly() async {
    let rig = SetupRig()
    rig.settings.credentialSource = .githubCLI
    let model = rig.model(startAtChoose: true)
    await model.begin()
    #expect(model.stage == .choose)

    rig.account.login = .failure(.unauthorized) // the stored credential stopped working
    let broken = rig.model(startAtChoose: true)
    await broken.begin()
    #expect(broken.stage == .connect)
    #expect(broken.connectError == GitHubError.unauthorized.explanation)
}

@MainActor @Test func addingARunnerRunsSetupAndShowsTheWorkflowLine() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    await model.addRunner()

    let expected = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Examples-MacBook-Pro-widget", labels: ["widget"])
    #expect(rig.setupCalls == [expected])
    #expect(rig.added == [expected])
    #expect(model.stage == .done)
    #expect(model.runsOnLine == "runs-on: [self-hosted, widget]")

    model.addAnother()
    #expect(model.stage == .choose)
}

@MainActor @Test func advancedFieldsAreUsed() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    model.runnerName = "Custom-1"
    model.labelsText = " fast, mac ,, "
    await model.addRunner()
    #expect(rig.setupCalls.first?.runnerName == "Custom-1")
    #expect(rig.setupCalls.first?.labels == ["fast", "mac"])
    #expect(model.runsOnLine == "runs-on: [self-hosted, fast, mac]")
}

@MainActor @Test func anInvalidNameOrNoSelectionBlocksAdd() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    model.runnerName = "has space"
    #expect(!model.canAdd)
    #expect(model.nameProblem != nil)
    await model.addRunner()
    #expect(rig.setupCalls.isEmpty)

    model.runnerName = "fine"
    model.selectedID = "acme/site" // public: cannot be chosen
    #expect(!model.canAdd)
    model.selectedID = nil
    #expect(!model.canAdd)
}

@MainActor @Test func choosingAnotherRepositoryRefillsTheDefaults() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    model.selectedID = "acme/gadget"
    #expect(model.runnerName == "Examples-MacBook-Pro-gadget")
    #expect(model.labelsText == "gadget")
}

@MainActor @Test func aFailedSetupExplainsAndGoesBack() async {
    let rig = SetupRig()
    rig.setupError = RunnerSetup.Failure.publicRepository
    let model = rig.model()
    await model.connect()
    await model.addRunner()
    #expect(model.stage == .failed(RunnerSetup.Failure.publicRepository.explanation))
    #expect(rig.added.isEmpty)
    model.back()
    #expect(model.stage == .choose)
}

@MainActor @Test(.timeLimit(.minutes(1))) func addRunnerCannotRunTwice() async {
    let rig = SetupRig()
    let gate = Gate()
    rig.setupGate = gate
    let model = rig.model()
    await model.connect()
    async let first: Void = model.addRunner()
    await gate.reached()
    #expect(model.stage == .working)
    await model.addRunner() // a second click while it works
    gate.open()
    await first
    #expect(rig.setupCalls.count == 1)
    #expect(model.stage == .done)
}

@MainActor @Test(.timeLimit(.minutes(1))) func cancelReturnsToChoosing() async {
    let rig = SetupRig()
    let gate = Gate() // never opened: only the cancel lets setup go on
    rig.setupGate = gate
    let model = rig.model()
    await model.connect()
    async let running: Void = model.addRunner()
    await gate.reached()
    model.cancel()
    await running
    #expect(model.stage == .choose)
    #expect(rig.added.isEmpty)
}

@MainActor @Test func searchFiltersTheList() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    model.search = "GAD"
    #expect(model.filtered.map(\.name) == ["gadget"])
    model.search = "  "
    #expect(model.filtered.count == 3)
}

@MainActor @Test func theChecklistShowsDoneCurrentAndWaiting() {
    let before = SetupModel.checklist(current: nil)
    #expect(before.map(\.state) == [.current, .waiting, .waiting, .waiting, .waiting])
    #expect(before.first?.title == "Checking the repository…")

    let midway = SetupModel.checklist(current: .registering)
    #expect(midway.map(\.state) == [.done, .done, .current, .waiting, .waiting])
    #expect(midway.map(\.title) == [
        "Checked the repository",
        "Runner downloaded and verified",
        "Registering with GitHub…",
        "Start the runner",
        "Wait for GitHub to see it",
    ])

    let last = SetupModel.checklist(current: .confirming)
    #expect(last.last == StepRow(title: "Waiting for GitHub to see it…", state: .current))
}

@MainActor @Test(.timeLimit(.minutes(1))) func tryAgainRunsTheSameSetupAgain() async {
    let rig = SetupRig()
    rig.setupError = RunnerSetup.Failure.notSeenByGitHub(nil)
    let model = rig.model()
    await model.connect()
    model.runnerName = "Custom-1"
    model.labelsText = "fast, mac"
    await model.addRunner()
    #expect(model.stage == .failed(RunnerSetup.Failure.notSeenByGitHub(nil).explanation))
    #expect(!model.cleanupIncomplete)

    // The form changes after the failure; Try Again still uses what failed.
    model.runnerName = "Other-2"
    model.labelsText = "slow"
    model.selectedID = "acme/gadget"
    rig.setupError = nil
    let gate = Gate()
    rig.setupGate = gate
    async let retry: Void = model.tryAgain()
    await gate.reached()
    #expect(model.stage == .working)
    await model.tryAgain() // a second press while it works
    gate.open()
    await retry
    #expect(rig.setupCalls.count == 2)
    #expect(rig.setupCalls[1] == rig.setupCalls[0])
    #expect(rig.setupCalls[0] == RunnerConfig(owner: "acme", repo: "widget", runnerName: "Custom-1", labels: ["fast", "mac"]))
    #expect(model.stage == .done)
    #expect(rig.added == [rig.setupCalls[0]])
}

@MainActor @Test func tryAgainOnlyAfterAFailure() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    await model.tryAgain() // nothing has failed yet
    #expect(rig.setupCalls.isEmpty)
    #expect(model.stage == .choose)
}

@MainActor @Test func anIncompleteCleanupIsKnownUntilTheNextAttempt() async {
    let rig = SetupRig()
    rig.setupError = RunnerSetup.Failure.incompleteCleanup(original: "a", leftover: "b")
    let model = rig.model()
    await model.connect()
    await model.addRunner()
    #expect(model.stage == .failed(RunnerSetup.Failure.incompleteCleanup(original: "a", leftover: "b").explanation))
    #expect(model.cleanupIncomplete)

    rig.setupError = RunnerSetup.Failure.publicRepository
    await model.tryAgain()
    #expect(model.stage == .failed(RunnerSetup.Failure.publicRepository.explanation))
    #expect(!model.cleanupIncomplete)
}

/// A name GitHub now lists after a failed setup is something left, so the window does not say
/// that nothing was.
@MainActor @Test func aNameGitHubNowListsCountsAsLeftBehind() async {
    let rig = SetupRig()
    let failure = RunnerSetup.Failure.nameNowListed(original: "a", runnerName: "Mac-widget")
    rig.setupError = failure
    let model = rig.model()
    await model.connect()
    await model.addRunner()
    #expect(model.stage == .failed(failure.explanation))
    #expect(model.cleanupIncomplete)
}

@MainActor @Test func theCLIAccountIsShownBeforeContinueAndChangesNothing() async throws {
    let rig = SetupRig()
    // A working pasted token is in use.
    try rig.keychain.save("github_pat_old", account: KeychainTokenStore.account)
    rig.settings.credentialSource = .pastedToken
    await rig.credentials.use(CredentialProvider(source: .pastedToken, keychain: rig.keychain, gh: nil))
    let model = rig.model()
    #expect(model.cliLogin == nil)

    await model.begin()
    #expect(model.cliLogin == "acme")
    #expect(rig.candidates.all == ["gho_example"]) // asked with the CLI's token, through a throwaway account
    #expect(model.stage == .connect)
    #expect(model.login == nil)
    #expect(await rig.credentials.token() == "github_pat_old")
    #expect(rig.keychain.token(account: KeychainTokenStore.account) == "github_pat_old")
    #expect(rig.settings.credentialSource == .pastedToken)
    #expect(rig.signedIn == 0)
}

@MainActor @Test func noCLIAccountIsLookedUpWithoutOne() async {
    let rig = SetupRig()
    rig.hasCLI = false
    let model = rig.model()
    await model.begin()
    #expect(model.cliLogin == nil)
    #expect(rig.candidates.all.isEmpty)

    rig.hasCLI = true
    rig.ghCommands.result = CommandResult(exitCode: 1, stderr: "no oauth token found")
    let signedOut = rig.model()
    await signedOut.begin()
    #expect(signedOut.cliLogin == nil)
    #expect(rig.candidates.all.isEmpty) // no token, so GitHub is not asked
}

@MainActor @Test func theDoneTitleNamesTheRepositoryOrNothing() async {
    let rig = SetupRig()
    let model = rig.model()
    #expect(model.doneTitle == "Your next job will run on this Mac")
    await model.connect()
    await model.addRunner()
    #expect(model.doneTitle == "Your next widget job will run on this Mac")
}

@MainActor @Test func setupAsksWhereJobsRunFirst() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    #expect(model.page == .runnerType && model.runnerType == .thisMac)
    #expect(model.stepTitles == ["Runner type", "Repository", "Set up"] && model.stepIndex == 0)
    await model.continueToNext()
    #expect(model.page == .repository && model.stepIndex == 1) // no engine page for a runner on this Mac
    model.goBack()
    #expect(model.page == .runnerType)
}

@MainActor @Test func anIsolatedRunnerChoosesAnEngineAndMayServeAPublicRepository() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    #expect(model.stepTitles == ["Runner type", "Engine", "Repository", "Set up"])
    #expect(model.repositories.map(\.note) == ["private", "private", "public"])
    await model.continueToNext()
    #expect(model.page == .engine && model.stepIndex == 1)
    #expect(model.engines.map(\.choosable) == [true, false, true])
    #expect(model.engineID == .colima) // the one already running
    #expect(model.limitsNote == "Each job gets up to 4 CPUs and 8 GB of memory.")
    model.engineID = .dockerDesktop // not installed: cannot be chosen
    #expect(!model.canContinue)
    model.engineID = .appleContainer // not running: Helmr starts it
    #expect(model.canContinue)
    model.engineID = .colima
    model.cpus = 2
    await model.continueToNext()
    #expect(model.page == .repository && model.stepIndex == 2)

    model.selectedID = "acme/site"
    #expect(model.runsOnLine == "runs-on: [self-hosted, Linux, site]")
    rig.isolatedAnswer = .success(.firstTimeContributors)
    await model.addRunner()
    #expect(model.stage == .done)
    #expect(rig.setupCalls.isEmpty)
    #expect(rig.isolatedCalls.first?.kind == .isolated(
        IsolatedSettings(engine: .colima, dockerContext: "colima-work", cpus: 2, memoryGB: 8)))
    #expect(model.doneTitle == "Your next site job will run in a fresh container")
    #expect(model.forkWarning == "This public repository runs workflows from some outside contributors’ forks without your approval. Require approval for all external contributors.")
    #expect(rig.added.map(\.repo) == ["site"])

    model.addAnother()
    #expect(model.page == .runnerType && model.forkWarning == nil)
    model.runnerType = .thisMac
    #expect(model.repositories.first { $0.name == "site" }?.selectable == false)
}

@MainActor @Test func anIsolatedSetupFailureIsExplained() async {
    let rig = SetupRig()
    rig.isolatedAnswer = .failure(.engineTooSmall("Colima gives containers at most 2 CPUs and 2 GB of memory."))
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    await model.continueToNext()
    await model.addRunner()
    #expect(model.stage == .failed("Colima gives containers at most 2 CPUs and 2 GB of memory."))
    #expect(SetupModel.isolatedChecklist(current: .buildingImage).map(\.state) == [.done, .done, .current, .waiting, .waiting])
    model.back()
    #expect(model.stage == .choose && model.page == .repository)
}

@MainActor @Test func switchingBackToThisMacGreysOutAPublicRepositoryAndMovesTheSelection() async {
    let rig = SetupRig()
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    model.selectedID = "acme/site"
    model.runnerType = .thisMac
    #expect(model.selectedID != "acme/site")
    let site = model.repositories.first { $0.name == "site" }
    #expect(site?.selectable == false)
    #expect(site?.note == "public · needs an isolated runner")
}

@MainActor @Test(.timeLimit(.minutes(1))) func aCancelledIsolatedSetupShowsNoFailure() async {
    let rig = SetupRig()
    let gate = Gate() // never opened: only the cancel lets setup go on
    rig.isolatedGate = gate
    rig.isolatedAnswer = .failure(.notConnected("The first container did not connect."))
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    await model.continueToNext()
    async let running: Void = model.addRunner()
    await gate.reached()
    model.cancel()
    await running
    #expect(model.stage == .choose)
    #expect(rig.added.isEmpty)
}

@MainActor @Test(.timeLimit(.minutes(1))) func theChecklistSaysTheImageBuildsStep() async {
    let rig = SetupRig()
    let gate = Gate()
    rig.isolatedGate = gate
    rig.isolatedProgress = [BuildProgress(step: 1, total: 5), BuildProgress(step: 3, total: 5)]
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    await model.continueToNext()
    async let running: Void = model.addRunner()
    await gate.reached()
    let expected = StepRow(title: "Building the runner image: step 3 of 5…", state: .current, progress: 0.6)
    var polls = 0
    while model.currentChecklist[2] != expected, polls < 10_000 {
        polls += 1
        await Task.yield()
    }
    #expect(model.currentChecklist[2] == expected)
    gate.open()
    await running
    #expect(model.stage == .done)
}

@MainActor @Test func theBuildRowSaysTheStepOnlyWhileItBuilds() {
    let step = BuildProgress(step: 3, total: 5)
    // No step known yet: the first build's sentence.
    #expect(SetupModel.isolatedChecklist(current: .buildingImage)[2]
        == StepRow(title: "Building the runner image. The first build takes a few minutes…", state: .current))
    #expect(SetupModel.isolatedChecklist(current: .buildingImage, building: step)[2]
        == StepRow(title: "Building the runner image: step 3 of 5…", state: .current, progress: 0.6))
    #expect(SetupModel.isolatedChecklist(current: .startingContainer, building: step)[2]
        == StepRow(title: "Runner image ready", state: .done))
    #expect(SetupModel.isolatedChecklist(current: .startingEngine, building: step)[2]
        == StepRow(title: "Build the runner image", state: .waiting))
}

@MainActor @Test func theBuildRowSaysWhenTheImageIsFinishingAndKeepsItsPlace() {
    let finishing = SetupModel.isolatedChecklist(current: .buildingImage, building: .finishing(total: 7))[2]
    #expect(finishing == StepRow(title: "Finishing the runner image…", state: .current, progress: 1))
    // One row whatever it says, so the list does not rebuild it at each step.
    let ids = [SetupModel.isolatedChecklist(current: .startingEngine)[2].id,
               SetupModel.isolatedChecklist(current: .buildingImage)[2].id,
               SetupModel.isolatedChecklist(current: .buildingImage, building: BuildProgress(step: 3, total: 7))[2].id,
               finishing.id,
               SetupModel.isolatedChecklist(current: .confirming)[2].id]
    #expect(Set(ids).count == 1)
    #expect(Set(SetupModel.isolatedChecklist(current: .buildingImage).map(\.id)).count == 5)
    #expect(Set(SetupModel.checklist(current: .installing).map(\.id)).count == 5)
    #expect(SetupModel.checklist(current: .installing)[1].id == SetupModel.checklist(current: .starting)[1].id)
}


final class DetectCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func bump() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

struct OddError: Error {}

@MainActor @Test(.timeLimit(.minutes(1))) func anyErrorAfterACancelShowsNoFailure() async {
    let rig = SetupRig()
    let gate = Gate()
    rig.isolatedGate = gate
    rig.isolatedError = OddError()
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    await model.continueToNext()
    async let running: Void = model.addRunner()
    await gate.reached()
    model.cancel()
    await running
    #expect(model.stage == .choose)
}

@MainActor @Test(.timeLimit(.minutes(1))) func aSecondContinueWhileLookingForEnginesIsIgnored() async {
    let rig = SetupRig()
    let gate = Gate()
    rig.detectGate = gate
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext() // first visit: an engine is now chosen, so a stale one remains
    model.goBack()
    #expect(model.chosenEngine != nil)
    async let second: Void = model.continueToNext()
    await gate.reached()
    #expect(model.isDetectingEngines && model.page == .engine)
    #expect(!model.canContinue)
    await model.continueToNext()
    #expect(model.page == .engine)
    #expect(rig.detectCalls.count == 2)
    gate.open()
    await second
    #expect(rig.detectCalls.count == 2)
    #expect(model.page == .engine)
    #expect(!model.isDetectingEngines)
}

@MainActor @Test(.timeLimit(.minutes(1))) func goingBackWhileLookingForEnginesIsIgnored() async {
    let rig = SetupRig()
    let gate = Gate()
    rig.detectGate = gate
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    model.goBack()
    async let second: Void = model.continueToNext()
    await gate.reached()
    model.goBack()
    #expect(model.page == .engine)
    gate.open()
    await second
    #expect(model.page == .engine)
    model.goBack()
    #expect(model.page == .runnerType)
}

@MainActor @Test func theEngineAndRepositoryAdvancedDisclosuresAreIndependent() {
    let model = SetupRig().model()
    model.engineAdvancedOpen = true
    #expect(!model.advancedOpen)
    model.engineAdvancedOpen = false
    model.advancedOpen = true
    #expect(!model.engineAdvancedOpen)
}

@MainActor @Test func aRepositoryWithAnUnreadableStoredRunnerIsNotOfferedAgain() async throws {
    let rig = SetupRig()
    let stranger = #"{"owner":"acme","repo":"gadget","runnerName":"Mac-gadget","labels":[],"kind":"teleported"}"#
    rig.defaults.set(Data("[\(stranger)]".utf8), forKey: "runners")
    #expect(rig.settings.runners.isEmpty)
    let model = rig.model()
    await model.connect()
    let gadget = try #require(model.repositories.first { $0.name == "gadget" })
    #expect(gadget.hasRunner && !gadget.selectable)
    #expect(model.selectedID == "acme/widget")
}

@MainActor @Test func aRepositoryWithAnIsolatedRunnerUnderItsOwnKeyIsNotOfferedAgain() async throws {
    let rig = SetupRig()
    let later = #"{"owner":"acme","repo":"gadget","runnerName":"Mac-gadget","labels":[],"kind":"isolated","isolated":{"engine":"later-box"}}"#
    rig.defaults.set(Data("[\(later)]".utf8), forKey: "isolatedRunners")
    #expect(rig.settings.runners.isEmpty)
    let model = rig.model()
    await model.connect()
    let gadget = try #require(model.repositories.first { $0.name == "gadget" })
    #expect(gadget.hasRunner && !gadget.selectable)
}

@MainActor @Test func theIsolationNoteSaysWhichEnginesShareAVirtualMachine() {
    let model = SetupRig().model()
    #expect(model.isolationNote.contains("A job cannot see your files, your Keychain or another job’s files."))
    #expect(model.isolationNote.hasSuffix("On Docker Desktop, Colima and Kiri the containers share the engine’s virtual machine; on Apple container each one is its own."))
}

/// A cancelled setup whose cleanup did not finish returns to the list quietly, but its
/// repository counts as having a runner: the paused one it left.
@MainActor @Test(.timeLimit(.minutes(1))) func aCancelledSetupThatLeftARunnerMarksItsRepository() async {
    let rig = SetupRig()
    let gate = Gate() // never opened: only the cancel lets setup go on
    rig.isolatedGate = gate
    rig.isolatedAnswer = .failure(.cleanupIncomplete(original: "Setup was cancelled."))
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    await model.continueToNext()
    model.selectedID = "acme/site"
    async let running: Void = model.addRunner()
    await gate.reached()
    model.cancel()
    await running
    #expect(model.stage == .choose)
    #expect(model.repositories.first { $0.name == "site" }?.hasRunner == true)
    #expect(!model.canAdd)
}

// MARK: Limits fitted to the engine

@MainActor private func isolatedLimits(_ config: RunnerConfig?) -> [Int]? {
    config?.isolated.map { [$0.cpus, $0.memoryGB] }
}

/// Colima's default profile gives 2 CPUs and 2 GiB. Limits the user left alone are lowered to
/// that; the runner saved and the Advanced values shown say so.
@MainActor @Test func defaultLimitsAreFittedToTheEngineAndShown() async {
    let rig = SetupRig()
    rig.engineCapacity = (cpus: 2, memoryGB: 2)
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    #expect(model.cpus == 4 && model.memoryGB == 8)
    await model.continueToNext()
    model.selectedID = "acme/site"
    await model.addRunner()
    #expect(model.stage == .done)
    #expect(rig.isolatedFits == [true])
    #expect(isolatedLimits(rig.added.first) == [2, 2])
    #expect(isolatedLimits(model.added) == [2, 2])
    #expect(model.cpus == 2 && model.memoryGB == 2)
    #expect(model.limitsNote == "Each job gets up to 2 CPUs and 2 GB of memory.")

    // Still the defaults, fitted: the next runner on the same engine is fitted again.
    model.addAnother()
    await model.continueToNext()
    await model.continueToNext()
    model.selectedID = "acme/widget"
    await model.addRunner()
    #expect(rig.isolatedFits == [true, true])
}

/// Limits the user chose are theirs: setup does not lower them, and fails if the engine is smaller.
@MainActor @Test func limitsTheUserChoseAreNotFitted() async {
    let rig = SetupRig()
    rig.engineCapacity = (cpus: 2, memoryGB: 2)
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    model.memoryGB = 6
    await model.continueToNext()
    model.selectedID = "acme/site"
    await model.addRunner()
    #expect(rig.isolatedFits == [false])
    #expect(isolatedLimits(rig.added.first) == [4, 6])

    // Choosing another engine puts its defaults back, and those are fitted again.
    model.addAnother()
    await model.continueToNext()
    model.engineID = .appleContainer
    model.engineID = .colima
    await model.continueToNext()
    model.selectedID = "acme/widget"
    await model.addRunner()
    #expect(rig.isolatedFits == [false, true])
}

@MainActor @Test func anIsolatedCleanupThatDidNotFinishIsNotCalledClean() async {
    let rig = SetupRig()
    rig.isolatedAnswer = .failure(.cleanupIncomplete(original: "The first container did not connect."))
    let model = rig.model()
    await model.connect()
    model.runnerType = .isolated
    await model.continueToNext()
    await model.continueToNext()
    await model.addRunner()
    #expect(model.cleanupIncomplete)
    guard case .failed(let message) = model.stage else {
        Issue.record("not failed: \(model.stage)")
        return
    }
    #expect(message.hasPrefix("The first container did not connect. Helmr could not take the runner out again"))
    // The runner stays stored, paused: Back cannot set the repository up again on another engine.
    let attempted = model.attempted?.repo
    #expect(model.repositories.first { $0.name == attempted }?.hasRunner == true)
    model.back()
    #expect(!model.canAdd)
    await model.tryAgain() // only from the failed page
    #expect(model.stage == .choose)
    rig.isolatedAnswer = .failure(.cleanupIncomplete(original: "The first container did not connect."))
    model.selectedID = "acme/site"
    await model.addRunner()
    #expect(model.repositories.first { $0.name == "site" }?.hasRunner == true)
    rig.isolatedAnswer = .success(nil)
    await model.tryAgain()
    #expect(model.stage == .done && !model.cleanupIncomplete)
}
