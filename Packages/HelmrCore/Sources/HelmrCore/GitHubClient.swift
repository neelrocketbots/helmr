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
        case .unauthorized: "GitHub rejected the token. Replace the token in Settings."
        case .forbidden(let detail): "The token lacks a permission: \(detail)"
        case .notFound: "GitHub cannot find the repository with this token."
        case .rateLimited: "GitHub's rate limit is used up. Helmr will try again."
        case .http(let code): "GitHub answered with HTTP \(code)."
        case .transport(let detail): "GitHub cannot be reached: \(detail)"
        case .badResponse: "GitHub sent an answer Helmr cannot read."
        }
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
}

public struct GitHubClient: GitHubAPI {
    private let owner: String
    private let repo: String
    private let token: @Sendable () async -> String?
    private let session: URLSession
    private let base = URL(string: "https://api.github.com")!

    public init(owner: String, repo: String, token: @escaping @Sendable () async -> String?,
                session: URLSession = .shared) {
        self.owner = owner
        self.repo = repo
        self.token = token
        self.session = session
    }

    private var repoPath: String { "repos/\(owner)/\(repo)" }

    private struct APIMessage: Decodable { let message: String? }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = []) async throws -> Data {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Helmr", forHTTPHeaderField: "User-Agent")
        if let token = await token() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GitHubError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw GitHubError.badResponse }
        switch http.statusCode {
        case 200..<300:
            return data
        case 401:
            throw GitHubError.unauthorized
        case 403, 429:
            if http.statusCode == 429 || http.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" {
                throw GitHubError.rateLimited
            }
            let detail = (try? JSONDecoder().decode(APIMessage.self, from: data))?.message
            throw GitHubError.forbidden(detail ?? "GitHub refused the request.")
        case 404:
            throw GitHubError.notFound
        default:
            throw GitHubError.http(http.statusCode)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubError.badResponse
        }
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
        struct Body: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
            let tag_name: String
            let assets: [Asset]
        }
        let body = try decode(Body.self, try await send("GET", "repos/actions/runner/releases/latest"))
        let version = body.tag_name.hasPrefix("v") ? String(body.tag_name.dropFirst()) : body.tag_name
        guard let asset = body.assets.first(where: { $0.name == "actions-runner-osx-arm64-\(version).tar.gz" }),
              let digest = asset.digest, digest.hasPrefix("sha256:")
        else { throw GitHubError.badResponse }
        return RunnerRelease(version: version, assetURL: asset.browser_download_url,
                             sha256: String(digest.dropFirst("sha256:".count)).lowercased())
    }
}
