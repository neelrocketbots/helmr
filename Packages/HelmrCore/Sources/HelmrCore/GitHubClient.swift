import Foundation

public struct RepoInfo: Sendable, Equatable {
    public var isPrivate: Bool
    public init(isPrivate: Bool) { self.isPrivate = isPrivate }
}

public struct RemoteRunner: Sendable, Equatable {
    public var id: Int
    public var name: String
    public var isOnline: Bool
    public var busy: Bool
    public init(id: Int, name: String, isOnline: Bool, busy: Bool) {
        self.id = id
        self.name = name
        self.isOnline = isOnline
        self.busy = busy
    }
}

public struct RunnerRelease: Sendable, Equatable {
    public var version: String
    public var assetURL: URL
    /// Lowercase hex.
    public var sha256: String
    public init(version: String, assetURL: URL, sha256: String) {
        self.version = version
        self.assetURL = assetURL
        self.sha256 = sha256
    }
}

/// A just-in-time runner configuration: GitHub registered a runner that takes one job and then
/// unregisters. `encoded` is what `run.sh --jitconfig` takes; it holds the runner's credentials.
public struct JITConfig: Sendable, Equatable {
    /// The id GitHub gave the runner.
    public var runnerID: Int
    public var encoded: String
    public init(runnerID: Int, encoded: String) {
        self.runnerID = runnerID
        self.encoded = encoded
    }
}

/// `encoded` is a credential: printing a JITConfig never shows it.
extension JITConfig: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "JITConfig(runnerID: \(runnerID), encoded: <redacted>)" }
    public var debugDescription: String { description }
}

/// Which fork pull requests need a maintainer's approval before their workflows run.
public enum ForkApprovalPolicy: String, Sendable, Equatable {
    case firstTimeContributorsNewToGitHub = "first_time_contributors_new_to_github"
    case firstTimeContributors = "first_time_contributors"
    case allExternalContributors = "all_external_contributors"
    /// GitHub did not say (404, or a value Helmr does not know).
    case unknown

    /// Only "all external contributors" stops every stranger's workflow until someone approves it.
    public var isWeakerThanAllExternal: Bool { self != .allExternalContributors }
}

public enum GitHubError: Error, Equatable, Sendable {
    case unauthorized
    case forbidden(String)
    case notFound
    case rateLimited
    case http(Int)
    case transport(String)
    case badResponse

    /// One sentence for the menu and for notifications.
    public var explanation: String {
        switch self {
        case .unauthorized: "GitHub rejected Helmr's sign-in. Sign in again."
        case .forbidden(let detail): "The token lacks a permission: \(detail)"
        case .notFound: "GitHub cannot find the repository with this token."
        case .rateLimited: "GitHub's rate limit is used up. Helmr will try again."
        case .http(let code): "GitHub answered with HTTP \(code)."
        case .transport(let detail): "GitHub cannot be reached: \(detail)"
        case .badResponse: "GitHub sent an answer Helmr cannot read."
        }
    }
}

public struct JobLink: Sendable, Equatable {
    public var name: String
    public var url: URL
    public var runNumber: Int
    public var branch: String?
    public init(name: String, url: URL, runNumber: Int, branch: String?) {
        self.name = name
        self.url = url
        self.runNumber = runNumber
        self.branch = branch
    }
}

public protocol GitHubAPI: Sendable {
    func repoInfo() async throws -> RepoInfo
    /// nil means GitHub has no runner with this name: the registration is gone.
    func runner(named name: String) async throws -> RemoteRunner?
    func registrationToken() async throws -> String
    func deleteRunner(id: Int) async throws
    /// The `runs-on` labels of every queued job in the repository.
    func queuedJobLabels() async throws -> [[String]]
    func latestRunnerRelease() async throws -> RunnerRelease
    /// The latest runner release for Linux on arm64, for the isolated runners' image.
    func latestLinuxRunnerRelease() async throws -> RunnerRelease
    /// The job this runner is running right now, with its page on GitHub. nil when idle.
    func currentJob(runnerName: String) async throws -> JobLink?
    /// Registers a runner for one job, in the repository's default runner group. A name GitHub
    /// already lists is refused with `GitHubError.http(409)`.
    func generateJITConfig(name: String, labels: [String]) async throws -> JITConfig
    /// The repository's fork pull request approval policy. `.unknown` when GitHub answers 404.
    func forkApprovalPolicy() async throws -> ForkApprovalPolicy
}

public struct GitHubClient: GitHubAPI {
    private let owner: String
    private let repo: String
    private let transport: GitHubTransport

    public init(owner: String, repo: String, transport: GitHubTransport) {
        self.owner = owner
        self.repo = repo
        self.transport = transport
    }

    public init(owner: String, repo: String, token: @escaping @Sendable () async -> String?,
                session: URLSession = .shared) {
        self.init(owner: owner, repo: repo, transport: GitHubTransport(token: token, session: session))
    }

