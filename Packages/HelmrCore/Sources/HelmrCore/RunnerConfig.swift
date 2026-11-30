import Foundation

/// What Helmr needs to know about its one runner. Stored as JSON in UserDefaults.
public struct RunnerConfig: Codable, Sendable, Equatable {
    public var owner: String
    public var repo: String
    public var runnerName: String
    /// Custom labels only. GitHub adds self-hosted, macOS and ARM64 itself.
    public var labels: [String]

    public init(owner: String, repo: String, runnerName: String, labels: [String]) {
        self.owner = owner
        self.repo = repo
        self.runnerName = runnerName
        self.labels = labels
    }

    public var slug: String { "\(owner)-\(repo)" }
    public var repoURL: URL { URL(string: "https://github.com/\(owner)/\(repo)")! }
    public var serviceLabel: String { "actions.runner.\(slug).\(runnerName)" }

    /// Every label a job may ask for and still be picked up by this runner, lowercased.
    public var satisfiedLabels: Set<String> {
        Set((labels + ["self-hosted", "macOS", "ARM64"]).map { $0.lowercased() })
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
