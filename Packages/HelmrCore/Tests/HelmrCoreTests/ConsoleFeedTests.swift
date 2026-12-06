import Foundation
import Testing
@testable import HelmrCore

@Test func theConsoleSaysWhatTheListenersLogSays() {
    #expect(RunnerLogParser.event(fromConsoleLine: "2026-12-05 10:00:00Z: Listening for Jobs") == .listening)
    #expect(RunnerLogParser.event(fromConsoleLine: "2026-12-05 10:01:00Z: Running job: build") == .jobStarted("build"))
    #expect(RunnerLogParser.event(fromConsoleLine: "2026-12-05 10:03:00Z: Job build completed with result: Failed")
        == .jobCompleted("build", result: "Failed"))
    #expect(RunnerLogParser.event(fromConsoleLine: "√ Connected to GitHub") == nil)
    #expect(RunnerLogParser.problem(fromConsoleLine: "An error occurred: Not configured.") == "Not configured.")
    // The listener's own log is read as before.
    #expect(RunnerLogParser.event(fromLine: "[2026-12-05 10:00:00Z INFO Terminal] WRITE LINE: 2026-12-05 10:00:00Z: Listening for Jobs")
        == .listening)
}

@Test func theFeedFollowsOneContainerAtATime() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-feed-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("container.log")
    let previous = folder.appendingPathComponent("container.previous.log")
    let at = Date(timeIntervalSince1970: 1_800_000_000)
    let feed = ConsoleFeed(file: file, previousFile: previous, now: { at })
    let changes = Counter()
    feed.onChange { changes.add() }

    feed.begin()
    feed.append("√ Connected to GitHub")
    feed.append("2026-12-05 10:00:00Z: Listening for Jobs")
    feed.append("2026-12-05 10:01:00Z: Running job: build")
    #expect(changes.count == 2) // only lines that mean something
    #expect(feed.snapshot.sessionCreatedAt == at && feed.snapshot.currentJob == "build")
    #expect(feed.snapshot.isPolling(at: at.addingTimeInterval(60)))
    #expect(feed.poll().events == [.listening, .jobStarted("build")])
    #expect(feed.poll().events.isEmpty)

    feed.begin()
    #expect(feed.snapshot == .empty)
    feed.append("An error occurred: Not configured.")
    #expect(feed.snapshot.lastProblem == "Not configured.")
    #expect(try String(contentsOf: file, encoding: .utf8) == "An error occurred: Not configured.\n")
    #expect(try String(contentsOf: previous, encoding: .utf8).contains("Running job: build"))
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func add() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}

@Test func aContainerFollowedAgainIsNotReadTwice() {
    let feed = ConsoleFeed()
    feed.begin()
    feed.append("2026-12-05 10:00:00Z: Listening for Jobs")
    feed.append("2026-12-05 10:01:00Z: Running job: build")
    _ = feed.poll()
    feed.rejoin() // the engine prints the log again from the start
    feed.append("2026-12-05 10:00:00Z: Listening for Jobs")
    feed.append("2026-12-05 10:01:00Z: Running job: build")
    feed.append("2026-12-05 10:03:00Z: Job build completed with result: Succeeded")
    let (snapshot, events) = feed.poll()
    #expect(events == [.jobCompleted("build", result: "Succeeded")])
    #expect(snapshot.currentJob == nil)

    feed.begin() // a new container skips nothing
    feed.append("2026-12-05 11:00:00Z: Listening for Jobs")
    #expect(feed.poll().events == [.listening])
}

@Test func aCLIsOwnErrorDoesNotHideTheNextLineAfterAFollowAgain() {
    let feed = ConsoleFeed()
    feed.begin()
    feed.append("2026-12-05 10:00:00Z: Listening for Jobs")
    feed.append("error waiting for container: unexpected EOF") // the dying CLI's own line, not the container's
    _ = feed.poll()
    feed.rejoin()
    feed.append("2026-12-05 10:00:00Z: Listening for Jobs") // the container's log, printed again
    feed.append("2026-12-05 10:01:00Z: Running job: build")
    #expect(feed.poll().events == [.jobStarted("build")])
    #expect(feed.snapshot.currentJob == "build")

    // A log printed again without its first lines is still read once.
    feed.append("2026-12-05 10:03:00Z: Job build completed with result: Succeeded")
    _ = feed.poll()
    feed.rejoin()
    feed.append("2026-12-05 10:01:00Z: Running job: build")
    feed.append("2026-12-05 10:03:00Z: Job build completed with result: Succeeded")
    feed.append("2026-12-05 10:04:00Z: Running job: test")
    #expect(feed.poll().events == [.jobStarted("test")])
}

/// The `run` that started a container prints a blank line first; the console file inside the
/// container, read when it is followed again, does not have it, nor the dying CLI's own error.
@Test func aConsoleFileReadAfterTheRunStreamIsNotReadTwice() {
    let feed = ConsoleFeed()
    feed.begin()
    for line in ["", "√ Connected to GitHub", "", "2026-12-05 10:00:00Z: Listening for Jobs",
                 "2026-12-05 10:01:00Z: Running job: build", "error waiting for container: unexpected EOF"] {
        feed.append(line)
    }
    #expect(feed.poll().events == [.listening, .jobStarted("build")])
    feed.rejoin()
    for line in ["√ Connected to GitHub", "", "2026-12-05 10:00:00Z: Listening for Jobs",
                 "2026-12-05 10:01:00Z: Running job: build",
                 "2026-12-05 10:03:00Z: Job build completed with result: Succeeded"] {
        feed.append(line)
    }
    #expect(feed.poll().events == [.jobCompleted("build", result: "Succeeded")])
}
