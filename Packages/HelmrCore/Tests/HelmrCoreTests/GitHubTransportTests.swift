import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

extension GitHubStubTests {
    @Suite struct GitHubTransportTests {
        private func session(_ routes: [String: StubProtocol.Reply]) -> URLSession {
            StubProtocol.routes = routes
            StubProtocol.seen = []
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubProtocol.self]
            return URLSession(configuration: configuration)
        }

        @Test func anUnchangedAnswerIsServedFromTheETagCache() async throws {
            let urlSession = session(["GET /repos/acme/widget":
                .init(headers: ["ETag": "\"v1\""], body: #"{"private": true}"#)])
            let transport = GitHubTransport(token: { "t" }, session: urlSession)

            let first = try await transport.send("GET", "repos/acme/widget")
            #expect(StubProtocol.seen.last?.value(forHTTPHeaderField: "If-None-Match") == nil)

            StubProtocol.routes["GET /repos/acme/widget"] = .init(status: 304, body: "")
            let second = try await transport.send("GET", "repos/acme/widget")
            #expect(StubProtocol.seen.last?.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
            #expect(second == first)
        }

        @Test func postsAreNeverCached() async throws {
            let urlSession = session(["POST /repos/acme/widget/actions/runners/registration-token":
                .init(status: 201, headers: ["ETag": "\"v1\""], body: #"{"token": "A"}"#)])
            let transport = GitHubTransport(token: { "t" }, session: urlSession)
            _ = try await transport.send("POST", "repos/acme/widget/actions/runners/registration-token")
            _ = try await transport.send("POST", "repos/acme/widget/actions/runners/registration-token")
            #expect(StubProtocol.seen.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })
        }

        @Test func aRejectedTokenIsRefreshedAndTriedOnce() async {
            let urlSession = session(["GET /user": .init(status: 401)])
            let invalidations = Counter()
            let transport = GitHubTransport(token: { "stale" }, invalidateToken: { invalidations.increment() },
                                            session: urlSession)
            await #expect(throws: GitHubError.unauthorized) { try await transport.send("GET", "user") }
            #expect(invalidations.value == 1)
            #expect(StubProtocol.seen.count == 2) // the original request and exactly one retry
        }

        @Test func withNoTokenNothingIsSentAndSignInIsNeeded() async {
            let urlSession = session(["GET /repos/acme/widget": .init(body: #"{"private": true}"#)])
            let transport = GitHubTransport(token: { nil }, session: urlSession)
            await #expect(throws: GitHubError.unauthorized) { try await transport.send("GET", "repos/acme/widget") }
            #expect(StubProtocol.seen.isEmpty) // never an anonymous request
        }

        @Test func findsTheJobThisRunnerIsRunning() async throws {
            let urlSession = session([
                "GET /repos/acme/widget/actions/runs?status=in_progress&per_page=10":
                    .init(body: #"{"workflow_runs": [{"id": 5, "run_number": 412, "head_branch": "feat/captions"}]}"#),
                "GET /repos/acme/widget/actions/runs/5/jobs?filter=latest&per_page=100": .init(body: #"""
                    {"jobs": [
                      {"name": "lint", "status": "in_progress", "runner_name": "GitHub Actions 3", "html_url": "https://github.com/acme/widget/actions/runs/5/job/1"},
                      {"name": "build and test", "status": "in_progress", "runner_name": "Mac-widget", "html_url": "https://github.com/acme/widget/actions/runs/5/job/2"},
                      {"name": "old", "status": "completed", "runner_name": "Mac-widget", "html_url": "https://github.com/acme/widget/actions/runs/5/job/3"}]}
                    """#),
            ])
            let client = GitHubClient(owner: "acme", repo: "widget",
                                      transport: GitHubTransport(token: { "t" }, session: urlSession))
            #expect(try await client.currentJob(runnerName: "Mac-widget") == JobLink(
                name: "build and test", url: URL(string: "https://github.com/acme/widget/actions/runs/5/job/2")!,
                runNumber: 412, branch: "feat/captions"))
            #expect(try await client.currentJob(runnerName: "Other-Mac") == nil)
        }

        @Test func listsOnlyRepositoriesTheAccountAdministers() async throws {
            let page1 = #"""
            [{"name": "widget", "private": true, "owner": {"login": "acme"}, "permissions": {"admin": true}},
             {"name": "site", "private": false, "owner": {"login": "acme"}, "permissions": {"admin": true}},
             {"name": "theirs", "private": true, "owner": {"login": "other"}, "permissions": {"admin": false}}]
            """#
            let urlSession = session([
                "GET /user": .init(body: #"{"login": "acme"}"#),
                "GET /user/repos?per_page=100&sort=pushed&page=1": .init(body: page1),
                "GET /user/repos?per_page=100&sort=pushed&page=2": .init(body: "[]"),
            ])
            let account = GitHubAccountClient(transport: GitHubTransport(token: { "t" }, session: urlSession))
            #expect(try await account.currentLogin() == "acme")
            #expect(try await account.adminRepositories() == [
                RepoSummary(owner: "acme", name: "widget", isPrivate: true),
                RepoSummary(owner: "acme", name: "site", isPrivate: false),
            ])
        }
    }
}
