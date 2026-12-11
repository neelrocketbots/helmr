import AppKit
import HelmrCore
import HelmrUI
import SwiftUI

@main
struct HelmrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // The app lives in the menu bar; its windows are opened by the delegate. SwiftUI needs a
        // scene, so this one is empty, and its Settings… command (⌘,) opens Helmr's own window.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { delegate.showSettings() }
                        .keyboardShortcut(",")
                }
            }
    }
}

/// Builds the real services and connects the model to the menu bar and the windows.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: AppModel!
    private var statusItem: StatusItemController!
    private var setupServices: ((_ onAdded: @escaping (RunnerConfig) async -> Void) -> SetupServices)!
    private var account: GitHubAccountClient!
    private var credentials: CredentialSwitch!
    private var settings: SettingsStore!
    private var fleet: Fleet!
    private let accountInfo = AccountInfo()
    private let updates = UpdatesModel()
    private var updater: AppUpdater?
    private let setupWindow = HostedWindow(title: "Add Runner")
    private let settingsWindow = HostedWindow(title: "Helmr Settings")
    private var setupModel: SetupModel?
    private var wakeObserver: (any NSObjectProtocol)?
    /// A launch check: build everything, then quit without touching the system.
    private let smoke = CommandLine.arguments.contains("--smoke")
    #if DEBUG
    private let galleryWindow = HostedWindow(title: "Helmr Gallery")
    /// Debug builds only: every panel state from fixtures, and nothing else.
    private let gallery = CommandLine.arguments.contains("--gallery") && !CommandLine.arguments.contains("--smoke")
    #else
    private let gallery = false
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        build()

        #if DEBUG
        if gallery {
            galleryWindow.show { ScrollView([.horizontal, .vertical]) { GalleryView() } }
            return
        }
        #endif

        if smoke {
            // The isolated runners' image recipe is a package resource: it must be in the app.
            // Looked up in the app's own Resources only: the runtime lookup also tries the folder
            // beside the app (for tests), which would hide a bundling mistake in CI's layout.
            guard let resources = Bundle.main.resourceURL,
                  let bundle = Bundle(url: resources.appendingPathComponent("HelmrCore_HelmrCore.bundle")),
                  bundle.url(forResource: "Containerfile", withExtension: nil) != nil else {
                FileHandle.standardError.write(Data("Helmr: the Containerfile is missing from the app bundle\n".utf8))
                exit(1)
            }
            // A launch check: no window, no permission prompt, no fleet activity.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
            return
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.model.didWake() }
        }
        // Opened at once: nothing here waits on GitHub.
        if settings.runners.isEmpty {
            showSetup(startAtChoose: settings.credentialSource != nil)
        }
        Task {
            await model.load()
            model.start()
            await refreshAccount()
            await model.cleanUpShadowedRunners()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The containers keep running; only the engine CLI processes end.
        fleet?.detachContainers()
    }

    private func build() {
        let paths = HelmrPaths()
        let commands = ProcessCommandRunner()
        let settings = SettingsStore()
        let keychain = KeychainTokenStore()
        let gh = GHCLI.locate().map { GHCLI(executable: $0, commands: commands) }
        let credentials = CredentialSwitch(
            settings.credentialSource.map { CredentialProvider(source: $0, keychain: keychain, gh: gh) })
        // One transport for the app's life, so every client shares its ETag cache.
        let transport = GitHubTransport(token: { await credentials.token() },
                                        invalidateToken: { await credentials.invalidate() })
        // Runners start through the app's signed launcher, so Login Items lists them under Helmr.
        let service = LaunchAgentService(paths: paths, commands: commands,
                                         launcher: RunnerLauncher.locate(bundle: Bundle.main.bundleURL))
        let registrar = Registrar(paths: paths, commands: commands)
        let history = HistoryStore(fileURL: paths.historyFile)
        // One image builder for the app's life: setup and the fleet's isolated runners share it,
        // so an image is built once.
        let images = ImageBuilds(contextRoot: paths.imageContextDir)
        let engines = EngineDetector(commands: commands)
        let fleet = Fleet(FleetEnvironment(
            paths: paths, service: service, registrar: registrar, history: history,
            makeGitHub: { GitHubClient(owner: $0.owner, repo: $0.repo, transport: transport) },
            makeEngine: { engines.engine(for: $0) }, images: images,
            // Read afresh at each sweep: setup saves a runner before its first container starts.
            isStoredRunner: { SettingsStore().storesRunner(labelled: $0) },
            // Read afresh at each check, so a change in Settings counts at once.
            workFolderLimit: { SettingsStore().workFolderLimitBytes }))
        self.fleet = fleet
        let notifier = UserNotifier()
        // Neither launch check nor gallery may ask for a permission or touch the login item.
        let inert = smoke || gallery
        if !inert { notifier.requestPermission() }
        let loginItem: any LoginItemControlling = inert ? InertLoginItem() : MainAppLoginItem()
        updater = AppUpdater.start(updates: updates, inert: inert)

        self.settings = settings
        self.credentials = credentials
        account = GitHubAccountClient(transport: transport)
        model = AppModel(services: AppServices(
            fleet: fleet, settings: settings, history: history, paths: paths,
            notifier: notifier, loginItem: loginItem,
            sleepGuard: SleepGuard(asserter: IOPMSleepAsserter(), isOnACPower: PowerSource.isOnACPower),
            isOnACPower: PowerSource.isOnACPower, now: { Date() },
            open: { NSWorkspace.shared.open($0) },
            reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) },
            formatTime: { $0.formatted(date: .omitted, time: .shortened) }))
        model.onSignIn = { [weak self] in self?.showSetup(startAtChoose: false) }
        model.onExplainPublicBlock = { [weak self] in self?.explainPublicBlock() }

        let model = self.model!
        setupServices = { [weak self] onAdded in
            SetupServices(
                gh: gh, keychain: keychain, credentials: credentials,
                // A throwaway transport, so a candidate credential is checked without touching
                // the one in use.
                makeAccount: { token in GitHubAccountClient(transport: GitHubTransport(token: token)) },
                settings: settings,
                hostName: Host.current().localizedName ?? "Mac",
                runSetup: { config, progress in
                    try await RunnerSetup(
                        paths: paths,
                        github: GitHubClient(owner: config.owner, repo: config.repo, transport: transport),
                        installer: RunnerInstaller(cacheDir: paths.cacheDir, commands: commands),
                        registrar: registrar, service: service
                    ).run(config, progress: progress)
                },
                onAdded: onAdded,
                onSignedIn: {
                    // Not tied to the setup window: closing it must not cancel the fleet's check.
                    Task { @MainActor in
                        await model.credentialChanged()
                        await self?.refreshAccount()
                    }
                },
                detectEngines: { await engines.detectAll() },
                runIsolatedSetup: { config, fitLimits, progress, building in
                    guard let isolated = config.isolated else { return IsolatedSetup.Outcome(config: config, forkPolicy: nil) }
                    return try await IsolatedSetup.run(config, fitLimits: fitLimits, services: IsolatedSetup.Services(
                        github: GitHubClient(owner: config.owner, repo: config.repo, transport: transport),
                        engine: engines.engine(for: isolated), images: images,
                        containerfile: RunnerImage.bundledContainerfile(),
                        // The fleet's supervisor starts the first container, and the runner is
                        // saved at once, so a quit during setup's wait leaves nothing orphaned.
                        add: { @MainActor config in await model.setupAdded(config) },
                        status: { config in
                            await fleet.refresh(config.serviceLabel)
                            return await fleet.statuses().first { $0.config.serviceLabel == config.serviceLabel }
                        },
                        remove: { config in await model.setupRemoved(config) }),
                        building: building, report: progress)
                })
        }

        statusItem = StatusItemController(
            model: model,
            onAdd: { [weak self] in
                guard let self else { return }
                self.showSetup(startAtChoose: self.settings.credentialSource != nil)
            },
            onSettings: { [weak self] in self?.showSettings() })
    }

    private func refreshAccount() async {
        await accountInfo.refresh(source: settings.credentialSource, token: { await credentials.token() },
                                  login: { try await account.currentLogin() })
    }

    private func showSetup(startAtChoose: Bool) {
        // Sign In means the Connect step. An open window at another stage is closed first, as if
        // the user had closed it, and opened again at Connect; but a setup under way is never
        // cancelled by it: that window only comes to the front.
        if !startAtChoose, setupWindow.isOpen, setupModel?.stage != .connect, setupModel?.stage != .working {
            setupWindow.close()
        }
        if !setupWindow.isOpen {
            let model = self.model!
            setupModel = SetupModel(services: setupServices { config in await model.added(config) },
                                    startAtChoose: startAtChoose)
            setupWindow.onClose = { [weak self] in
                self?.setupModel?.cancel() // closing the window cancels a setup under way
                self?.setupModel = nil
                Task { await self?.refreshAccount() }
            }
        }
        guard let setupModel else { return }
        setupWindow.show { [setupWindow] in
            SetupView(model: setupModel, onClose: { setupWindow.close() })
        }
    }

    func showSettings() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let model = self.model!
        settingsWindow.show {
            SettingsView(
                model: model, account: accountInfo, version: version,
                updates: updater == nil ? nil : updates,
                onSignIn: { [weak self] in self?.showSetup(startAtChoose: false) },
                onShowLogs: { model.revealServiceLogs() },
                onQuit: { NSApp.terminate(nil) })
        }
    }

    private func explainPublicBlock() {
        let alert = NSAlert()
        alert.messageText = "Why Helmr stops the runner of a public repository"
        alert.informativeText = "Anyone can open a pull request against a public repository. With a self-hosted runner, that pull request’s workflow would run on this Mac as you, with access to your files and your keychain. GitHub advises against self-hosted runners on public repositories for this reason. Make the repository private again to use its runner."
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }
}
