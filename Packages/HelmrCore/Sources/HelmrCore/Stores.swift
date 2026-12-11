import Foundation
import Security

public protocol TokenStoring: Sendable {
    func token(account: String) -> String?
    func save(_ token: String, account: String) throws
    func delete(account: String) throws
}

public enum KeychainError: Error, Equatable {
    case status(Int32)
}

/// A pasted personal access token, as a generic password in the login keychain.
public struct KeychainTokenStore: TokenStoring {
    /// Helmr keeps one credential for the whole app.
    public static let account = "github"
    private let service: String

    public init(service: String = "app.helmr.token") {
        self.service = service
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func token(account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Updates the item when there is one and adds it only when there is none, so a failed save
    /// leaves the old token in place rather than deleting it first.
    public func save(_ token: String, account: String) throws {
        let data = Data(token.utf8)
        let updated = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        switch updated {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var attributes = query(account)
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(attributes as CFDictionary, nil)
            guard status == errSecSuccess else { throw KeychainError.status(status) }
        default:
            throw KeychainError.status(updated)
        }
    }

    public func delete(account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }
}

public final class InMemoryTokenStore: TokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    public init() {}
    public func token(account: String) -> String? { lock.withLock { tokens[account] } }
    public func save(_ token: String, account: String) throws { lock.withLock { tokens[account] = token } }
    public func delete(account: String) throws { lock.withLock { tokens[account] = nil } }
}

/// Where Helmr gets its GitHub token from.
public enum CredentialSource: String, Codable, Sendable {
    case githubCLI
    case pastedToken
}

/// Everything Helmr remembers apart from the token.
public struct SettingsStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Host runners, and entries of kinds this version cannot read. Helmr 0.7.0 reads this key
    /// as host runners only and rewrites it without `kind` whenever it adds or removes a runner.
    private static let runnersKey = "runners"
    /// Isolated runners, kept apart so Helmr 0.7.0 never sees them: it would show them as
    /// public runners it stopped, and its next save would turn them into host runners.
    private static let isolatedRunnersKey = "isolatedRunners"

    /// The stored runners this version can read, one per repository: host runners in their
    /// stored order, then isolated ones. An entry it cannot read, such as one with a `kind` from a
    /// later version, is left out here, so it never reaches a supervisor, and is written back
    /// unchanged on every save. Each runner is saved under its kind's key, and a key is rewritten
    /// only when its runners changed.
    ///
    /// Helmr 0.7.0 does not see isolated runners, so its setup may add a host runner for a private
    /// repository that has one. The host runner wins, as the user's latest choice: a launch agent
    /// must never run unsupervised. The isolated one is left out here but stays stored, through
    /// every save, until `forgetShadowed` (after its cleanup) or the repository's removal.
    public var runners: [RunnerConfig] {
        get {
            let stored = storedRunners()
            return stored.host.readable + stored.visibleIsolated
        }
        nonmutating set {
            let stored = storedRunners()
            let host = newValue.filter { $0.isolated == nil }
            let isolated = newValue.filter { $0.isolated != nil }
            let hostSlugs = Set(host.map(\.slug)), isolatedSlugs = Set(isolated.map(\.slug))
            // A shadowed runner stays while its host runner does.
            let shadowed = stored.shadowedIsolated.filter { hostSlugs.contains($0.slug) && !isolatedSlugs.contains($0.slug) }
            if host != stored.host.readable {
                write(host, keeping: stored.host.unreadable, forKey: Self.runnersKey)
            }
            if isolated != stored.visibleIsolated || shadowed != stored.shadowedIsolated {
                write(isolated + shadowed, keeping: stored.isolated.unreadable, forKey: Self.isolatedRunnersKey)
            }
        }
    }

    /// Isolated runners not supervised because a host runner for the same repository is stored.
    /// Each is cleaned up as a removal would, then forgotten with `forgetShadowed`.
    public var shadowedIsolatedRunners: [RunnerConfig] { storedRunners().shadowedIsolated }

    /// Forgets a shadowed isolated runner once its containers and registration are gone. Does
    /// nothing to an isolated runner no host runner shadows.
    public func forgetShadowed(_ runner: RunnerConfig) {
        let stored = storedRunners()
        guard stored.shadowedIsolated.contains(runner) else { return }
        let kept = stored.isolated.readable.filter { $0 != runner }
        write(kept, keeping: stored.isolated.unreadable, forKey: Self.isolatedRunnersKey)
    }

