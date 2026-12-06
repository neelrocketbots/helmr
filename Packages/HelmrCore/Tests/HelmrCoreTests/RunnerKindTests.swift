import Foundation
import Testing
@testable import HelmrCore

private let isolated = RunnerConfig(
    owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"],
    kind: .isolated(IsolatedSettings(engine: .colima, cpus: 2, memoryGB: 6)))

@Test func aConfigStoredBeforeKindExistedIsARunnerOnThisMac() throws {
    // Exactly what Helmr 0.5 wrote to UserDefaults.
    let stored = #"[{"owner":"acme","repo":"widget","runnerName":"Mac-widget","labels":["widget"]}]"#
    let configs = try JSONDecoder().decode([RunnerConfig].self, from: Data(stored.utf8))
    #expect(configs == [RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])])
    #expect(configs[0].kind == .host)
    #expect(configs[0].isolated == nil)
}

@Test func bothKindsSurviveARoundTrip() throws {
    let host = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let data = try JSONEncoder().encode([host, isolated])
    #expect(try JSONDecoder().decode([RunnerConfig].self, from: data) == [host, isolated])
    let text = String(decoding: data, as: UTF8.self)
    #expect(text.contains(#""kind":"isolated""#))
    #expect(text.contains(#""dockerContext":"colima""#))
}

@Test func anUnknownKindIsRefusedNotGuessed() {
    let stored = #"{"owner":"acme","repo":"w","runnerName":"n","labels":[],"kind":"vm"}"#
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(RunnerConfig.self, from: Data(stored.utf8)) }
}

@Test func anIsolatedRunnerTakesLinuxJobsOnly() {
    #expect(isolated.satisfiedLabels == ["site", "self-hosted", "linux", "arm64"])
    #expect(isolated.registeredLabels == ["self-hosted", "Linux", "ARM64", "site"])
    let host = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    #expect(host.satisfiedLabels == ["widget", "self-hosted", "macos", "arm64"])
    #expect(JobMatcher.matchingCount([["self-hosted", "Linux", "site"]], satisfied: isolated.satisfiedLabels) == 1)
    #expect(JobMatcher.matchingCount([["self-hosted", "macOS", "site"]], satisfied: isolated.satisfiedLabels) == 0)
    #expect(JobMatcher.matchingCount([["self-hosted", "Linux", "widget"]], satisfied: host.satisfiedLabels) == 0)
}

@Test func aCustomLabelThatRepeatsASystemLabelIsRegisteredOnce() {
    var config = isolated
    config.labels = ["linux", "site", "Site"]
    #expect(config.registeredLabels == ["self-hosted", "Linux", "ARM64", "site"])
}

@Test func theLimitsDefaultToFourCPUsAndEightGBCappedAtTheMac() {
    #expect(IsolatedSettings.defaults(engine: .appleContainer, machineCPUs: 10, machineMemoryGB: 32)
        == IsolatedSettings(engine: .appleContainer, cpus: 4, memoryGB: 8))
    #expect(IsolatedSettings.defaults(engine: .dockerDesktop, machineCPUs: 2, machineMemoryGB: 4)
        == IsolatedSettings(engine: .dockerDesktop, dockerContext: "desktop-linux", cpus: 2, memoryGB: 4))
    #expect(IsolatedSettings(engine: .appleContainer).dockerContext == nil)
    #expect(IsolatedSettings(engine: .dockerDesktop).dockerContext == "desktop-linux")
    #expect(IsolatedSettings(engine: .colima, dockerContext: "colima-work").dockerContext == "colima-work")
}
