import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

@Test func locatesTheFirstExecutableCandidate() {
    let found = GHCLI.locate(candidates: ["/nope/gh", "/opt/homebrew/bin/gh", "/usr/local/bin/gh"],
                             isExecutable: { $0 != "/nope/gh" })
    #expect(found?.path == "/opt/homebrew/bin/gh")
    #expect(GHCLI.locate(candidates: ["/nope/gh"], isExecutable: { _ in false }) == nil)
}

@Test func asksTheCLIForItsToken() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: "gho_example\n")
    let gh = GHCLI(executable: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), commands: commands)
    #expect(await gh.token() == "gho_example")
    #expect(commands.calls.first?.executable == "/opt/homebrew/bin/gh")
    #expect(commands.calls.first?.arguments == ["auth", "token", "--hostname", "github.com"])
}

@Test func aSignedOutCLIGivesNoToken() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 1, stdout: "", stderr: "no oauth token found for github.com")
    #expect(await GHCLI(executable: URL(fileURLWithPath: "/x/gh"), commands: commands).token() == nil)
    commands.result = CommandResult(exitCode: 0, stdout: "  \n")
    #expect(await GHCLI(executable: URL(fileURLWithPath: "/x/gh"), commands: commands).token() == nil)
}

@Test func theCLITokenIsFetchedOnceUntilInvalidated() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: "gho_one\n")
    let provider = CredentialProvider(
        source: .githubCLI, keychain: InMemoryTokenStore(),
        gh: GHCLI(executable: URL(fileURLWithPath: "/x/gh"), commands: commands))

    #expect(await provider.token() == "gho_one")
    #expect(await provider.token() == "gho_one")
    #expect(commands.calls.count == 1)

    commands.result = CommandResult(exitCode: 0, stdout: "gho_two\n")
    await provider.invalidate()
    #expect(await provider.token() == "gho_two")
    #expect(commands.calls.count == 2)
}

@Test func aPastedTokenComesFromTheKeychain() async throws {
    let keychain = InMemoryTokenStore()
    let provider = CredentialProvider(source: .pastedToken, keychain: keychain, gh: nil)
    #expect(await provider.token() == nil)
    try keychain.save("github_pat_example", account: KeychainTokenStore.account)
    #expect(await provider.token() == "github_pat_example")
}

@Test func theCLISourceWithoutACLIGivesNoToken() async {
    let provider = CredentialProvider(source: .githubCLI, keychain: InMemoryTokenStore(), gh: nil)
    #expect(await provider.token() == nil)
}
