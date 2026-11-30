import HelmrCore
import Observation
import SwiftUI

/// Who Helmr is connected as. The app fills it in; the settings window shows it.
@MainActor @Observable
public final class AccountInfo {
    public var login: String?
    public var source: CredentialSource?
    /// The last lookup of the login failed, so `login` is unknown rather than absent.
    public var lookupFailed = false
    public init() {}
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

    private var general: some View {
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
            LabeledContent("Account", value: accountText)
            LabeledContent("Connected with", value: sourceText)
            Button("Sign In Again…", action: onSignIn)
        }
        .formStyle(.grouped)
    }

    private var accountText: String {
        if let login = account.login { return login }
        // A credential is in use; GitHub just did not say whose it is.
        if account.source != nil, account.lookupFailed { return "Connected (GitHub could not be reached)" }
        return "Not connected"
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
