import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

@Test func anEmptySwitchHasNoToken() async {
    let credentials = CredentialSwitch()
    #expect(await credentials.token() == nil)
    await credentials.invalidate() // harmless with nothing behind it
}

@Test func theSwitchFollowsTheProviderInUse() async throws {
    let first = InMemoryTokenStore()
    try first.save("token-one", account: KeychainTokenStore.account)
    let second = InMemoryTokenStore()
    try second.save("token-two", account: KeychainTokenStore.account)

    let credentials = CredentialSwitch(CredentialProvider(source: .pastedToken, keychain: first, gh: nil))
    #expect(await credentials.token() == "token-one")

    await credentials.use(CredentialProvider(source: .pastedToken, keychain: second, gh: nil))
    #expect(await credentials.token() == "token-two")

    await credentials.use(nil)
    #expect(await credentials.token() == nil)
}

@Test func invalidatingTheSwitchMakesTheActiveProviderAskTheCLIAgain() async {
    let commands = FakeCommands()
    commands.result = CommandResult(exitCode: 0, stdout: "gho_example\n")
    let gh = GHCLI(executable: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), commands: commands)
    let credentials = CredentialSwitch(CredentialProvider(source: .githubCLI, keychain: InMemoryTokenStore(), gh: gh))
    _ = await credentials.token()
    _ = await credentials.token()
    #expect(commands.calls.count == 1) // cached
    await credentials.invalidate()
    _ = await credentials.token()
    #expect(commands.calls.count == 2) // asked again
}

@Test func aTransportBuiltOnceSeesTheNewCredential() async throws {
    let store = InMemoryTokenStore()
    let credentials = CredentialSwitch()
    // The closures an app would hand to GitHubTransport(token:invalidateToken:).
    let token: @Sendable () async -> String? = { await credentials.token() }
    #expect(await token() == nil)
    try store.save("later", account: KeychainTokenStore.account)
    await credentials.use(CredentialProvider(source: .pastedToken, keychain: store, gh: nil))
    #expect(await token() == "later")
}
