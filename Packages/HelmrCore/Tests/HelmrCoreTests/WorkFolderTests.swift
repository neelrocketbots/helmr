import Foundation
import Testing
@testable import HelmrCore

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("helmr-workfolder-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func write(_ bytes: Int, to url: URL) throws {
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 1, count: bytes).write(to: url)
}

@Test func sizeCountsEveryFileAndIsZeroWhenMissing() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let work = root.appendingPathComponent("_work")
    try write(4096, to: work.appendingPathComponent("a/one.bin"))
    try write(10000, to: work.appendingPathComponent("b/c/two.bin"))
    #expect(WorkFolder.size(of: work) >= 14096)
    #expect(WorkFolder.size(of: root.appendingPathComponent("missing")) == 0)
}

@Test func sizeDoesNotFollowSymlinks() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let outside = root.appendingPathComponent("outside/big.bin")
    try write(1_000_000, to: outside)
    let work = root.appendingPathComponent("_work")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
        at: work.appendingPathComponent("link"), withDestinationURL: outside)
    #expect(WorkFolder.size(of: work) < 1_000_000)
}

@Test func moveAsideRenamesTheFolder() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    let work = root.appendingPathComponent("_work")
    try write(100, to: work.appendingPathComponent("x/file.txt"))
    let moved = try #require(try WorkFolder.moveAside(work))
    #expect(moved.lastPathComponent.hasPrefix("_work.cleaning-"))
    #expect(FileManager.default.fileExists(atPath: moved.appendingPathComponent("x/file.txt").path))
    #expect(!FileManager.default.fileExists(atPath: work.path))
    #expect(try WorkFolder.moveAside(work) == nil)
}

@Test func deleteLeftoversRemovesOnlyCleaningSiblings() throws {
    let root = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["_work.cleaning-A", "_work.cleaning-B", "_diag", "_work"] {
        try write(10, to: root.appendingPathComponent(name).appendingPathComponent("f"))
    }
    WorkFolder.deleteLeftovers(beside: root.appendingPathComponent("_work"))
    let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
    #expect(left == ["_diag", "_work"])
}

@Test func workDirIsInTheRunnerFolder() {
    let config = RunnerConfig(owner: "acme", repo: "widget", runnerName: "Mac-widget", labels: ["widget"])
    let paths = HelmrPaths(home: URL(fileURLWithPath: "/Users/someone"))
    #expect(paths.workDir(config).path == "/Users/someone/.helmr/acme-widget/_work")
}