    /// Whether a container labelled with this runner label may belong to a stored runner: a
    /// readable entry with the service label, shadowed ones included, or an entry this version
    /// cannot read for the same repository. An unreadable entry that names no repository may own any.
    public func storesRunner(labelled label: String) -> Bool {
        let stored = storedRunners()
        if (stored.host.readable + stored.isolated.readable).contains(where: { $0.serviceLabel == label }) { return true }
        for entry in stored.host.unreadable + stored.isolated.unreadable {
            guard let slug = Self.slug(of: entry) else { return true }
            if label.hasPrefix("actions.runner.\(slug).") { return true }
        }
        return false
    }

    /// How many stored runner entries this version cannot read.
    public var unreadableRunnerCount: Int {
        let stored = storedRunners()
        return stored.host.unreadable.count + stored.isolated.unreadable.count
    }

    /// The slugs (`owner-repo`) of the stored entries this version cannot read, so a repository
    /// that still has one is not offered a second runner.
    public var unreadableRunnerSlugs: Set<String> {
        let stored = storedRunners()
        return Set((stored.host.unreadable + stored.isolated.unreadable).compactMap(Self.slug(of:)))
    }

    private struct Stored {
        var host: (readable: [RunnerConfig], unreadable: [Any])
        var isolated: (readable: [RunnerConfig], unreadable: [Any])
        /// Isolated runners whose repository has no host runner stored.
        var visibleIsolated: [RunnerConfig] {
            let hostSlugs = Set(host.readable.map(\.slug))
            return isolated.readable.filter { !hostSlugs.contains($0.slug) }
        }
        /// Isolated runners whose repository has a host runner stored.
        var shadowedIsolated: [RunnerConfig] {
            let hostSlugs = Set(host.readable.map(\.slug))
            return isolated.readable.filter { hostSlugs.contains($0.slug) }
        }
    }

    private func storedRunners() -> Stored {
        moveIsolatedEntriesOutOfRunners()
        return Stored(host: Self.decode(entries(forKey: Self.runnersKey)),
                      isolated: Self.decode(entries(forKey: Self.isolatedRunnersKey)))
    }

    /// Moves every entry with `kind` "isolated" from `runners` to `isolatedRunners`, readable or
    /// not, in its stored form. An entry whose repository already has one there is dropped
    /// rather than added twice. Other entries stay in `runners` as they are, in their order.
    /// Does nothing once `runners` holds no isolated entry, so it is safe on every read.
    private func moveIsolatedEntriesOutOfRunners() {
        let stored = entries(forKey: Self.runnersKey)
        let moving = stored.filter(Self.isIsolated)
        guard !moving.isEmpty else { return }
        var isolated = entries(forKey: Self.isolatedRunnersKey)
        var slugs = Set(isolated.compactMap(Self.slug(of:)))
        for entry in moving {
            if let slug = Self.slug(of: entry), !slugs.insert(slug).inserted { continue }
            isolated.append(entry)
        }
        guard let isolatedData = try? JSONSerialization.data(withJSONObject: isolated),
              let runnersData = try? JSONSerialization.data(withJSONObject: stored.filter { !Self.isIsolated($0) })
        else { return }
        // The new key first: if the second write never happens, the entry is in both places,
        // and the next read drops the copy under `runners`.
        defaults.set(isolatedData, forKey: Self.isolatedRunnersKey)
        defaults.set(runnersData, forKey: Self.runnersKey)
    }

