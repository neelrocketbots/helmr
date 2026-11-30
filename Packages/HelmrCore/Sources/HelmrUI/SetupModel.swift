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

    public init(owner: String, name: String, isPrivate: Bool, hasRunner: Bool) {
        self.owner = owner
        self.name = name
        self.isPrivate = isPrivate
        self.hasRunner = hasRunner
    }

    public var id: String { "\(owner)/\(name)" }
    public var selectable: Bool { isPrivate && !hasRunner }
    public var note: String {
        if hasRunner { return "already has a runner" }
        return isPrivate ? "private" : "public · not allowed"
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

    public init(gh: GHCLI?, keychain: any TokenStoring, credentials: CredentialSwitch,
                makeAccount: @escaping (_ token: @escaping @Sendable () async -> String?) -> any GitHubAccountAPI,
                settings: SettingsStore, hostName: String,
                runSetup: @escaping @Sendable (RunnerConfig, @escaping @Sendable (RunnerSetup.Step) -> Void) async throws -> Void,
                onAdded: @escaping (RunnerConfig) async -> Void,
                onSignedIn: @escaping () async -> Void = {}) {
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
    public var selectedID: String? {
        didSet {
            guard selectedID != oldValue, let choice = selected else { return }
            runnerName = RunnerConfig.defaultRunnerName(hostName: services.hostName, repo: choice.name)
            labelsText = choice.name
        }
    }

    private let services: SetupServices
    private let startAtChoose: Bool
    private var running: Task<Void, any Error>?

    public init(services: SetupServices, startAtChoose: Bool) {
        self.services = services
        self.startAtChoose = startAtChoose
        // The GitHub CLI is the default when it is installed. Without it the token field is the
        // only way in, whatever was used before.
        source = services.gh == nil ? .pastedToken : (services.settings.credentialSource ?? .githubCLI)
    }

    // MARK: Derived

    public var hasCLI: Bool { services.gh != nil }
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
    }

    public var doneTitle: String {
        guard let repo = added?.repo, !repo.isEmpty else { return "Your next job will run on this Mac" }
        return "Your next \(repo) job will run on this Mac"
    }

    /// The line to paste into a workflow, for the runner just added or the one being configured.
    public var runsOnLine: String {
        let used = added?.labels ?? labels
        return "runs-on: [\((["self-hosted"] + used).joined(separator: ", "))]"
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

        let existing = Set(services.settings.runners.map(\.slug))
        repositories = found.map {
            RepoChoice(owner: $0.owner, name: $0.name, isPrivate: $0.isPrivate,
                       hasRunner: existing.contains("\($0.owner)-\($0.name)"))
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

    public func addRunner() async {
        guard canAdd, let choice = selected else { return }
        await run(RunnerConfig(owner: choice.owner, repo: choice.name, runnerName: runnerName, labels: labels))
    }

    /// After a failure, runs setup again for the same repository, runner name and labels.
    public func tryAgain() async {
        guard case .failed = stage, let attempted else { return }
        await run(attempted)
    }

    private func run(_ config: RunnerConfig) async {
        stage = .working
        step = nil
        added = nil
        attempted = config
        cleanupIncomplete = false
        let runSetup = services.runSetup
        let task = Task { [weak self] in
            try await runSetup(config) { step in
                Task { @MainActor in self?.step = step }
            }
        }
        running = task
        do {
            try await task.value
            await services.onAdded(config)
            added = config
            if let index = repositories.firstIndex(where: { $0.owner == config.owner && $0.name == config.repo }) {
                repositories[index].hasRunner = true
            }
            stage = .done
        } catch is CancellationError {
            stage = .choose
        } catch let failure as RunnerSetup.Failure {
            switch failure {
            case .incompleteCleanup, .nameNowListed: cleanupIncomplete = true
            default: break
            }
            stage = .failed(failure.explanation)
        } catch {
            stage = .failed(error.localizedDescription)
        }
        running = nil
        step = nil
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
        selectedID = repositories.first(where: \.selectable)?.id
        stage = .choose
    }
}

/// One line of the live checklist the setup window shows while it works.
public struct StepRow: Identifiable, Equatable {
    public enum State { case done, current, waiting }
    public var title: String
    public var state: State
    public var id: String { title }

    public init(title: String, state: State) {
        self.title = title
        self.state = state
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

    /// Before the first step is reported, the first line counts as under way.
    static func checklist(current: RunnerSetup.Step?) -> [StepRow] {
        let position = current?.rawValue ?? 0
        return wording.map { item in
            if item.step.rawValue < position { return StepRow(title: item.done, state: .done) }
            if item.step.rawValue == position { return StepRow(title: item.current, state: .current) }
            return StepRow(title: item.waiting, state: .waiting)
        }
    }
}
