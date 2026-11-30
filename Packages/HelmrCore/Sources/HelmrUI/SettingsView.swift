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
    let onSignIn: () -> Void
    let onShowLogs: () -> Void
    let onQuit: () -> Void

    public init(model: AppModel, account: AccountInfo, version: String, onSignIn: @escaping () -> Void,
                onShowLogs: @escaping () -> Void, onQuit: @escaping () -> Void) {
        self.model = model
        self.account = account
        self.version = version
        self.onSignIn = onSignIn
        self.onShowLogs = onShowLogs
        self.onQuit = onQuit
    }

    public var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            gitHub.tabItem { Label("GitHub", systemImage: "person.crop.circle") }
            about.tabItem { Label("About", systemImage: "info.circle") }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func setting(_ title: String, _ caption: String?, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.switch)
    }

    /// The General tab's form. Internal so the README screenshot can draw it without the tab bar,
    /// which AppKit does not capture offscreen.
    var general: some View {
        Form {
            setting("Open Helmr at login", "So your runners are watched after a restart.",
                    isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
            setting("Notify me when a runner needs me", "Also when Helmr repairs one.", isOn: $model.notify)
            setting("Keep this Mac awake for jobs",
                    "While a job is queued or running. Closing the lid still sleeps the Mac, and a sleeping Mac cannot see new jobs.",
                    isOn: $model.keepAwake)
            setting("Also on battery", nil, isOn: $model.allowOnBattery)
                .disabled(!model.keepAwake)
        }
        .formStyle(.grouped)
    }

    private var gitHub: some View {
        Form {
            LabeledContent("Account", value: account.line)
            LabeledContent("Connected with", value: sourceText)
            Button("Sign In Again…", action: onSignIn)
        }
        .formStyle(.grouped)
    }

    private var sourceText: String {
        switch account.source {
        case .githubCLI: "Your GitHub CLI login"
        case .pastedToken: "A token in your Keychain"
        case nil: "Nothing yet"
        }
    }

    private var about: some View {
        Form {
            LabeledContent("Helmr", value: version)
            Text("Helmr wraps GitHub’s official Actions runner (MIT licence) and does not modify it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Show Logs in Finder", action: onShowLogs)
            VStack(alignment: .leading, spacing: 2) {
                Button("Quit Helmr", action: onQuit)
                Text("Your runners keep running.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
