import Foundation
import HelmrCore
import HelmrUI

// The bench's own fakes. The package's HelmrTestSupport is internal to the tests, and these
// differ anyway: they answer "online, idle" for ever and count what they are asked.

/// The runners the bench supervises, and the answers GitHub gives about them.
struct BenchRunner {
    var config: RunnerConfig
    /// GitHub's id for the runner, which `.runner` would record.
    var agentID: Int

    static func make(count: Int) -> [BenchRunner] {
        (1...count).map {
            BenchRunner(config: RunnerConfig(owner: "acme", repo: "widget-\($0)",
                                             runnerName: "bench-mac-widget-\($0)", labels: []),
                        agentID: 1000 + $0)
        }
    }
}

// MARK: GitHub

/// One request the fake GitHub answered.
struct GitHubRequest {
    var awakeNanos: UInt64
    var method: String
    var path: String
    var status: Int
}

/// What the fake GitHub saw. URLSession makes the protocol objects, so they report here.
final class FakeGitHubLog: @unchecked Sendable {
    static let shared = FakeGitHubLog()
    private let lock = NSLock()
    private var recorded: [GitHubRequest] = []
    private var runners: [String: BenchRunner] = [:]

    var requests: [GitHubRequest] { lock.withLock { recorded } }

    func serve(_ list: [BenchRunner]) {
        lock.withLock { runners = Dictionary(uniqueKeysWithValues: list.map { ($0.config.slug, $0) }) }
    }

    func runner(slug: String) -> BenchRunner? { lock.withLock { runners[slug] } }

    func record(_ request: GitHubRequest) { lock.withLock { recorded.append(request) } }
}

/// Answers every request in-process, so nothing reaches the network. The real `GitHubTransport`
/// and `GitHubClient` run on top of it, with their ETag cache: the first answer for a URL is a
/// 200 with an `ETag`, and a request that sends that tag back gets a bodiless 304, as GitHub's
/// API does for an unchanged resource. Every answer comes after `delay`, on the loading thread.
final class FakeGitHubProtocol: URLProtocol, @unchecked Sendable {
    static let delay: TimeInterval = 0.150

    /// A session whose every request ends here.
    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeGitHubProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    private var timer: Timer?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // The URL loading system expects its client to be called on the thread that started
        // the load, so the delay runs on that thread's run loop.
        let timer = Timer(timeInterval: Self.delay, repeats: false) { [weak self] _ in self?.answer() }
        self.timer = timer
        RunLoop.current.add(timer, forMode: .common)
    }

    override func stopLoading() {
        timer?.invalidate()
        timer = nil
    }

    private func answer() {
        timer = nil
        let url = request.url ?? URL(string: "https://api.github.com/")!
        let method = request.httpMethod ?? "GET"
        var status = 404
        var headers = ["Content-Type": "application/json; charset=utf-8"]
        var body = Data(#"{"message":"Not Found"}"#.utf8)
        if method == "GET", let found = Self.body(for: url) {
            let etag = Self.etag(found)
            headers["ETag"] = etag
            if request.value(forHTTPHeaderField: "If-None-Match") == etag {
                status = 304
                body = Data()
            } else {
                status = 200
                body = found
            }
        }
        FakeGitHubLog.shared.record(GitHubRequest(
            awakeNanos: Probe.awakeNanos(), method: method, path: url.path, status: status))
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    /// The two resources a healthy runner's check reads: the repository, and the runner by name.
    private static func body(for url: URL) -> Data? {
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 3, parts[0] == "repos",
              let runner = FakeGitHubLog.shared.runner(slug: "\(parts[1])-\(parts[2])") else { return nil }
        if parts.count == 3 {
            return Data(#"{"id":\#(runner.agentID + 5000),"name":"\#(parts[2])","private":true}"#.utf8)
        }
        if parts.count == 5, parts[3] == "actions", parts[4] == "runners" {
            let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "name" }?.value
            guard name == runner.config.runnerName else { return Data(#"{"total_count":0,"runners":[]}"#.utf8) }
            return Data(#"""
            {"total_count":1,"runners":[{"id":\#(runner.agentID),"name":"\#(runner.config.runnerName)",\#
            "os":"macOS","status":"online","busy":false,"labels":[{"id":1,"name":"self-hosted","type":"read-only"}]}]}
            """#.utf8)
        }
        return nil
    }

    /// A strong validator derived from the body: FNV-1a, 64 bits.
    private static func etag(_ body: Data) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in body {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return "\"\(String(hash, radix: 16))\""
    }
}

// MARK: launchd and config.sh

/// launchd as it is for a loaded, running runner. Spawns nothing: the real service runs
/// `launchctl`. The process it reports is the bench itself, which stays alive, so the fleet's
/// exit watcher arms and never fires.
final class BenchService: ServiceControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var ticks: [UInt64] = []
    private var changes: [String] = []
    private let pid = Int(getpid())

    /// When each supervisor tick ran. The supervisor asks `repairSessionCreate` once per tick.
    var tickTimes: [UInt64] { lock.withLock { ticks } }
    /// Anything that would have changed the service. A healthy runner needs none.
    var unexpectedCalls: [String] { lock.withLock { changes } }

    private func note(_ call: String) { lock.withLock { changes.append(call) } }

    func install(_ config: RunnerConfig) throws { note("install") }
    func isInstalled(_ config: RunnerConfig) -> Bool { true }
    func load(_ config: RunnerConfig) async throws { note("load") }
    func unload(_ config: RunnerConfig) async throws { note("unload") }
    func status(_ config: RunnerConfig) async -> ServiceStatus { ServiceStatus(loaded: true, pid: pid) }
    func repairSessionCreate(_ config: RunnerConfig) throws -> Bool {
        lock.withLock { ticks.append(Probe.awakeNanos()) }
        return false
    }
    func uninstall(_ config: RunnerConfig) async throws { note("uninstall") }
}

/// A folder registered as the runner GitHub lists. Never runs `config.sh`.
final class BenchRegistrar: Registering, @unchecked Sendable {
    private let lock = NSLock()
    private var changes: [String] = []
    private let ids: [String: Int]

    init(_ runners: [BenchRunner]) {
        ids = Dictionary(uniqueKeysWithValues: runners.map { ($0.config.serviceLabel, $0.agentID) })
    }

    var unexpectedCalls: [String] { lock.withLock { changes } }

    func configure(_ config: RunnerConfig, registrationToken: String) async throws {
        lock.withLock { changes.append("configure") }
    }
    func clearLocalRegistration(_ config: RunnerConfig) throws {
        lock.withLock { changes.append("clearLocalRegistration") }
    }
    func isConfigured(_ config: RunnerConfig) -> Bool { true }
    func registeredAgentID(_ config: RunnerConfig) -> Int? { ids[config.serviceLabel] }
}

// MARK: The app's other services

/// Posts nothing; counts what would have been posted.
@MainActor final class SilentNotifier: Notifying {
    private(set) var posted = 0
    func post(title: String, body: String) { posted += 1 }
}

/// Never touches the real login item.
@MainActor final class InertLoginItem: LoginItemControlling {
    var isEnabled: Bool { false }
    func setEnabled(_ enabled: Bool) throws {}
}

/// Never takes a power assertion; counts the attempts. Keep-awake is off in the bench anyway.
final class CountingAsserter: PowerAsserting {
    private(set) var isHeld = false
    private(set) var holds = 0
    func hold(reason: String) {
        holds += 1
        isHeld = true
    }
    func release() { isHeld = false }
}
