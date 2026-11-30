import Foundation
import Security
import Testing
@testable import HelmrCore

private func freshDefaults() throws -> (UserDefaults, String) {
    let suite = "helmr-tests-\(UUID().uuidString)"
    return (try #require(UserDefaults(suiteName: suite)), suite)
}

private let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
private let gadget = RunnerConfig(owner: "acme", repo: "gadget", runnerName: "Mac-gadget", labels: ["gadget"])

@Test func settingsStartEmptyWithNotificationsOn() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    #expect(store.runners.isEmpty)
    #expect(store.pausedRunners.isEmpty)
    #expect(store.credentialSource == nil)
    #expect(store.notify == true)
    #expect(store.keepAwake == false && store.allowOnBattery == false && store.detailsOpen == false)
}

@Test func runnersAreAddedReplacedPausedAndRemoved() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)

    store.add(widget)
    store.add(gadget)
    var renamed = widget
    renamed.labels = ["widget", "fast"]
    store.add(renamed) // the same repository again replaces, it does not duplicate
    #expect(SettingsStore(defaults: defaults).runners == [renamed, gadget])

    store.setPaused(true, gadget)
    #expect(store.pausedRunners == [gadget.serviceLabel])
    store.setPaused(false, gadget)
    #expect(store.pausedRunners.isEmpty)

    store.setPaused(true, renamed)
    store.remove(renamed)
    #expect(store.runners == [gadget])
    #expect(store.pausedRunners.isEmpty) // removing a runner forgets that it was paused
}

@Test func preferencesRoundTrip() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.credentialSource = .githubCLI
    store.keepAwake = true
    store.allowOnBattery = true
    store.notify = false
    store.detailsOpen = true
    let reopened = SettingsStore(defaults: defaults)
    #expect(reopened.credentialSource == .githubCLI)
    #expect(reopened.keepAwake && reopened.allowOnBattery && reopened.detailsOpen)
    #expect(reopened.notify == false)
}

@Test func theTokenNeverReachesUserDefaults() throws {
    let (defaults, suite) = try freshDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = SettingsStore(defaults: defaults)
    store.add(widget)
    store.credentialSource = .pastedToken
    let keys = defaults.persistentDomain(forName: suite)?.keys.map { $0.lowercased() } ?? []
    #expect(!keys.contains { $0.contains("token") && $0 != "credentialsource" })
    #expect(!keys.contains("token"))
}

@Test func inMemoryTokenStore() throws {
    let store = InMemoryTokenStore()
    #expect(store.token(account: KeychainTokenStore.account) == nil)
    try store.save("one", account: KeychainTokenStore.account)
    try store.save("two", account: KeychainTokenStore.account)
    #expect(store.token(account: KeychainTokenStore.account) == "two")
    try store.delete(account: KeychainTokenStore.account)
    #expect(store.token(account: KeychainTokenStore.account) == nil)
}

/// Writes one throwaway item to the login keychain and deletes it.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_KEYCHAIN_TESTS"] == "1"))
func keychainTokenStore() throws {
    let service = "app.helmr.token.tests-\(UUID().uuidString)"
    let store = KeychainTokenStore(service: service)
    // Deleted even when a step below fails, so a failed run leaves no item behind.
    defer { try? store.delete(account: "github") }
    func itemCount() -> Int {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecReturnAttributes as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitAll]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return 0 }
        return (found as? [[String: Any]])?.count ?? 0
    }
    #expect(store.token(account: "github") == nil)
    try store.save("one", account: "github")
    try store.save("two", account: "github") // saving again replaces
    #expect(store.token(account: "github") == "two")
    #expect(itemCount() == 1) // updated in place, not added again
    try store.delete(account: "github")
    try store.delete(account: "github") // deleting a missing item is not an error
    #expect(store.token(account: "github") == nil)
    #expect(itemCount() == 0) // nothing left behind
}
