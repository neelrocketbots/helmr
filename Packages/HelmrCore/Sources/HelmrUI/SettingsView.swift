import HelmrCore
import Observation
import SwiftUI

/// Who Helmr is connected as. The app fills it in; the settings window shows it.
@MainActor @Observable
public final class AccountInfo {
    /// Why the last lookup of the login failed.
    public enum Problem: Equatable, Sendable {
        /// GitHub rejected the credential.
        case rejected
        /// A credential source is chosen, but it gave no credential to send (the Keychain item is
        /// gone, or the GitHub CLI is signed out), so GitHub was never asked.
        case missing
        /// GitHub did not answer: the network, its rate limit or a server error.
        case unreachable
    }

    public var login: String?
    public var source: CredentialSource?
    public private(set) var problem: Problem?
    public init() {}

    public func noCredential() {
        login = nil
        problem = nil
    }

    public func lookupSucceeded(_ login: String) {
        self.login = login
        problem = nil
    }

    /// Looks up who `source`'s credential belongs to. `token` gives the credential in use and
    /// `login` asks GitHub with it.
    public func refresh(source: CredentialSource?, token: () async -> String?,
                        login: () async throws -> String) async {
        self.source = source
        // With no credential there is no one to ask about.
        guard source != nil else {
            noCredential()
            return
        }
        // GitHub never sees a missing credential, so it cannot have rejected it.
        guard await token() != nil else {
            self.login = nil
            problem = .missing
            return
        }
        do {
            lookupSucceeded(try await login())
        } catch {
            lookupFailed(error)
        }
    }

    public func lookupFailed(_ error: any Error) {
        login = nil
        problem = switch error as? GitHubError {
        case .unauthorized: .rejected
        case .transport, .rateLimited: .unreachable
        case .http(let code) where code >= 500: .unreachable
        default: nil
        }
    }

    /// The Account line in Settings.
    public var line: String {
        if let login { return login }
        switch problem {
        case .rejected: return "Not signed in (GitHub rejected the sign-in)"
        case .missing: return "Not signed in"
        // A credential is in use; GitHub just did not say whose it is.
        case .unreachable where source != nil: return "Connected (GitHub could not be reached)"
        default: return "Not connected"
        }
    }
}

public struct SettingsView: View {
    @Bindable var model: AppModel
    let account: AccountInfo
    let version: String
    /// Nil when this build has no updater; the update rows are then left out.
    let updates: UpdatesModel?
    let onSignIn: () -> Void
    let onShowLogs: () -> Void
    let onQuit: () -> Void

    public init(model: AppModel, account: AccountInfo, version: String, updates: UpdatesModel? = nil,
                onSignIn: @escaping () -> Void, onShowLogs: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.model = model
        self.account = account
        self.version = version
        self.updates = updates
        self.onSignIn = onSignIn
        self.onShowLogs = onShowLogs
        self.onQuit = onQuit
    }

    /// One pane, no tabs: three short groups sit straight on the window, as in System Settings,
    /// instead of a tab box around a group box around the rows.
    public var body: some View {
        Form {
            Section("General") { general }
            Section("GitHub") { gitHub }
            Section("About") { about }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 440)
    }

    private func setting(_ title: String, _ caption: String?, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
            if let caption { Text(caption) }
        }
        .toggleStyle(.switch)
        .tint(Brand.accent)
        // The title stays the switch's name; the caption explains it.
        .accessibilityLabel(title)
        .accessibilityHint(caption ?? "")
    }

    private func value(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private var workFolderLimit: some View {
        let title = "Clean up work folders"
        let caption = "When a runner's work folder passes this size, Helmr empties it between jobs. The next job rebuilds what it needs."
        return Picker(selection: $model.workFolderLimitGB) {
            ForEach(SettingsStore.workFolderLimitChoices, id: \.self) { gb in
                Text(gb == 0 ? "Off" : "\(gb) GB").tag(gb)
            }
        } label: {
            Text(title)
            Text(caption)
        }
        .accessibilityLabel(title)
        .accessibilityHint(caption)
    }

    @ViewBuilder private var general: some View {
        setting("Open Helmr at login", "So your runners are watched after a restart.",
                isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
        setting("Notify me when a runner needs me", "Also when Helmr repairs one.", isOn: $model.notify)
        setting("Keep this Mac awake for jobs",
                "While a job is queued or running. Closing the lid still sleeps the Mac.",
                isOn: $model.keepAwake)
        // Indented: it only refines the switch above it.
        setting("Also on battery", nil, isOn: $model.allowOnBattery)
            .padding(.leading, 16)
            .disabled(!model.keepAwake)
        workFolderLimit
        if let updates {
            setting("Check for updates automatically", "Once a day. Helmr asks before installing one.",
                    isOn: Binding(get: { updates.automaticallyChecks }, set: { updates.setAutomatic($0) }))
        }
    }

    @ViewBuilder private var gitHub: some View {
        value("Account", account.line)
        value("Connected with", sourceText)
        HStack {
            Spacer()
            Button("Sign In Again…", action: onSignIn)
        }
    }

    private var sourceText: String {
        switch account.source {
        case .githubCLI: "Your GitHub CLI login"
        case .pastedToken: "A token in your Keychain"
        case nil: "Nothing yet"
        }
    }

    @ViewBuilder private var about: some View {
        LabeledContent("Helmr") {
            HStack(spacing: 10) {
                Text(version).textSelection(.enabled)
                if let updates {
                    Button("Check for Updates…") { updates.checkNow() }
                        .disabled(!updates.canCheck)
                }
            }
        }
        HStack {
            Button("Show Logs in Finder", action: onShowLogs)
            Spacer()
            Button("Quit Helmr", action: onQuit)
        }
        Text("Quitting Helmr leaves your runners running, and a job in an isolated runner’s container finishes; no new container starts until Helmr is back. Helmr wraps GitHub’s official Actions runner (MIT licence) and does not modify it.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
