import Foundation
import Security
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private func freshDefaults() -> (UserDefaults, ScratchDefaults) {
    let scratch = ScratchDefaults("tests")
    return (scratch.make(), scratch)
}

private let widget = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
private let gadget = RunnerConfig(owner: "acme", repo: "gadget", runnerName: "Mac-gadget", labels: ["gadget"])

@Test func settingsStartEmptyWithNotificationsOn() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    #expect(store.runners.isEmpty)
    #expect(store.pausedRunners.isEmpty)
    #expect(store.credentialSource == nil)
    #expect(store.notify == true)
    #expect(store.keepAwake == false && store.allowOnBattery == false && store.detailsOpen == false)
}

@Test func runnersAreAddedReplacedPausedAndRemoved() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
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
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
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
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    store.add(widget)
    store.credentialSource = .pastedToken
    let keys = defaults.persistentDomain(forName: scratch.suite)?.keys.map { $0.lowercased() } ?? []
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

@Test func anUnreadableRunnerIsKeptAsItWasAndNeverLoaded() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let stranger = #"{"owner":"acme","repo":"future","runnerName":"Mac-future","labels":[],"kind":"teleported","teleport":{"pad":7}}"#
    let host = String(decoding: try JSONEncoder().encode(widget), as: UTF8.self)
    defaults.set(Data("[\(host),\(stranger)]".utf8), forKey: "runners")
    let store = SettingsStore(defaults: defaults)

    #expect(store.runners == [widget]) // the host runner still loads; the unknown kind is not guessed
    #expect(store.unreadableRunnerCount == 1)

    store.add(gadget) // a save
    #expect(SettingsStore(defaults: defaults).runners == [widget, gadget])
    let saved = try #require(defaults.data(forKey: "runners"))
    let entries = try #require(try JSONSerialization.jsonObject(with: saved) as? [[String: Any]])
    #expect(entries.count == 3)
    let kept = try #require(entries.first { $0["repo"] as? String == "future" })
    #expect(kept["kind"] as? String == "teleported")
    #expect((kept["teleport"] as? [String: Any])?["pad"] as? Int == 7) // written back unchanged

    store.remove(widget)
    #expect(SettingsStore(defaults: defaults).runners == [gadget])
    #expect(SettingsStore(defaults: defaults).unreadableRunnerCount == 1)
}
