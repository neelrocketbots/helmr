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

// MARK: Isolated runners live under their own key, which Helmr 0.7.0 never reads or writes

private let boxed = RunnerConfig(owner: "acme", repo: "boxed", runnerName: "Mac-boxed", labels: ["boxed"],
                                 kind: .isolated(IsolatedSettings(engine: .appleContainer)))

private func storedEntries(_ defaults: UserDefaults, _ key: String) throws -> [[String: Any]] {
    guard let data = defaults.data(forKey: key) else { return [] }
    return try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
}

@Test func anIsolatedEntryStoredAmongHostRunnersMovesToItsOwnKey() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    // The shape the owner's settings hold today: a host runner and an isolated one under `runners`.
    let host = #"{"kind":"host","runnerName":"Mac-widget","repo":"widget","owner":"acme","labels":["widget"]}"#
    let isolated = #"{"isolated":{"cpus":4,"engine":"apple-container","memoryGB":8},"kind":"isolated","runnerName":"Mac-boxed","repo":"boxed","owner":"acme","labels":["boxed"]}"#
    let stranger = #"{"owner":"acme","repo":"future","runnerName":"Mac-future","labels":[],"kind":"teleported","teleport":{"pad":7}}"#
    defaults.set(Data("[\(host),\(isolated),\(stranger)]".utf8), forKey: "runners")
    let store = SettingsStore(defaults: defaults)

    #expect(store.runners == [widget, boxed]) // host runners first, then isolated ones
    let runners = try storedEntries(defaults, "runners")
    #expect(runners.map { $0["repo"] as? String } == ["widget", "future"]) // order kept, isolated gone
    #expect((runners[1]["teleport"] as? [String: Any])?["pad"] as? Int == 7) // unreadable entry untouched
    let moved = try storedEntries(defaults, "isolatedRunners")
    #expect(moved.count == 1)
    #expect(moved.first?["kind"] as? String == "isolated")
    #expect((moved.first?["isolated"] as? [String: Any])?["engine"] as? String == "apple-container")
    #expect(store.unreadableRunnerCount == 1)
}

@Test func movingIsolatedEntriesTwiceChangesNothingAndNeverDuplicates() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let isolated = String(decoding: try JSONEncoder().encode(boxed), as: UTF8.self)
    let host = String(decoding: try JSONEncoder().encode(widget), as: UTF8.self)
    defaults.set(Data("[\(host),\(isolated)]".utf8), forKey: "runners")
    let store = SettingsStore(defaults: defaults)
    _ = store.runners
    let runnersOnce = defaults.data(forKey: "runners")
    let isolatedOnce = defaults.data(forKey: "isolatedRunners")
    _ = store.runners
    _ = store.unreadableRunnerSlugs
    #expect(defaults.data(forKey: "runners") == runnersOnce)
    #expect(defaults.data(forKey: "isolatedRunners") == isolatedOnce)

    // The same runner turns up under `runners` again: the copy already moved is kept, once.
    defaults.set(Data("[\(host),\(isolated)]".utf8), forKey: "runners")
    #expect(store.runners == [widget, boxed])
    #expect(try storedEntries(defaults, "isolatedRunners").count == 1)
    #expect(try storedEntries(defaults, "runners").count == 1)
}

@Test func aSaveThatRewritesOnlyHostRunnersKeepsIsolatedRunners() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    store.add(widget)
    store.add(boxed)
    #expect(try storedEntries(defaults, "runners").allSatisfy { $0["kind"] as? String == "host" })

    // Helmr 0.7.0 adds a runner: it rewrites `runners` with its own fields only.
    let old = #"[{"owner":"acme","repo":"widget","runnerName":"Mac-widget","labels":["widget"]},"#
        + #"{"owner":"acme","repo":"gadget","runnerName":"Mac-gadget","labels":["gadget"]}]"#
    defaults.set(Data(old.utf8), forKey: "runners")
    #expect(SettingsStore(defaults: defaults).runners == [widget, gadget, boxed])

    // Helmr 0.7.0 removes every runner it knows: the isolated one is still there.
    defaults.set(Data("[]".utf8), forKey: "runners")
    #expect(SettingsStore(defaults: defaults).runners == [boxed])
}

@Test func addRemoveAndPauseTouchOnlyTheRunnersOwnKey() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    store.add(widget)
    store.add(boxed)
    store.add(gadget)
    #expect(store.runners == [widget, gadget, boxed])
    #expect(try storedEntries(defaults, "runners").map { $0["repo"] as? String } == ["widget", "gadget"])
    #expect(try storedEntries(defaults, "isolatedRunners").map { $0["repo"] as? String } == ["boxed"])

    let hostData = defaults.data(forKey: "runners")
    var bigger = boxed
    bigger.kind = .isolated(IsolatedSettings(engine: .appleContainer, cpus: 2, memoryGB: 4))
    store.add(bigger) // an update replaces the isolated entry in place
    store.setPaused(true, bigger)
    #expect(defaults.data(forKey: "runners") == hostData)
    #expect(store.runners == [widget, gadget, bigger])
    #expect(try storedEntries(defaults, "isolatedRunners").count == 1)

    let isolatedData = defaults.data(forKey: "isolatedRunners")
    var renamed = widget
    renamed.labels = ["widget", "fast"]
    store.add(renamed)
    store.setPaused(true, renamed)
    #expect(defaults.data(forKey: "isolatedRunners") == isolatedData)

    store.remove(bigger)
    #expect(defaults.data(forKey: "runners") != nil)
    #expect(try storedEntries(defaults, "isolatedRunners").isEmpty)
    #expect(store.runners == [renamed, gadget])
    #expect(store.pausedRunners == [renamed.serviceLabel])

    store.remove(renamed)
    #expect(store.runners == [gadget])
}

@Test func unreadableEntriesUnderEitherKeyAreCountedAndKeepTheirRepository() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let stranger = #"{"owner":"acme","repo":"future","runnerName":"Mac-future","labels":[],"kind":"teleported"}"#
    // An isolated entry with an engine this version does not know, still under `runners`.
    let warp = #"{"owner":"acme","repo":"warp","runnerName":"Mac-warp","labels":[],"kind":"isolated","isolated":{"engine":"warp-drive"}}"#
    let laterBox = #"{"owner":"acme","repo":"later","runnerName":"Mac-later","labels":[],"kind":"isolated","isolated":{"engine":"later-box"}}"#
    defaults.set(Data("[\(stranger),\(warp)]".utf8), forKey: "runners")
    defaults.set(Data("[\(laterBox)]".utf8), forKey: "isolatedRunners")
    let store = SettingsStore(defaults: defaults)

    #expect(store.runners.isEmpty)
    #expect(store.unreadableRunnerCount == 3)
    #expect(store.unreadableRunnerSlugs == ["acme-future", "acme-warp", "acme-later"])
    // Any isolated entry leaves `runners`, readable or not, so 0.7.0 cannot strip its kind.
    #expect(try storedEntries(defaults, "runners").map { $0["repo"] as? String } == ["future"])

    store.add(boxed) // a save keeps every unreadable entry where it is
    #expect(try storedEntries(defaults, "isolatedRunners").map { $0["repo"] as? String } == ["boxed", "later", "warp"])
    #expect(store.unreadableRunnerCount == 3)
}
