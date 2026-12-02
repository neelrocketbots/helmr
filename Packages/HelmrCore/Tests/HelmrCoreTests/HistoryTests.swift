import Foundation
import Testing
@testable import HelmrCore

private func tempFile() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("helmr-history-\(UUID().uuidString)/nested/history.json")
}
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private func entry(_ n: Int, _ kind: HistoryEntry.Kind = .jobSucceeded) -> HistoryEntry {
    HistoryEntry(date: t0.addingTimeInterval(Double(n)), kind: kind, text: "entry \(n)",
                 url: URL(string: "https://github.com/acme/widget/actions/runs/\(n)"))
}

@Test func keepsTheNewestTenPerRunnerNewestFirst() {
    let url = tempFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
    let store = HistoryStore(fileURL: url)
    #expect(store.entries(for: "a").isEmpty)
    for n in 1...12 { store.append(entry(n), for: "a") }
    store.append(entry(99, .repaired), for: "b")

    let a = store.entries(for: "a")
    #expect(a.count == 10)
    #expect(a.first == entry(12))
    #expect(a.last == entry(3))
    #expect(store.entries(for: "b") == [entry(99, .repaired)])
}

@Test func survivesARestartAndForgetsARunner() {
    let url = tempFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
    HistoryStore(fileURL: url).append(entry(1), for: "a")
    let reopened = HistoryStore(fileURL: url)
    #expect(reopened.entries(for: "a") == [entry(1)])
    reopened.forget("a")
    #expect(HistoryStore(fileURL: url).entries(for: "a").isEmpty)
}

@Test func aCorruptFileIsTreatedAsEmpty() throws {
    let url = tempFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{ not json".utf8).write(to: url)
    let store = HistoryStore(fileURL: url)
    #expect(store.entries(for: "a").isEmpty)
    store.append(entry(1), for: "a") // and it recovers by writing a good file
    #expect(HistoryStore(fileURL: url).entries(for: "a") == [entry(1)])
}

@Test func historyFileLivesInApplicationSupport() {
    #expect(HelmrPaths(home: URL(fileURLWithPath: "/Users/someone")).historyFile.path
        == "/Users/someone/Library/Application Support/Helmr/history.json")
}

@Test func anEntryWrittenWithoutADurationStillDecodes() throws {
    let url = tempFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"{"a":[{"date":1800000000,"kind":"jobSucceeded","text":"entry 0"}]}"#.utf8).write(to: url)
    let entries = HistoryStore(fileURL: url).entries(for: "a")
    #expect(entries == [HistoryEntry(date: t0, kind: .jobSucceeded, text: "entry 0")])
    #expect(entries.first?.duration == nil)
}

@Test func aDurationSurvivesARestart() {
    let url = tempFile()
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent().deletingLastPathComponent()) }
    let timed = HistoryEntry(date: t0, kind: .jobFailed, text: "x", duration: 59)
    HistoryStore(fileURL: url).append(timed, for: "a")
    #expect(HistoryStore(fileURL: url).entries(for: "a") == [timed])
}

@Test func splitsAFinishedJobIntoItsNameAndResult() throws {
    let done = HistoryEntry(date: t0, kind: .jobSucceeded, text: "test, build and zip succeeded")
    let outcome = try #require(done.jobOutcome)
    #expect(outcome.name == "test, build and zip")
    #expect(outcome.result == "succeeded")
    let canceled = HistoryEntry(date: t0, kind: .jobFailed, text: "lint canceled")
    #expect(canceled.jobOutcome?.name == "lint")
    #expect(canceled.jobOutcome?.result == "canceled")
    // Not a job, or no name to split off: shown as written.
    #expect(HistoryEntry(date: t0, kind: .repaired, text: "Re-registered by Helmr").jobOutcome == nil)
    #expect(HistoryEntry(date: t0, kind: .jobFailed, text: "failed").jobOutcome == nil)
}
