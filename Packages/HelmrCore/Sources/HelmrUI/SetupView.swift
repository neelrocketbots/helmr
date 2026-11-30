import AppKit
import HelmrCore
import SwiftUI

/// The setup window: connect GitHub, choose a repository, watch it happen.
public struct SetupView: View {
    @Bindable var model: SetupModel
    let onClose: () -> Void

    public init(model: SetupModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.stage {
            case .connect: connect
            case .choose: choose
            case .working: working
            case .done: done
            case .failed(let message): failed(message)
            }
        }
        .padding(20)
        .frame(width: 440, alignment: .leading)
        .task { await model.begin() }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Connect

    private var connect: some View {
        Group {
            title("Connect GitHub")
            note("Helmr needs to see your repositories and register runners for the ones you choose.")
            if model.hasCLI {
                Picker("How to connect", selection: $model.source) {
                    Text("GitHub CLI").tag(CredentialSource.githubCLI)
                    Text("Paste a token").tag(CredentialSource.pastedToken)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if model.source == .githubCLI {
                note("Helmr uses the login you already have in the GitHub CLI. It asks the CLI for the token when it needs it and never stores it.")
            } else {
                SecureField("Personal access token", text: $model.pastedToken)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Personal access token")
                note("The token needs Administration (read and write), Actions (read) and Metadata (read) on the repositories you choose. Helmr keeps it in your Keychain.")
                Link("Create a token on GitHub",
                     destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
            }
            if let error = model.connectError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if model.isConnecting { ProgressView().controlSize(.small) }
                Button("Continue") { Task { await model.connect() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isConnecting)
            }
        }
    }

    // MARK: Choose

    private var choose: some View {
        Group {
            title("Which repository should this Mac run jobs for?")
            note("Only private repositories you administer can be chosen.")
            TextField("Search repositories", text: $model.search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.filtered) { choice in
                        repositoryRow(choice)
                    }
                    if model.filtered.isEmpty {
                        note("No repository matches.").padding(10)
                    }
                }
            }
            .frame(height: 190)
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.separator))

            DisclosureGroup("Advanced: runner name and labels", isExpanded: $model.advancedOpen) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Runner name", text: $model.runnerName).textFieldStyle(.roundedBorder)
                    note(model.nameProblem ?? "How this Mac appears in the repository’s runner list.")
                    TextField("Labels", text: $model.labelsText).textFieldStyle(.roundedBorder)
                    note("Workflows pick this runner with \(model.runsOnLine). Separate several labels with commas.")
                }
                .padding(.top, 6)
            }
            HStack {
                if let login = model.login {
                    note("Signed in as \(login) · \(model.source == .githubCLI ? "GitHub CLI" : "token")")
                }
                Spacer()
                Button("Add Runner") { Task { await model.addRunner() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canAdd)
            }
        }
    }

    private func repositoryRow(_ choice: RepoChoice) -> some View {
        let isSelected = model.selectedID == choice.id
        return Button {
            if choice.selectable { model.selectedID = choice.id }
        } label: {
            HStack {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
                Text(choice.id).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(choice.note).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(choice.selectable ? 1 : 0.5)
        .disabled(!choice.selectable)
        .accessibilityLabel("\(choice.id), \(choice.note)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Working, done, failed

    private var working: some View {
        Group {
            title("Setting up \(model.selected?.name ?? "the runner")…")
            VStack(alignment: .leading, spacing: 7) {
                ForEach(SetupModel.checklist(current: model.step)) { row in
                    HStack(spacing: 8) {
                        switch row.state {
                        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .current: ProgressView().controlSize(.small)
                        case .waiting: Image(systemName: "circle").foregroundStyle(.tertiary)
                        }
                        Text(row.title).foregroundStyle(row.state == .waiting ? .secondary : .primary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private var done: some View {
        Group {
            Label {
                title("Your next \(model.added?.repo ?? "") job will run on this Mac")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
            }
            note("Put this line in the jobs you want to run here:")
            HStack {
                Text(model.runsOnLine).font(.body.monospaced()).textSelection(.enabled)
                Spacer()
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.runsOnLine, forType: .string)
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            note("Helmr will keep this runner registered and tell you if it ever needs you.")
            HStack {
                Button("Add Another") { model.addAnother() }
                Spacer()
                Button("Done", action: onClose).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failed(_ message: String) -> some View {
        Group {
            Label {
                title("Setup did not finish")
            } icon: {
                Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).font(.title2)
            }
            Text(message).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            note("Nothing was left running. You can go back and try again.")
            HStack {
                Button("Close", action: onClose)
                Spacer()
                Button("Back") { model.back() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
    }
}
