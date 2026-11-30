import Foundation
import Testing
@testable import HelmrCore

private func tempRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-facts-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
}

@Test func theRecordedVersionIsReadBack() throws {
    let root = try tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(RunnerVersionReader.version(root: root) == nil)
    RunnerVersionReader.record("2.338.2", root: root)
    #expect(RunnerVersionReader.version(root: root) == "2.338.2")
}

@Test func aSelfUpdatedRunnerReportsTheVersionItsBinPointsAt() throws {
    let root = try tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    RunnerVersionReader.record("2.338.2", root: root)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("bin.2.340.0"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("bin").path,
                                               withDestinationPath: "bin.2.340.0")
    #expect(RunnerVersionReader.version(root: root) == "2.340.0")
}

@Test func recordingIntoAMissingFolderDoesNothing() {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-nope-\(UUID().uuidString)")
    RunnerVersionReader.record("2.338.2", root: missing) // must not throw or create the folder
    #expect(!FileManager.default.fileExists(atPath: missing.path))
    #expect(RunnerVersionReader.version(root: missing) == nil)
}

@Test func aLiveProcessHasAStartTimeInThePast() throws {
    let started = try #require(ProcessStart.date(pid: Int(ProcessInfo.processInfo.processIdentifier)))
    #expect(started <= Date())
    #expect(started > Date().addingTimeInterval(-86_400))
}

@Test func aMissingProcessHasNoStartTime() throws {
    #expect(ProcessStart.date(pid: 0) == nil)
    #expect(ProcessStart.date(pid: -1) == nil)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    #expect(ProcessStart.date(pid: Int(process.processIdentifier)) == nil)
}
