import Foundation
import Testing
@testable import HelmrCore

private func scratchDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-install-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// The files the installer relies on, where GitHub's runner archive has them. `runsvc.sh` is only in
/// `bin/`: GitHub's `svc.sh install` copies it to the top, and so does the installer.
private let githubLayout = ["config.sh", "run.sh", "bin/runsvc.sh"]

/// Builds a tiny archive holding these files.
private func makeArchive(in dir: URL, files: [String]) async throws -> URL {
    let payload = dir.appendingPathComponent("payload")
    try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
    for name in files {
        let file = payload.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "#!/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
    }
    let archive = dir.appendingPathComponent("runner.tar.gz")
    let result = try await ProcessCommandRunner().run(
        URL(fileURLWithPath: "/usr/bin/tar"), ["czf", archive.path, "-C", payload.path, "."],
        environment: [:], cwd: nil, timeout: 30)
    #expect(result.exitCode == 0)
    return archive
}

@Test func hashesAFile() throws {
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("abc")
    try Data("abc".utf8).write(to: file)
    #expect(try SHA256Hasher.hex(ofFileAt: file)
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
}

@Test func extractsAnArchiveWhoseHashMatches() async throws {
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let archive = try await makeArchive(in: dir, files: githubLayout)
    let root = dir.appendingPathComponent("root with nothing yet")
    let installer = RunnerInstaller(cacheDir: dir, commands: ProcessCommandRunner())
    try await installer.verifyAndExtract(
        archive: archive, expectedSHA256: try SHA256Hasher.hex(ofFileAt: archive).uppercased(), into: root)
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("config.sh").path))
    // The launch agent starts runsvc.sh at the top, as GitHub's svc.sh sets it up.
    let runsvc = root.appendingPathComponent("runsvc.sh").path
    #expect(FileManager.default.isExecutableFile(atPath: runsvc))
}

/// GitHub's archive has no runsvc.sh at the top. Helmr 0.1.0 required one, so every setup stopped
/// with "the download did not contain the runner".
@Test func anArchiveWithRunsvcOnlyAtTheTopIsIncomplete() async throws {
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let archive = try await makeArchive(in: dir, files: ["config.sh", "runsvc.sh"])
    await #expect(throws: InstallError.incompleteArchive) {
        try await RunnerInstaller(cacheDir: dir, commands: ProcessCommandRunner()).verifyAndExtract(
            archive: archive, expectedSHA256: try SHA256Hasher.hex(ofFileAt: archive),
            into: dir.appendingPathComponent("root"))
    }
}

/// Opt-in: unpacks a real runner archive from GitHub, so the fixtures above cannot drift from it.
/// HELMR_RUNNER_ARCHIVE=<path to actions-runner-osx-arm64-*.tar.gz>
@Test(.enabled(if: ProcessInfo.processInfo.environment["HELMR_RUNNER_ARCHIVE"] != nil))
func unpacksGitHubsRealArchive() async throws {
    let archive = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["HELMR_RUNNER_ARCHIVE"]))
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("root")
    try await RunnerInstaller(cacheDir: dir, commands: ProcessCommandRunner()).verifyAndExtract(
        archive: archive, expectedSHA256: try SHA256Hasher.hex(ofFileAt: archive), into: root)
    for script in ["config.sh", "run.sh", "runsvc.sh", "bin/runsvc.sh"] {
        #expect(FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(script).path), "\(script)")
    }
}

@Test func refusesAnArchiveWhoseHashDiffers() async throws {
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let archive = try await makeArchive(in: dir, files: githubLayout)
    let root = dir.appendingPathComponent("root")
    let actual = try SHA256Hasher.hex(ofFileAt: archive)
    await #expect(throws: InstallError.checksumMismatch(expected: "deadbeef", actual: actual)) {
        try await RunnerInstaller(cacheDir: dir, commands: ProcessCommandRunner())
            .verifyAndExtract(archive: archive, expectedSHA256: "deadbeef", into: root)
    }
    #expect(!FileManager.default.fileExists(atPath: root.path)) // nothing was extracted
}

@Test func refusesAnArchiveWithoutTheRunnerScripts() async throws {
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let archive = try await makeArchive(in: dir, files: ["readme.txt"])
    await #expect(throws: InstallError.incompleteArchive) {
        try await RunnerInstaller(cacheDir: dir, commands: ProcessCommandRunner()).verifyAndExtract(
            archive: archive, expectedSHA256: try SHA256Hasher.hex(ofFileAt: archive),
            into: dir.appendingPathComponent("root"))
    }
}

@Test func aCachedReleaseIsCopiedWithoutDownloading() async throws {
    let dir = try scratchDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let cached = dir.appendingPathComponent("cache/2.338.2")
    try FileManager.default.createDirectory(at: cached, withIntermediateDirectories: true)
    for name in ["config.sh", "runsvc.sh"] {
        try "#!/bin/sh\n".write(to: cached.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    // The URL cannot be fetched, so success proves no download was attempted.
    let release = RunnerRelease(version: "2.338.2", assetURL: URL(string: "https://invalid.invalid/x")!, sha256: "00")
    let installer = RunnerInstaller(cacheDir: dir.appendingPathComponent("cache"), commands: ProcessCommandRunner())

    let first = dir.appendingPathComponent("runners/acme-widget")
    let second = dir.appendingPathComponent("runners/acme-gadget")
    try await installer.install(release, into: first)
    try await installer.install(release, into: second)
    #expect(FileManager.default.fileExists(atPath: first.appendingPathComponent("config.sh").path))
    #expect(FileManager.default.fileExists(atPath: second.appendingPathComponent("runsvc.sh").path))

    // A folder that already holds a runner is left alone.
    try "mine".write(to: first.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
    try await installer.install(release, into: first)
    #expect(FileManager.default.fileExists(atPath: first.appendingPathComponent("marker").path))
}

@Test func cacheDirSitsBesideTheRunners() {
    #expect(HelmrPaths(home: URL(fileURLWithPath: "/Users/someone")).cacheDir.path == "/Users/someone/.helmr/_cache")
}
