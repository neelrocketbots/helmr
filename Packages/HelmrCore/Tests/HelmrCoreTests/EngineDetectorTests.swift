import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private func detector(macOS: Int = 27, executables: Set<String>, files: Set<String> = [],
                      commands: FakeCommands) -> EngineDetector {
    EngineDetector(commands: commands, launcher: FakeLauncher(),
                   macOSMajorVersion: macOS, isExecutable: { executables.contains($0) },
                   fileExists: { files.contains($0) })
}

@Test func listsEveryEngineWithItsState() async {
    let commands = FakeCommands()
    commands.respond = { call in
        switch (call.executable, call.arguments.first) {
        case ("/usr/local/bin/container", _): CommandResult(exitCode: 0, stdout: "apiserver is running")
        case ("/opt/homebrew/bin/docker", "context"): CommandResult(exitCode: 0, stdout: "default\ncolima-work\ndesktop-linux\n")
        case ("/opt/homebrew/bin/docker", _): CommandResult(exitCode: 1, stderr: "Cannot connect to the Docker daemon")
        case ("/opt/homebrew/bin/colima", _): CommandResult(exitCode: 1)
        case ("/opt/homebrew/bin/kiri", _): CommandResult(exitCode: 0, stdout: "running")
        default: CommandResult(exitCode: 0)
        }
    }
    let statuses = await detector(
        executables: ["/usr/local/bin/container", "/opt/homebrew/bin/docker", "/opt/homebrew/bin/colima",
                      "/opt/homebrew/bin/kiri"],
        files: ["/Applications/Docker.app"], commands: commands).detectAll()
    #expect(statuses == [
        EngineStatus(kind: .appleContainer, availability: .ready),
        EngineStatus(kind: .dockerDesktop, availability: .notRunning, dockerContext: "desktop-linux"),
        EngineStatus(kind: .colima, availability: .notRunning, dockerContext: "colima-work"),
        EngineStatus(kind: .kiri, availability: .ready, dockerContext: "kiri"),
    ])
    #expect(statuses.map(\.choosable) == [true, true, true, true])
    #expect(statuses.map(\.note) == ["ready", "not running · Helmr starts it", "not running · Helmr starts it", "ready"])
}

@Test func appleContainerNeedsMacOS26() async {
    let statuses = await detector(macOS: 15, executables: ["/usr/local/bin/container"], commands: FakeCommands()).detectAll()
    #expect(statuses.first == EngineStatus(kind: .appleContainer, availability: .needsNewerMacOS))
    #expect(statuses.first?.choosable == false)
}

@Test func withNothingInstalledNothingCanBeChosen() async {
    let commands = FakeCommands()
    let statuses = await detector(executables: [], commands: commands).detectAll()
    #expect(statuses.allSatisfy { $0.availability == .notInstalled })
    #expect(commands.calls.isEmpty)
}

@Test func aRunnersEngineUsesTheContextItStored() {
    let made = detector(executables: ["/opt/homebrew/bin/docker"], commands: FakeCommands())
        .engine(for: IsolatedSettings(engine: .colima, dockerContext: "colima-work"))
    #expect((made as? DockerEngine)?.context == "colima-work")
    #expect(made.kind == .colima)
    #expect(detector(executables: [], commands: FakeCommands()).engine(for: IsolatedSettings(engine: .appleContainer))
        is AppleContainerEngine)
}
