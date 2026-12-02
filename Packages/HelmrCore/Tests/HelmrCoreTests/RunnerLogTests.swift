import Foundation
import Testing
@testable import HelmrCore

private let listening = "[2026-11-29 00:30:01Z INFO Terminal] WRITE LINE: 2026-11-29 00:30:01Z: Listening for Jobs"
private let started = "[2026-11-29 00:32:35Z INFO Terminal] WRITE LINE: 2026-11-29 00:32:35Z: Running job: build and test"
private let completed = "[2026-11-29 00:33:34Z INFO Terminal] WRITE LINE: 2026-11-29 00:33:34Z: Job build and test completed with result: Succeeded"
private let deleted = "[2026-11-26 14:41:54Z ERR  Terminal] WRITE ERROR: Failed to create a session. The runner registration has been deleted from the server, please re-configure. Runner registrations are automatically deleted for runners that have not connected to the service recently."
private let updateStart = "[2026-11-20 09:00:00Z INFO Terminal] WRITE LINE: Runner update in progress, do not shutdown runner."
private let updateEnd = "[2026-11-20 09:00:40Z INFO Terminal] WRITE LINE: Runner update process finished."
private let noise = "[2026-11-29 00:32:30Z INFO JobDispatcher] Job request 96886c03 processed succeed."

@Test func parsesEachKnownLine() {
    #expect(RunnerLogParser.event(fromLine: listening) == .listening)
    #expect(RunnerLogParser.event(fromLine: started) == .jobStarted("build and test"))
    #expect(RunnerLogParser.event(fromLine: completed) == .jobCompleted("build and test", result: "Succeeded"))
    #expect(RunnerLogParser.event(fromLine: deleted) == .registrationDeleted)
    #expect(RunnerLogParser.event(fromLine: updateStart) == .updateStarted)
    #expect(RunnerLogParser.event(fromLine: updateEnd) == .updateFinished)
    #expect(RunnerLogParser.event(fromLine: noise) == nil)
    #expect(RunnerLogParser.event(fromLine: "") == nil)
}

@Test func jobNameMayContainColonsAndTheWordCompleted() {
    let line = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:33:34Z: Job deploy: completed with result: stage completed with result: Failed"
    #expect(RunnerLogParser.event(fromLine: line)
        == .jobCompleted("deploy: completed with result: stage", result: "Failed"))
}

@Test func snapshotFollowsTheLastEvents() {
    #expect(LogSnapshot(text: "") == .empty)
    #expect(LogSnapshot(text: [listening, started].joined(separator: "\n")).currentJob == "build and test")
    #expect(LogSnapshot(text: [listening, started, completed].joined(separator: "\n")).currentJob == nil)

    let lost = LogSnapshot(text: [listening, started, deleted].joined(separator: "\n"))
    #expect(lost.registrationDeleted)
    #expect(lost.currentJob == nil)

    // A later successful start clears the lost flag.
    #expect(!LogSnapshot(text: [deleted, listening].joined(separator: "\n")).registrationDeleted)

    #expect(LogSnapshot(text: [listening, updateStart].joined(separator: "\n")).updating)
    #expect(!LogSnapshot(text: [listening, updateStart, updateEnd].joined(separator: "\n")).updating)
}

@Test func readerHandlesMissingAndLargeLogs() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-log-\(UUID().uuidString)")
    #expect(RunnerLogReader.snapshot(diagDir: dir) == .empty) // folder missing

    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(RunnerLogReader.snapshot(diagDir: dir) == .empty) // folder empty

    // The newest Runner_ log wins; Worker_ logs are ignored.
    try [listening, deleted].joined(separator: "\n")
        .write(to: dir.appendingPathComponent("Runner_20261126-140000-utc.log"), atomically: true, encoding: .utf8)
    try started.write(to: dir.appendingPathComponent("Worker_20261129-003235-utc.log"), atomically: true, encoding: .utf8)
    #expect(RunnerLogReader.snapshot(diagDir: dir).registrationDeleted)

    // 2 MB of noise, then a job start: only the tail is read, and it still parses.
    let filler = String(repeating: noise + "\n", count: 25_000)
    try (deleted + "\n" + filler + started + "\n")
        .write(to: dir.appendingPathComponent("Runner_20261129-003000-utc.log"), atomically: true, encoding: .utf8)
    let snapshot = RunnerLogReader.snapshot(diagDir: dir)
    #expect(snapshot.currentJob == "build and test")
    #expect(!snapshot.registrationDeleted) // that line is outside the tail
}

@Test func theLastErrorLineIsKeptUntilTheRunnerListensAgain() {
    let error = "[2026-11-26 14:41:54Z ERR  Terminal] WRITE ERROR: Failed to create a session. The runner registration has been deleted from the server, please re-configure."
    let listening = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:30:01Z: Listening for Jobs"
    #expect(LogSnapshot(text: error).lastProblem
        == "Failed to create a session. The runner registration has been deleted from the server, please re-configure.")
    #expect(LogSnapshot(text: [error, listening].joined(separator: "\n")).lastProblem == nil)
    #expect(LogSnapshot(text: listening).lastProblem == nil)
}

private let session = "[2026-12-02 02:32:02Z INFO BrokerMessageListener] Session created."
private let timedOut = "[2026-12-02 02:31:50Z WARN GitHubActionsService] GET request to https://broker.actions.githubusercontent.com/message?sessionId=4edf timed out after 100 seconds."
private let caught = "[2026-12-02 02:31:58Z ERR  BrokerMessageListener] Catch exception during get next message."
private let laterFailure = "[2026-12-02 03:00:00Z ERR  BrokerServer] Catch exception during request"

private func utc(_ text: String) -> Date {
    ISO8601DateFormatter().date(from: text)!
}

@Test func readsTheConnectionSignalsWithTheirTimes() {
    #expect(RunnerLogParser.polling(fromLine: session)! == (utc("2026-12-02T02:32:02Z"), .sessionCreated))
    #expect(RunnerLogParser.polling(fromLine: timedOut)! == (utc("2026-12-02T02:31:50Z"), .failed))
    #expect(RunnerLogParser.polling(fromLine: caught)! == (utc("2026-12-02T02:31:58Z"), .failed))
    #expect(RunnerLogParser.polling(fromLine: noise) == nil)
    #expect(RunnerLogParser.polling(fromLine: "Session created. no timestamp") == nil)
    #expect(RunnerLogParser.polling(fromLine: "[2026-12-0x 02:32:02Z INFO X] Session created.") == nil)
}

@Test func pollingMeansASessionAndNoRecentFailure() {
    let now = utc("2026-12-02T03:25:00Z")
    #expect(!LogSnapshot.empty.isPolling(at: now)) // no session seen

    // The session expired while the Mac slept; the listener opened a new one and went quiet.
    let recovered = LogSnapshot(text: [timedOut, caught, session].joined(separator: "\n"))
    #expect(recovered.isPolling(at: now))

    // A failure after the session counts until a failing listener would have logged again.
    let failing = LogSnapshot(text: [session, laterFailure].joined(separator: "\n"))
    #expect(!failing.isPolling(at: utc("2026-12-02T03:04:00Z")))
    #expect(failing.isPolling(at: utc("2026-12-02T03:05:01Z")))

    // Listening for Jobs starts a clean snapshot but keeps the session that preceded it.
    let started = LogSnapshot(text: [session, listening].joined(separator: "\n"))
    #expect(started.isPolling(at: now))
}
