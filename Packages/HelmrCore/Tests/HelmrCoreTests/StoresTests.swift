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

@Test func workFolderLimitDefaultsToTwentyGigabytesAndCanBeTurnedOff() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    #expect(store.workFolderLimitGB == 20)
    #expect(store.workFolderLimitBytes == 20_000_000_000)
    store.workFolderLimitGB = 0
    #expect(SettingsStore(defaults: defaults).workFolderLimitGB == 0)
    #expect(store.workFolderLimitBytes == nil)
    store.workFolderLimitGB = 50
    #expect(store.workFolderLimitBytes == 50_000_000_000)
    #expect(SettingsStore.workFolderLimitChoices == [0, 5, 10, 20, 50])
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

    let hostBeforeRemove = defaults.data(forKey: "runners")
    store.remove(bigger)
    #expect(defaults.data(forKey: "runners") == hostBeforeRemove) // removing an isolated runner leaves `runners` alone
    let host = try storedEntries(defaults, "runners")
    #expect(host.map { $0["repo"] as? String } == ["widget", "gadget"])
    #expect(host.first?["labels"] as? [String] == ["widget", "fast"])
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

/// Development builds could store an isolated runner on OrbStack, which Helmr no longer offers.
/// That entry alone is unreadable: the runners beside it load, and it stays stored as it was.
@Test func anIsolatedRunnerOnOrbStackLeavesTheOthersReadable() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    var onColima = boxed
    onColima.repo = "colima"
    onColima.kind = .isolated(IsolatedSettings(engine: .colima))
    let readable = String(decoding: try JSONEncoder().encode(onColima), as: UTF8.self)
    let orb = #"{"owner":"acme","repo":"orb","runnerName":"Mac-orb","labels":[],"kind":"isolated","#
        + #""isolated":{"engine":"orbstack","dockerContext":"orbstack","cpus":4,"memoryGB":8}}"#
    defaults.set(Data("[\(orb),\(readable)]".utf8), forKey: "isolatedRunners")
    let store = SettingsStore(defaults: defaults)

    #expect(store.runners == [onColima])
    #expect(store.unreadableRunnerCount == 1)
    #expect(store.unreadableRunnerSlugs == ["acme-orb"])
    store.add(widget)
    store.remove(onColima)
    #expect(try storedEntries(defaults, "isolatedRunners").map { $0["repo"] as? String } == ["orb"])
}

// MARK: What Helmr 0.7.0 reads, and one runner per repository

/// Helmr 0.7.0's `RunnerConfig`: its synthesized decoder, which ignores unknown keys.
private struct RunnerConfigV070: Decodable {
    var owner: String
    var repo: String
    var runnerName: String
    var labels: [String]
}

/// Decodes `runners` all or nothing, as 0.7.0 does (`try?` over the whole array): one entry it
/// cannot read would hide every runner.
private func readByV070(_ defaults: UserDefaults) throws -> [String] {
    let data = try #require(defaults.data(forKey: "runners"))
    return try JSONDecoder().decode([RunnerConfigV070].self, from: data).map(\.repo)
}

@Test func helmr070CanReadEveryRunnersValueThisVersionWrites() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let isolated = String(decoding: try JSONEncoder().encode(boxed), as: UTF8.self)
    let host = #"{"kind":"host","runnerName":"Mac-widget","repo":"widget","owner":"acme","labels":["widget"]}"#
    defaults.set(Data("[\(isolated),\(host)]".utf8), forKey: "runners")
    let store = SettingsStore(defaults: defaults)

    _ = store.runners // the move
    #expect(try readByV070(defaults) == ["widget"])
    store.add(gadget)
    #expect(try readByV070(defaults) == ["widget", "gadget"])
    store.add(boxed)
    var bigger = boxed
    bigger.kind = .isolated(IsolatedSettings(engine: .dockerDesktop, cpus: 2, memoryGB: 4))
    store.add(bigger)
    store.setPaused(true, bigger)
    store.setRemovalUnfinished(true, bigger)
    #expect(try readByV070(defaults) == ["widget", "gadget"])
    var renamed = widget
    renamed.labels = ["fast"]
    store.add(renamed)
    #expect(try readByV070(defaults) == ["widget", "gadget"])
    store.remove(bigger)
    store.remove(gadget)
    #expect(try readByV070(defaults) == ["widget"])
    store.runners = [boxed, renamed]
    #expect(try readByV070(defaults) == ["widget"])
    store.remove(renamed)
    #expect(try readByV070(defaults) == [])
}