    private var repoPath: String { "repos/\(owner)/\(repo)" }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        try await transport.send(method, path, query: query, body: body)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        try transport.decode(type, data)
    }

    public func repoInfo() async throws -> RepoInfo {
        struct Body: Decodable { let `private`: Bool }
        let body = try decode(Body.self, try await send("GET", repoPath))
        return RepoInfo(isPrivate: body.private)
    }

    public func runner(named name: String) async throws -> RemoteRunner? {
        struct Body: Decodable {
            struct Runner: Decodable { let id: Int; let name: String; let status: String; let busy: Bool }
            let runners: [Runner]
        }
        let data = try await send("GET", "\(repoPath)/actions/runners", query: [
            URLQueryItem(name: "name", value: name), URLQueryItem(name: "per_page", value: "100"),
        ])
        return try decode(Body.self, data).runners.first { $0.name == name }.map {
            RemoteRunner(id: $0.id, name: $0.name, isOnline: $0.status == "online", busy: $0.busy)
        }
    }

    public func registrationToken() async throws -> String {
        struct Body: Decodable { let token: String }
        return try decode(Body.self, try await send("POST", "\(repoPath)/actions/runners/registration-token")).token
    }

    public func deleteRunner(id: Int) async throws {
        _ = try await send("DELETE", "\(repoPath)/actions/runners/\(id)")
    }

    public func queuedJobLabels() async throws -> [[String]] {
        struct Runs: Decodable {
            struct Run: Decodable { let id: Int }
            let workflow_runs: [Run]
        }
        struct Jobs: Decodable {
            struct Job: Decodable { let status: String; let labels: [String] }
            let jobs: [Job]
        }
        var runIDs: [Int] = []
        for status in ["queued", "in_progress"] {
            let data = try await send("GET", "\(repoPath)/actions/runs", query: [
                URLQueryItem(name: "status", value: status), URLQueryItem(name: "per_page", value: "10"),
            ])
            for run in try decode(Runs.self, data).workflow_runs where !runIDs.contains(run.id) {
                runIDs.append(run.id)
            }
        }
        var labels: [[String]] = []
        for id in runIDs {
            let data = try await send("GET", "\(repoPath)/actions/runs/\(id)/jobs", query: [
                URLQueryItem(name: "filter", value: "latest"), URLQueryItem(name: "per_page", value: "100"),
            ])
            labels += try decode(Jobs.self, data).jobs.filter { $0.status == "queued" }.map(\.labels)
        }
        return labels
    }

    public func latestRunnerRelease() async throws -> RunnerRelease {
        try await latestRelease(platform: "osx-arm64")
    }

    public func latestLinuxRunnerRelease() async throws -> RunnerRelease {
        try await latestRelease(platform: "linux-arm64")
    }

    private func latestRelease(platform: String) async throws -> RunnerRelease {
        struct Body: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
            let tag_name: String
            let assets: [Asset]
        }
        let body = try decode(Body.self, try await send("GET", "repos/actions/runner/releases/latest"))
        let version = body.tag_name.hasPrefix("v") ? String(body.tag_name.dropFirst()) : body.tag_name
        guard let asset = body.assets.first(where: { $0.name == "actions-runner-\(platform)-\(version).tar.gz" }),
              let digest = asset.digest, digest.hasPrefix("sha256:")
        else { throw GitHubError.badResponse }
        return RunnerRelease(version: version, assetURL: asset.browser_download_url,
                             sha256: String(digest.dropFirst("sha256:".count)).lowercased())
    }

    public func currentJob(runnerName: String) async throws -> JobLink? {
        struct Runs: Decodable {
            struct Run: Decodable { let id: Int; let run_number: Int; let head_branch: String? }
            let workflow_runs: [Run]
        }
        struct Jobs: Decodable {
            struct Job: Decodable { let name: String; let status: String; let runner_name: String?; let html_url: URL }
            let jobs: [Job]
        }
        let runsData = try await send("GET", "\(repoPath)/actions/runs", query: [
            URLQueryItem(name: "status", value: "in_progress"), URLQueryItem(name: "per_page", value: "10"),
        ])
        for run in try decode(Runs.self, runsData).workflow_runs {
            let jobsData = try await send("GET", "\(repoPath)/actions/runs/\(run.id)/jobs", query: [
                URLQueryItem(name: "filter", value: "latest"), URLQueryItem(name: "per_page", value: "100"),
            ])
            if let job = try decode(Jobs.self, jobsData).jobs
                .first(where: { $0.runner_name == runnerName && $0.status == "in_progress" }) {
                return JobLink(name: job.name, url: job.html_url, runNumber: run.run_number, branch: run.head_branch)
            }
        }
        return nil
    }
    public func generateJITConfig(name: String, labels: [String]) async throws -> JITConfig {
        struct Request: Encodable {
            let name: String
            let runner_group_id: Int
            let labels: [String]
            let work_folder: String
        }
        struct Body: Decodable {
            struct Runner: Decodable { let id: Int }
            let runner: Runner
            let encoded_jit_config: String
        }
        // Group 1 is the repository's default runner group.
        let request = try JSONEncoder().encode(Request(name: name, runner_group_id: 1, labels: labels, work_folder: "_work"))
        let body = try decode(Body.self, try await send(
            "POST", "\(repoPath)/actions/runners/generate-jitconfig", body: request))
        return JITConfig(runnerID: body.runner.id, encoded: body.encoded_jit_config)
    }

    public func forkApprovalPolicy() async throws -> ForkApprovalPolicy {
        struct Body: Decodable { let approval_policy: String }
        do {
            let body = try decode(Body.self, try await send(
                "GET", "\(repoPath)/actions/permissions/fork-pr-contributor-approval"))
            return ForkApprovalPolicy(rawValue: body.approval_policy) ?? .unknown
        } catch GitHubError.notFound {
            return .unknown
        }
    }
}
