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

    /// The stored runners this version can read. An entry it cannot read, such as one with a
    /// `kind` from a later version, is left out here, so it never reaches a supervisor, and is
    /// written back unchanged on every save.
    public var runners: [RunnerConfig] {
        get { storedRunners().readable }
        nonmutating set {
            let unreadable = storedRunners().unreadable
            guard let readable = try? newValue.map({ try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }),
                  let data = try? JSONSerialization.data(withJSONObject: readable + unreadable)
            else { return }
            defaults.set(data, forKey: "runners")
        }
    }

    /// How many stored runner entries this version cannot read.
    public var unreadableRunnerCount: Int { storedRunners().unreadable.count }

    /// The slugs (`owner-repo`) of the stored entries this version cannot read, so a repository
    /// that still has one is not offered a second runner.
    public var unreadableRunnerSlugs: Set<String> {
        Set(storedRunners().unreadable.compactMap { entry in
            guard let object = entry as? [String: Any], let owner = object["owner"] as? String,
                  let repo = object["repo"] as? String else { return nil }
            return "\(owner)-\(repo)"
        })
    }

    private func storedRunners() -> (readable: [RunnerConfig], unreadable: [Any]) {
        guard let data = defaults.data(forKey: "runners"),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [Any]
        else { return ([], []) }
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
