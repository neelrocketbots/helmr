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

    public var body: some View {
        TabView {
            general.tabItem { Label("General", systemImage: "gearshape") }
            gitHub.tabItem { Label("GitHub", systemImage: "person.crop.circle") }
            about.tabItem { Label("About", systemImage: "info.circle") }
        }
        .padding(8)
        .frame(width: 400)
    }

    private func setting(_ title: String, _ caption: String?, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            // The title stays the switch's accessibility label.
            Toggle(title, isOn: isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
    }

    private func value(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
            Spacer(minLength: 0)
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    /// The General tab. Internal so the README screenshot can draw it without the tab bar, which
    /// AppKit does not capture offscreen.
    var general: some View {
        SettingsCard {
            setting("Open Helmr at login", "So your runners are watched after a restart.",
                    isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
            Divider()
            setting("Notify me when a runner needs me", "Also when Helmr repairs one.", isOn: $model.notify)
            Divider()
            setting("Keep this Mac awake for jobs",
                    "While a job is queued or running. Closing the lid still sleeps the Mac.",
                    isOn: $model.keepAwake)
            Divider()
            setting("Also on battery", nil, isOn: $model.allowOnBattery)
                .disabled(!model.keepAwake)
            if let updates {
                Divider()
                setting("Check for updates automatically", "Once a day. Helmr asks before installing one.",
                        isOn: Binding(get: { updates.automaticallyChecks }, set: { updates.setAutomatic($0) }))
            }
        }
    }

    private var gitHub: some View {
        SettingsCard {
            value("Account", account.line)
            Divider()
            value("Connected with", sourceText)
            Divider()
            HStack {
                Spacer()
                Button("Sign In Again…", action: onSignIn)
            }
        }
    }

    private var sourceText: String {
        switch account.source {
        case .githubCLI: "Your GitHub CLI login"
        case .pastedToken: "A token in your Keychain"
        case nil: "Nothing yet"
        }
    }

    private var about: some View {
        SettingsCard {
            value("Helmr", version)
            if let updates {
                HStack {
                    Spacer()
                    Button("Check for Updates…") { updates.checkNow() }
                        .disabled(!updates.canCheck)
                }
            }
            Divider()
            Text("Helmr wraps GitHub’s official Actions runner (MIT licence) and does not modify it.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("Show Logs in Finder", action: onShowLogs)
                Spacer()
                Button("Quit Helmr", action: onQuit)
            }
            Text("Quitting Helmr leaves your runners running.")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// One rounded group of rows, like a grouped form's section but with tight, fixed spacing: the tab
/// view already frames each tab, and a grouped form's own margins only added space.
private struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quinary, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator.opacity(0.5)))
            .padding(6)
    }
}