/// Helmr 0.7.0 does not see isolated runners, so its setup may add a host runner for a private
/// repository that has one.
@Test func aHostRunnerAddedBy070WinsOverTheIsolatedRunnerOfItsRepository() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    store.add(widget)
    store.add(boxed)
    let hostBoxed = RunnerConfig(owner: "acme", repo: "boxed", runnerName: "Mac-boxed", labels: ["boxed"])
    let old = #"[{"owner":"acme","repo":"widget","runnerName":"Mac-widget","labels":["widget"]},"#
        + #"{"owner":"acme","repo":"boxed","runnerName":"Mac-boxed","labels":["boxed"]}]"#
    defaults.set(Data(old.utf8), forKey: "runners")

    #expect(store.runners == [widget, hostBoxed]) // one runner per repository, the host one
    #expect(store.shadowedIsolatedRunners == [boxed])

    // Saves keep the shadowed entry until it is cleaned up.
    let isolatedData = defaults.data(forKey: "isolatedRunners")
    store.add(gadget)
    var renamed = hostBoxed
    renamed.labels = ["boxed", "fast"]
    store.add(renamed)
    #expect(defaults.data(forKey: "isolatedRunners") == isolatedData)
    #expect(store.shadowedIsolatedRunners == [boxed])
    #expect(store.runners == [widget, renamed, gadget])

    store.forgetShadowed(boxed)
    #expect(try storedEntries(defaults, "isolatedRunners").isEmpty)
    #expect(store.shadowedIsolatedRunners.isEmpty)
    #expect(store.runners == [widget, renamed, gadget])

    // Remove clears the repository under both keys.
    store.add(boxed)
    defaults.set(Data(old.utf8), forKey: "runners")
    #expect(store.shadowedIsolatedRunners == [boxed])
    store.remove(hostBoxed)
    #expect(store.runners == [widget])
    #expect(store.shadowedIsolatedRunners.isEmpty)
    #expect(try storedEntries(defaults, "isolatedRunners").isEmpty)
    #expect(try storedEntries(defaults, "runners").map { $0["repo"] as? String } == ["widget"])
}

@Test func forgettingAShadowedRunnerLeavesAVisibleOneAlone() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    store.add(boxed)
    store.forgetShadowed(boxed) // no host runner shadows it
    #expect(store.runners == [boxed])
}

/// Which container runner labels belong to a stored runner: any readable entry's service label, a
/// shadowed isolated runner's too, and for an entry this version cannot read, any label of its
/// repository. An unreadable entry that names no repository may own any.
@Test func aContainersRunnerLabelIsStoredWhenAnEntryMayOwnIt() throws {
    let (defaults, scratch) = freshDefaults()
    defer { scratch.discard() }
    let store = SettingsStore(defaults: defaults)
    let site = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: [],
                            kind: .isolated(IsolatedSettings(engine: .colima)))
    store.add(site)
    store.add(widget)
    #expect(store.storesRunner(labelled: site.serviceLabel))
    #expect(store.storesRunner(labelled: widget.serviceLabel))
    #expect(!store.storesRunner(labelled: "actions.runner.acme-old.Mac-old"))

    let later = #"{"owner":"acme","repo":"later","runnerName":"Mac-later","labels":[],"kind":"isolated","isolated":{"engine":"later-box"}}"#
    defaults.set(Data("[\(later)]".utf8), forKey: "isolatedRunners")
    #expect(store.storesRunner(labelled: "actions.runner.acme-later.Mac-later"))
    #expect(!store.storesRunner(labelled: "actions.runner.acme-old.Mac-old"))

    defaults.set(Data(#"[{"kind":"isolated"}]"#.utf8), forKey: "isolatedRunners")
    #expect(store.storesRunner(labelled: "actions.runner.acme-old.Mac-old"))
}
