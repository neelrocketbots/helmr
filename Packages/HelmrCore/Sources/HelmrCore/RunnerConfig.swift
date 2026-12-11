import Foundation

/// What Helmr needs to know about one runner. Stored as JSON in UserDefaults.
public struct RunnerConfig: Codable, Sendable, Equatable {
    public var owner: String
    public var repo: String
    public var runnerName: String
    /// Custom labels only. A runner on this Mac gets self-hosted, macOS and ARM64 from GitHub; an
    /// isolated one registers with self-hosted, Linux and ARM64 (`registeredLabels`).
    public var labels: [String]
    /// Stored as `kind` and, for an isolated runner, `isolated`. A config stored before either
    /// existed decodes as `.host`.
    public var kind: RunnerKind

    public init(owner: String, repo: String, runnerName: String, labels: [String], kind: RunnerKind = .host) {
        self.owner = owner
        self.repo = repo
        self.runnerName = runnerName
        self.labels = labels
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case owner, repo, runnerName, labels, kind, isolated
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        owner = try container.decode(String.self, forKey: .owner)
        repo = try container.decode(String.self, forKey: .repo)
        runnerName = try container.decode(String.self, forKey: .runnerName)
        labels = try container.decode([String].self, forKey: .labels)
        switch try container.decodeIfPresent(String.self, forKey: .kind) {
        case nil, "host":
            kind = .host
        case "isolated":
            kind = .isolated(try container.decode(IsolatedSettings.self, forKey: .isolated))
        case let other?:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: container,
                                                   debugDescription: "Unknown runner kind \(other)")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(owner, forKey: .owner)
        try container.encode(repo, forKey: .repo)
        try container.encode(runnerName, forKey: .runnerName)
        try container.encode(labels, forKey: .labels)
        switch kind {
        case .host:
            try container.encode("host", forKey: .kind)
        case .isolated(let settings):
            try container.encode("isolated", forKey: .kind)
            try container.encode(settings, forKey: .isolated)
        }
    }

    public var slug: String { "\(owner)-\(repo)" }
    public var repoURL: URL { URL(string: "https://github.com/\(owner)/\(repo)")! }
    public var serviceLabel: String { "actions.runner.\(slug).\(runnerName)" }

    /// The isolated runner's settings; nil for a runner on this Mac.
    public var isolated: IsolatedSettings? {
        if case .isolated(let settings) = kind { return settings }
        return nil
    }

    /// The labels GitHub adds or Helmr registers besides the custom ones.
    public var systemLabels: [String] {
        isolated == nil ? ["self-hosted", "macOS", "ARM64"] : ["self-hosted", "Linux", "ARM64"]
    }

    /// Every label an isolated runner registers with: the system labels, then the custom ones,
    /// each once (compared without case).
    public var registeredLabels: [String] {
        var seen: Set<String> = []
        return (systemLabels + labels).filter { seen.insert($0.lowercased()).inserted }
    }

    /// Every label a job may ask for and still be picked up by this runner, lowercased.
    public var satisfiedLabels: Set<String> {
        Set((labels + systemLabels).map { $0.lowercased() })
    }

    private static let nameCharacters = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.")

    private static func isSafeSegment(_ text: String) -> Bool {
        !text.isEmpty && text != "." && text != ".."
            && text.unicodeScalars.allSatisfy { nameCharacters.contains($0) }
    }

    /// Accepts `owner/repo` or a github.com URL, with an optional `.git` or trailing slash.
    public static func parseRepository(_ text: String) -> (owner: String, repo: String)? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "http://github.com/", "github.com/"]
        where value.lowercased().hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
            break
        }
        if value.contains("://") { return nil }
        while value.hasSuffix("/") { value.removeLast() }
        if value.hasSuffix(".git") { value = String(value.dropLast(4)) }
        let parts = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, isSafeSegment(parts[0]), isSafeSegment(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    public static func isValidRunnerName(_ name: String) -> Bool {
        (1...64).contains(name.count) && name.unicodeScalars.allSatisfy { nameCharacters.contains($0) }
    }

    /// `<Mac name>-<repo>`, reduced to characters GitHub accepts and to 64 characters.
    public static func defaultRunnerName(hostName: String, repo: String) -> String {
        let cleaned = hostName
            .replacingOccurrences(of: " ", with: "-")
            .unicodeScalars.filter { nameCharacters.contains($0) }
        var host = String(String.UnicodeScalarView(cleaned))
        if host.isEmpty { host = "Mac" }
        let suffix = "-\(repo)"
        let room = max(1, 64 - suffix.count)
        return String(host.prefix(room)) + suffix
    }
}

/// Every location Helmr reads or writes, derived from the home folder.
public struct HelmrPaths: Sendable {
    public let home: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// `~/.helmr`, which holds every runner's folder.
    public var helmrDir: URL { home.appendingPathComponent(".helmr") }
    public func runnerRoot(_ config: RunnerConfig) -> URL {
        helmrDir.appendingPathComponent(config.slug)
    }
    /// The runner's `_work` folder, where jobs check out and build.
    public func workDir(_ config: RunnerConfig) -> URL {
        runnerRoot(config).appendingPathComponent("_work")
    }
    public func diagDir(_ config: RunnerConfig) -> URL {
        runnerRoot(config).appendingPathComponent("_diag")
    }
    public func plistURL(_ config: RunnerConfig) -> URL {
        home.appendingPathComponent("Library/LaunchAgents/\(config.serviceLabel).plist")
    }
    public func logDir(_ config: RunnerConfig) -> URL {
        home.appendingPathComponent("Library/Logs/\(config.serviceLabel)")
    }
}