    private func entries(forKey key: String) -> [Any] {
        guard let data = defaults.data(forKey: key),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return [] }
        return entries
    }

    private func write(_ configs: [RunnerConfig], keeping unreadable: [Any], forKey key: String) {
        guard let readable = try? configs.map({ try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }),
              let data = try? JSONSerialization.data(withJSONObject: readable + unreadable)
        else { return }
        defaults.set(data, forKey: key)
    }

    private static func decode(_ entries: [Any]) -> (readable: [RunnerConfig], unreadable: [Any]) {
        var readable: [RunnerConfig] = []
        var unreadable: [Any] = []
        for entry in entries {
            if let json = try? JSONSerialization.data(withJSONObject: entry, options: .fragmentsAllowed),
               let config = try? JSONDecoder().decode(RunnerConfig.self, from: json) {
                readable.append(config)
            } else {
                unreadable.append(entry)
            }
        }
        return (readable, unreadable)
    }

    private static func isIsolated(_ entry: Any) -> Bool {
        (entry as? [String: Any])?["kind"] as? String == "isolated"
    }

    private static func slug(of entry: Any) -> String? {
        guard let object = entry as? [String: Any], let owner = object["owner"] as? String,
              let repo = object["repo"] as? String else { return nil }
        return "\(owner)-\(repo)"
    }

    /// Service labels of the runners the user paused.
    public var pausedRunners: Set<String> {
        get { Set(defaults.stringArray(forKey: "pausedRunners") ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: "pausedRunners") }
    }

    /// Service labels of runners whose removal GitHub was told of but this Mac could not finish.
    /// They stay paused, and Resume is refused for them, until Remove finishes the job.
    public var unfinishedRemovals: Set<String> {
        get { Set(defaults.stringArray(forKey: "unfinishedRemovals") ?? []) }
        nonmutating set { defaults.set(newValue.sorted(), forKey: "unfinishedRemovals") }
    }

    public var credentialSource: CredentialSource? {
        get { defaults.string(forKey: "credentialSource").flatMap(CredentialSource.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: "credentialSource") }
    }

    public var keepAwake: Bool {
        get { defaults.bool(forKey: "keepAwake") }
        nonmutating set { defaults.set(newValue, forKey: "keepAwake") }
    }

    public var allowOnBattery: Bool {
        get { defaults.bool(forKey: "allowOnBattery") }
        nonmutating set { defaults.set(newValue, forKey: "allowOnBattery") }
    }

    public var notify: Bool {
        get { defaults.object(forKey: "notify") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "notify") }
    }

    /// The size, in GB, past which a host runner's `_work` folder is emptied between jobs.
    /// 0 is Off. Unset means 20.
    public var workFolderLimitGB: Int {
        get { defaults.object(forKey: "workFolderLimitGB") as? Int ?? 20 }
        nonmutating set { defaults.set(newValue, forKey: "workFolderLimitGB") }
    }

    /// The limit in bytes (a GB is 1,000,000,000 bytes, as Finder counts), nil when Off.
    public var workFolderLimitBytes: Int64? {
        let gb = workFolderLimitGB
        return gb > 0 ? Int64(gb) * 1_000_000_000 : nil
    }

    public static let workFolderLimitChoices = [0, 5, 10, 20, 50]

    /// Helmr turned "open at login" on by itself, after the first runner was added. It does
    /// that once only, so a user who turns it off later is never overruled.
    public var loginItemRegistered: Bool {
        get { defaults.bool(forKey: "loginItemRegistered") }
        nonmutating set { defaults.set(newValue, forKey: "loginItemRegistered") }
    }

    public var detailsOpen: Bool {
        get { defaults.bool(forKey: "detailsOpen") }
        nonmutating set { defaults.set(newValue, forKey: "detailsOpen") }
    }

    /// Adds a runner, or replaces the one for the same repository, keeping its position.
    public func add(_ runner: RunnerConfig) {
        var list = runners
        if let index = list.firstIndex(where: { $0.slug == runner.slug }) {
            list[index] = runner
        } else {
            list.append(runner)
        }
        runners = list
    }

    public func remove(_ runner: RunnerConfig) {
        runners = runners.filter { $0.slug != runner.slug }
        setPaused(false, runner)
        setRemovalUnfinished(false, runner)
    }

    public func setRemovalUnfinished(_ unfinished: Bool, _ runner: RunnerConfig) {
        var set = unfinishedRemovals
        if unfinished { set.insert(runner.serviceLabel) } else { set.remove(runner.serviceLabel) }
        unfinishedRemovals = set
    }

    public func setPaused(_ paused: Bool, _ runner: RunnerConfig) {
        var set = pausedRunners
        if paused { set.insert(runner.serviceLabel) } else { set.remove(runner.serviceLabel) }
        pausedRunners = set
    }
}
