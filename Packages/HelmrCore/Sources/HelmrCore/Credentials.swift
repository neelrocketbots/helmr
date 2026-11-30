import Foundation

/// The GitHub CLI, used only to read the token of an existing login.
public struct GHCLI: Sendable {
    public static let defaultCandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    public static func locate(
        candidates: [String] = defaultCandidates,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> URL? {
        candidates.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    private let executable: URL
    private let commands: any CommandRunning

    public init(executable: URL, commands: any CommandRunning) {
        self.executable = executable
        self.commands = commands
    }

    /// The token arrives on standard output, never on a command line.
    public func token() async -> String? {
        guard let result = try? await commands.run(
            executable, ["auth", "token", "--hostname", "github.com"],
            environment: [:], cwd: nil, timeout: 15), result.exitCode == 0 else { return nil }
        let token = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}

/// Hands out the GitHub token for whichever source the user chose.
public actor CredentialProvider {
    private let source: CredentialSource
    private let keychain: any TokenStoring
    private let gh: GHCLI?
    private var cached: String?

    public init(source: CredentialSource, keychain: any TokenStoring, gh: GHCLI?) {
        self.source = source
        self.keychain = keychain
        self.gh = gh
    }

    public func token() async -> String? {
        switch source {
        case .pastedToken:
            return keychain.token(account: KeychainTokenStore.account)
        case .githubCLI:
            if let cached { return cached }
            cached = await gh?.token()
            return cached
        }
    }

    /// Call when GitHub rejects the token, so the next request asks the CLI again.
    public func invalidate() {
        cached = nil
    }
}

/// The credential currently in use. One transport reads through it for the app's whole life,
/// so switching between the GitHub CLI and a pasted token needs no new clients.
public actor CredentialSwitch {
    private var provider: CredentialProvider?

    public init(_ provider: CredentialProvider? = nil) {
        self.provider = provider
    }

    public func use(_ provider: CredentialProvider?) {
        self.provider = provider
    }

    public func token() async -> String? {
        await provider?.token()
    }

    public func invalidate() async {
        await provider?.invalidate()
    }
}
