import Foundation
import Testing
@testable import HelmrCore

final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply { var status = 200; var headers: [String: String] = [:]; var body = "{}" }
    nonisolated(unsafe) static var routes: [String: Reply] = [:]
    nonisolated(unsafe) static var seen: [URLRequest] = []

    static func key(_ request: URLRequest) -> String {
        let url = request.url!
        let query = url.query.map { "?\($0)" } ?? ""
        return "\(request.httpMethod ?? "GET") \(url.path)\(query)"
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.seen.append(request)
        let reply = Self.routes[Self.key(request)] ?? Reply(status: 599, body: "no route for \(Self.key(request))")
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status,
                                       httpVersion: "HTTP/1.1", headerFields: reply.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Both GitHub suites share StubProtocol's static routes, so they must never run at the same time.
/// Swift Testing runs nested suites of a serialized parent one after another.
@Suite(.serialized) enum GitHubStubTests {}

extension GitHubStubTests {
    @Suite struct GitHubClientTests {
        private func client(_ routes: [String: StubProtocol.Reply]) -> GitHubClient {
            StubProtocol.routes = routes
            StubProtocol.seen = []
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubProtocol.self]
            return GitHubClient(owner: "acme", repo: "widget", token: { "secret-token" },
                                session: URLSession(configuration: configuration))
        }

        @Test func readsVisibilityAndSendsTheToken() async throws {
            let api = client(["GET /repos/acme/widget": .init(body: #"{"private": true}"#)])
            #expect(try await api.repoInfo() == RepoInfo(isPrivate: true))
            let request = try #require(StubProtocol.seen.first)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token")
            #expect(request.value(forHTTPHeaderField: "X-GitHub-Api-Version") == "2022-11-28")
        }

        @Test func findsTheRunnerByExactName() async throws {
            let body = #"""
            {"total_count": 2, "runners": [
              {"id": 7, "name": "Mac-widget-old", "status": "offline", "busy": false},
              {"id": 9, "name": "Mac-widget", "status": "online", "busy": true}]}
            """#
            let api = client(["GET /repos/acme/widget/actions/runners?name=Mac-widget&per_page=100": .init(body: body)])
            #expect(try await api.runner(named: "Mac-widget")
                == RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
        }

        @Test func aMissingRunnerIsNilNotAnError() async throws {
            let api = client(["GET /repos/acme/widget/actions/runners?name=Mac-widget&per_page=100":
                .init(body: #"{"total_count": 0, "runners": []}"#)])
            #expect(try await api.runner(named: "Mac-widget") == nil)
        }

        @Test func createsARegistrationTokenAndDeletesARunner() async throws {
            let api = client([
                "POST /repos/acme/widget/actions/runners/registration-token": .init(status: 201, body: #"{"token": "REG"}"#),
                "DELETE /repos/acme/widget/actions/runners/9": .init(status: 204, body: ""),
            ])
            #expect(try await api.registrationToken() == "REG")
            try await api.deleteRunner(id: 9)
        }

        @Test func collectsLabelsOfQueuedJobsOnly() async throws {
            let api = client([
                "GET /repos/acme/widget/actions/runs?status=queued&per_page=10":
                    .init(body: #"{"workflow_runs": [{"id": 1}]}"#),
                "GET /repos/acme/widget/actions/runs?status=in_progress&per_page=10":
                    .init(body: #"{"workflow_runs": [{"id": 2}]}"#),
                "GET /repos/acme/widget/actions/runs/1/jobs?filter=latest&per_page=100":
                    .init(body: #"{"jobs": [{"status": "queued", "labels": ["self-hosted", "widget"]}]}"#),
                "GET /repos/acme/widget/actions/runs/2/jobs?filter=latest&per_page=100":
                    .init(body: #"{"jobs": [{"status": "in_progress", "labels": ["widget"]}, {"status": "queued", "labels": ["ubuntu-latest"]}]}"#),
            ])
            #expect(try await api.queuedJobLabels() == [["self-hosted", "widget"], ["ubuntu-latest"]])
        }

        @Test func readsTheLatestRunnerRelease() async throws {
            let body = #"""
            {"tag_name": "v2.338.2", "assets": [
              {"name": "actions-runner-linux-x64-2.338.2.tar.gz", "browser_download_url": "https://example.test/linux", "digest": "sha256:00"},
              {"name": "actions-runner-osx-arm64-2.338.2.tar.gz", "browser_download_url": "https://example.test/osx-arm64", "digest": "sha256:25A065AF"}]}
            """#
            let api = client(["GET /repos/actions/runner/releases/latest": .init(body: body)])
            #expect(try await api.latestRunnerRelease() == RunnerRelease(
                version: "2.338.2", assetURL: URL(string: "https://example.test/osx-arm64")!, sha256: "25a065af"))
        }

        @Test func aReleaseWithoutADigestIsRejected() async {
            let body = #"{"tag_name": "v2.338.2", "assets": [{"name": "actions-runner-osx-arm64-2.338.2.tar.gz", "browser_download_url": "https://example.test/a", "digest": null}]}"#
            let api = client(["GET /repos/actions/runner/releases/latest": .init(body: body)])
            await #expect(throws: GitHubError.badResponse) { try await api.latestRunnerRelease() }
        }

        @Test func mapsErrorStatuses() async {
            let path = "GET /repos/acme/widget"
            await #expect(throws: GitHubError.unauthorized) {
                try await client([path: .init(status: 401)]).repoInfo()
            }
            await #expect(throws: GitHubError.notFound) {
                try await client([path: .init(status: 404)]).repoInfo()
            }
            await #expect(throws: GitHubError.forbidden("Resource not accessible by personal access token")) {
                try await client([path: .init(status: 403, body: #"{"message": "Resource not accessible by personal access token"}"#)]).repoInfo()
            }
            await #expect(throws: GitHubError.rateLimited) {
                try await client([path: .init(status: 403, headers: ["x-ratelimit-remaining": "0"])]).repoInfo()
            }
            await #expect(throws: GitHubError.http(502)) {
                try await client([path: .init(status: 502)]).repoInfo()
            }
            await #expect(throws: GitHubError.badResponse) {
                try await client([path: .init(body: "<html>")]).repoInfo()
            }
        }

        @Test func explanationsNameTheFix() {
            #expect(GitHubError.unauthorized.explanation.contains("Sign in again"))
            #expect(GitHubError.forbidden("x").explanation.contains("permission"))
        }
    }
}

/// The body of a request a URLProtocol saw: URLSession hands it over as a stream.
func requestBody(_ request: URLRequest) -> Data {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return Data() }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        guard read > 0 else { break }
        data.append(buffer, count: read)
    }
    return data
}

extension GitHubStubTests {
    @Suite struct IsolatedRunnerAPITests {
        private func client(_ routes: [String: StubProtocol.Reply]) -> GitHubClient {
            StubProtocol.routes = routes
            StubProtocol.seen = []
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubProtocol.self]
            return GitHubClient(owner: "acme", repo: "widget", token: { "secret-token" },
                                session: URLSession(configuration: configuration))
        }

        /// GitHub's example answer from its OpenAPI description, with the runner's name changed.
        private let created = #"""
        {"runner": {"id": 23, "name": "Mac-widget", "os": "unknown", "status": "offline", "busy": false,
          "labels": [{"id": 5, "name": "self-hosted", "type": "read-only"},
                     {"id": 7, "name": "Linux", "type": "read-only"},
                     {"id": 20, "name": "ARM64", "type": "read-only"},
                     {"id": 21, "name": "widget", "type": "custom"}]},
         "encoded_jit_config": "abc123"}
        """#

        @Test func generatesAJustInTimeConfiguration() async throws {
            let api = client(["POST /repos/acme/widget/actions/runners/generate-jitconfig": .init(status: 201, body: created)])
            let config = try await api.generateJITConfig(name: "Mac-widget", labels: ["self-hosted", "Linux", "ARM64", "widget"])
            #expect(config == JITConfig(runnerID: 23, encoded: "abc123"))

            let request = try #require(StubProtocol.seen.first)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let sent = try #require(try JSONSerialization.jsonObject(with: requestBody(request)) as? [String: Any])
            #expect(sent["name"] as? String == "Mac-widget")
            #expect(sent["runner_group_id"] as? Int == 1)
            #expect(sent["labels"] as? [String] == ["self-hosted", "Linux", "ARM64", "widget"])
            #expect(sent["work_folder"] as? String == "_work")
        }

        @Test func aNameInUseIsAConflict() async {
            let api = client(["POST /repos/acme/widget/actions/runners/generate-jitconfig":
                .init(status: 409, body: #"{"message": "Already exists - A runner with the name Mac-widget already exists."}"#)])
            await #expect(throws: GitHubError.http(409)) {
                try await api.generateJITConfig(name: "Mac-widget", labels: ["self-hosted"])
            }
        }

        @Test func readsTheForkApprovalPolicy() async throws {
            let path = "GET /repos/acme/widget/actions/permissions/fork-pr-contributor-approval"
            for (value, policy) in [("first_time_contributors_new_to_github", ForkApprovalPolicy.firstTimeContributorsNewToGitHub),
                                    ("first_time_contributors", .firstTimeContributors),
                                    ("all_external_contributors", .allExternalContributors),
                                    ("something_new", .unknown)] {
                let api = client([path: .init(body: #"{"approval_policy": "\#(value)"}"#)])
                #expect(try await api.forkApprovalPolicy() == policy)
            }
            #expect(try await client([path: .init(status: 404, body: #"{"message": "Not Found"}"#)]).forkApprovalPolicy() == .unknown)
            await #expect(throws: GitHubError.unauthorized) { try await client([path: .init(status: 401)]).forkApprovalPolicy() }
        }

        @Test func onlyAllExternalContributorsIsStrongEnough() {
            #expect(!ForkApprovalPolicy.allExternalContributors.isWeakerThanAllExternal)
            #expect(ForkApprovalPolicy.firstTimeContributors.isWeakerThanAllExternal)
            #expect(ForkApprovalPolicy.firstTimeContributorsNewToGitHub.isWeakerThanAllExternal)
            #expect(ForkApprovalPolicy.unknown.isWeakerThanAllExternal)
        }

        @Test func readsTheLatestLinuxRelease() async throws {
            let body = #"""
            {"tag_name": "v2.338.2", "assets": [
              {"name": "actions-runner-linux-x64-2.338.2.tar.gz", "browser_download_url": "https://example.test/linux-x64", "digest": "sha256:00"},
              {"name": "actions-runner-linux-arm64-2.338.2.tar.gz", "browser_download_url": "https://example.test/linux-arm64", "digest": "sha256:9F8E"},
              {"name": "actions-runner-osx-arm64-2.338.2.tar.gz", "browser_download_url": "https://example.test/osx-arm64", "digest": "sha256:25A0"}]}
            """#
            let api = client(["GET /repos/actions/runner/releases/latest": .init(body: body)])
            #expect(try await api.latestLinuxRunnerRelease() == RunnerRelease(
                version: "2.338.2", assetURL: URL(string: "https://example.test/linux-arm64")!, sha256: "9f8e"))
            #expect(try await api.latestRunnerRelease().assetURL.absoluteString == "https://example.test/osx-arm64")
        }
    }
}
