import Foundation

/// The HTTP layer every GitHub call goes through: token, ETags, and error mapping.
public struct GitHubTransport: Sendable {
    private final class ETagCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [String: (etag: String, body: Data)] = [:]
        func entry(_ key: String) -> (etag: String, body: Data)? { lock.withLock { entries[key] } }
        func store(_ key: String, etag: String, body: Data) {
            lock.withLock {
                if entries.count >= 64 { entries.removeAll() } // a handful of URLs per runner; never grows
                entries[key] = (etag, body)
            }
        }
    }

    private struct APIMessage: Decodable { let message: String? }

    private let token: @Sendable () async -> String?
    private let invalidateToken: @Sendable () async -> Void
    private let session: URLSession
    private let cache = ETagCache()
    private let base = URL(string: "https://api.github.com")!

    public init(token: @escaping @Sendable () async -> String?,
                invalidateToken: @escaping @Sendable () async -> Void = {},
                session: URLSession = .shared) {
        self.token = token
        self.invalidateToken = invalidateToken
        self.session = session
    }

    /// `body`, when given, is sent as JSON.
    public func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        do {
            return try await sendOnce(method, path, query: query, body: body)
        } catch GitHubError.unauthorized {
            // The GitHub CLI may have rotated its token. Ask for a fresh one and try once more.
            await invalidateToken()
            return try await sendOnce(method, path, query: query, body: body)
        }
    }

    private func sendOnce(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        let url = components.url!
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData // Helmr keeps its own ETag cache
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Helmr", forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        // Never ask anonymously: GitHub would answer 404 for a private repository, and the
        // anonymous rate limit is small. With no credential the user has to sign in.
        guard let token = await token() else { throw GitHubError.unauthorized }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let cached = method == "GET" ? cache.entry(url.absoluteString) : nil
        if let cached { request.setValue(cached.etag, forHTTPHeaderField: "If-None-Match") }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw GitHubError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw GitHubError.badResponse }
        switch http.statusCode {
        case 304:
            guard let cached else { throw GitHubError.badResponse }
            return cached.body
        case 200..<300:
            if method == "GET", let etag = http.value(forHTTPHeaderField: "ETag") {
                cache.store(url.absoluteString, etag: etag, body: data)
            }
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

    public func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GitHubError.badResponse
        }
    }
}

public struct RepoSummary: Sendable, Equatable {
    public var owner: String
    public var name: String
    public var isPrivate: Bool
    public init(owner: String, name: String, isPrivate: Bool) {
        self.owner = owner
        self.name = name
        self.isPrivate = isPrivate
    }
}

/// Calls about the signed-in account rather than one repository. Used by setup.
public protocol GitHubAccountAPI: Sendable {
    func currentLogin() async throws -> String
    /// Repositories the account administers, most recently pushed first. Public ones are
    /// included so setup can show them greyed out.
    func adminRepositories() async throws -> [RepoSummary]
}

public struct GitHubAccountClient: GitHubAccountAPI {
    private let transport: GitHubTransport

    public init(transport: GitHubTransport) {
        self.transport = transport
    }

    public func currentLogin() async throws -> String {
        struct Body: Decodable { let login: String }
        return try transport.decode(Body.self, try await transport.send("GET", "user")).login
    }

    public func adminRepositories() async throws -> [RepoSummary] {
        struct Repo: Decodable {
            struct Owner: Decodable { let login: String }
            struct Permissions: Decodable { let admin: Bool }
            let name: String
            let `private`: Bool
            let owner: Owner
            let permissions: Permissions?
        }
        var result: [RepoSummary] = []
        for page in 1...3 {
            let data = try await transport.send("GET", "user/repos", query: [
                URLQueryItem(name: "per_page", value: "100"), URLQueryItem(name: "sort", value: "pushed"),
                URLQueryItem(name: "page", value: String(page)),
            ])
            let repos = try transport.decode([Repo].self, data)
            result += repos.filter { $0.permissions?.admin == true }
                .map { RepoSummary(owner: $0.owner.login, name: $0.name, isPrivate: $0.private) }
            if repos.count < 100 { break }
        }
        return result
    }
}
