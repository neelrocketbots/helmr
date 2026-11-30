import Foundation
import Testing
@testable import HelmrCore

@Test func derivesLabelAndPaths() {
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let paths = HelmrPaths(home: URL(fileURLWithPath: "/Users/someone"))
    #expect(config.slug == "acme-widget")
    #expect(config.repoURL.absoluteString == "https://github.com/acme/widget")
    #expect(config.serviceLabel == "actions.runner.acme-widget.Mac-widget")
    #expect(config.satisfiedLabels == ["widget", "self-hosted", "macos", "arm64"])
    #expect(paths.runnerRoot(config).path == "/Users/someone/.helmr/acme-widget")
    #expect(paths.diagDir(config).path == "/Users/someone/.helmr/acme-widget/_diag")
    #expect(paths.plistURL(config).path
        == "/Users/someone/Library/LaunchAgents/actions.runner.acme-widget.Mac-widget.plist")
    #expect(paths.logDir(config).path
        == "/Users/someone/Library/Logs/actions.runner.acme-widget.Mac-widget")
}

@Test func parsesRepositoryInput() {
    let accepted = [
        "acme/widget", " acme/widget ", "acme/widget/", "acme/widget.git",
        "https://github.com/acme/widget", "https://github.com/acme/widget.git",
        "github.com/acme/widget/",
    ]
    for text in accepted {
        let parsed = RunnerConfig.parseRepository(text)
        #expect(parsed?.owner == "acme", "\(text)")
        #expect(parsed?.repo == "widget", "\(text)")
    }
    let rejected = ["", "acme", "acme/", "/widget", "acme/wid get", "acme/widget/extra",
                    "https://example.com/acme/widget", "acme/..", "a b/widget"]
    for text in rejected {
        #expect(RunnerConfig.parseRepository(text) == nil, "\(text)")
    }
}

@Test func buildsAValidDefaultRunnerName() {
    #expect(RunnerConfig.defaultRunnerName(hostName: "Example’s MacBook Pro", repo: "widget")
        == "Examples-MacBook-Pro-widget")
    #expect(RunnerConfig.defaultRunnerName(hostName: "", repo: "widget") == "Mac-widget")
    let long = RunnerConfig.defaultRunnerName(hostName: String(repeating: "a", count: 90), repo: "widget")
    #expect(long.count <= 64)
    #expect(RunnerConfig.isValidRunnerName(long))
    #expect(RunnerConfig.isValidRunnerName("Mac-1_a.b"))
    #expect(!RunnerConfig.isValidRunnerName(""))
    #expect(!RunnerConfig.isValidRunnerName("has space"))
    #expect(!RunnerConfig.isValidRunnerName(String(repeating: "a", count: 65)))
}
