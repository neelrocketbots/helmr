import Foundation
import Testing
import HelmrCore
@testable import HelmrTestSupport
@testable import HelmrUI

@MainActor private final class SetupRig {
    let suite = "helmr-setup-\(UUID().uuidString)"
    let defaults: UserDefaults
    let settings: SettingsStore
    let keychain = InMemoryTokenStore()
    let credentials = CredentialSwitch()
    let account = FakeAccount()
    let ghCommands = FakeCommands()
    var hasCLI = true
    var setupCalls: [RunnerConfig] = []
    var setupError: (any Error)?
    var setupDelay: Duration = .zero
    var added: [RunnerConfig] = []

    init() {
        defaults = UserDefaults(suiteName: suite)!
        settings = SettingsStore(defaults: defaults)
        ghCommands.result = CommandResult(exitCode: 0, stdout: "gho_example\n")
        account.repos = .success([
            RepoSummary(owner: "acme", name: "widget", isPrivate: true),
            RepoSummary(owner: "acme", name: "gadget", isPrivate: true),
            RepoSummary(owner: "acme", name: "site", isPrivate: false),
        ])
    }

    deinit { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

    func model(startAtChoose: Bool = false) -> SetupModel {
        let gh = hasCLI ? GHCLI(executable: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), commands: ghCommands) : nil
        return SetupModel(services: SetupServices(
            gh: gh, keychain: keychain, credentials: credentials, account: account, settings: settings,
            hostName: "Example’s MacBook Pro",
            // Runs on the main actor, so it can read and write the rig directly.
            runSetup: { @MainActor [weak self] config, progress in
                guard let self else { return }
                self.setupCalls.append(config)
                progress(.installing)
                if self.setupDelay > .zero { try await Task.sleep(for: self.setupDelay) }
                if let error = self.setupError { throw error }
            },
            onAdded: { [weak self] in self?.added.append($0) }), startAtChoose: startAtChoose)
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
    #expect(model.repositories.map(\.note) == ["private", "already has a runner", "public · not allowed"])
    #expect(model.repositories.map(\.selectable) == [true, false, false])
    #expect(model.selectedID == "acme/widget") // the first one that can be chosen
    #expect(model.runnerName == "Examples-MacBook-Pro-widget")
    #expect(model.labelsText == "widget")
    #expect(model.canAdd)
    #expect(rig.settings.credentialSource == .githubCLI)
    #expect(await rig.credentials.token() == "gho_example")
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
    let stored = rig.defaults.persistentDomain(forName: rig.suite) ?? [:]
    #expect(!stored.values.contains { "\($0)".contains("github_pat_example") })
}

@MainActor @Test func aRejectedTokenExplainsAndStays() async {
    let rig = SetupRig()
    rig.account.login = .failure(.unauthorized)
    let model = rig.model()
    await model.connect()
    #expect(model.stage == .connect)
    #expect(model.connectError == GitHubError.unauthorized.explanation)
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

@MainActor @Test func addRunnerCannotRunTwice() async {
    let rig = SetupRig()
    rig.setupDelay = .milliseconds(250)
    let model = rig.model()
    await model.connect()
    async let first: Void = model.addRunner()
    try? await Task.sleep(for: .milliseconds(60))
    #expect(model.stage == .working)
    await model.addRunner() // a second click while it works
    await first
    #expect(rig.setupCalls.count == 1)
    #expect(model.stage == .done)
}

@MainActor @Test func cancelReturnsToChoosing() async {
    let rig = SetupRig()
    rig.setupDelay = .seconds(30)
    let model = rig.model()
    await model.connect()
    async let running: Void = model.addRunner()
    try? await Task.sleep(for: .milliseconds(60))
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
