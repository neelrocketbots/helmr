import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

private let listening = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:30:01Z: Listening for Jobs\n"
private let started = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:32:35Z: Running job: build and test\n"
private let completed = "[x INFO Terminal] WRITE LINE: 2026-11-29 00:33:34Z: Job build and test completed with result: Succeeded\n"

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-watch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func append(_ text: String, to url: URL) throws {
    if !FileManager.default.fileExists(atPath: url.path) {
        FileManager.default.createFile(atPath: url.path, contents: nil)
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: Data(text.utf8))
}

/// Waits until `counter` fires or the time runs out.
private func waitFor(_ counter: Counter, atLeast count: Int = 1, seconds: Double = 3) async -> Bool {
    for _ in 0..<Int(seconds * 20) {
        if counter.value >= count { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return counter.value >= count
}

@Test func tailerReadsOnlyWhatIsNew() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appendingPathComponent("Runner_20261129-003000-utc.log")
    try append(listening + started, to: log)

    let tailer = LogTailer(diagDir: dir)
    let first = tailer.poll()
    #expect(first.snapshot.currentJob == "build and test")
    #expect(first.events.isEmpty) // lines that were already there are not news
    #expect(tailer.currentFile == log)

    #expect(tailer.poll().events.isEmpty) // nothing new

    try append(completed, to: log)
    let second = tailer.poll()
    #expect(second.events == [.jobCompleted("build and test", result: "Succeeded")])
    #expect(second.snapshot.currentJob == nil)
}

@Test func tailerWaitsForTheRestOfAHalfWrittenLine() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appendingPathComponent("Runner_20261129-003000-utc.log")
    try append(listening, to: log)
    let tailer = LogTailer(diagDir: dir)
    _ = tailer.poll()

    let half = started.index(started.startIndex, offsetBy: 40)
    try append(String(started[..<half]), to: log)
    #expect(tailer.poll().events.isEmpty)
    try append(String(started[half...]), to: log)
    #expect(tailer.poll().events == [.jobStarted("build and test")])
}

@Test func tailerMovesToANewerLogFile() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    try append(listening + started, to: dir.appendingPathComponent("Runner_20261129-003000-utc.log"))
    let tailer = LogTailer(diagDir: dir)
    #expect(tailer.poll().snapshot.currentJob == "build and test")

    // The listener restarted: a new file, read from its start, and its lines are news.
    let newer = dir.appendingPathComponent("Runner_20261129-010000-utc.log")
    try append(listening, to: newer)
    let reading = tailer.poll()
    #expect(reading.snapshot == .empty)
    #expect(reading.events == [.listening])
    #expect(tailer.currentFile == newer)
}

@Test func tailerHandlesAMissingFolderAndALargeLog() throws {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent("helmr-nope-\(UUID().uuidString)")
    let empty = LogTailer(diagDir: missing).poll()
    #expect(empty.snapshot == .empty && empty.events.isEmpty)

    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let noise = "[x INFO JobDispatcher] Job request processed succeed.\n"
    try append(started + String(repeating: noise, count: 25_000) + completed + started,
               to: dir.appendingPathComponent("Runner_20261129-003000-utc.log"))
    // Only the tail is read on attach, so the first `started` (2 MB back) is not seen, the last one is.
    #expect(LogTailer(diagDir: dir).poll().snapshot.currentJob == "build and test")
}

@Test func fileWatcherFiresWhenTheFileGrows() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("log.txt")
    try append("a\n", to: file)
    let fired = Counter()
    let watcher = try #require(FileWatcher(url: file) { fired.increment() })
    try append("b\n", to: file)
    #expect(await waitFor(fired))
    watcher.cancel()
    #expect(FileWatcher(url: dir.appendingPathComponent("missing")) { } == nil)
}

@Test func fileWatcherOnAFolderFiresWhenAFileIsAdded() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let fired = Counter()
    let watcher = try #require(FileWatcher(url: dir) { fired.increment() })
    try append("x", to: dir.appendingPathComponent("Runner_new.log"))
    #expect(await waitFor(fired))
    watcher.cancel()
}

@Test func processWatcherFiresWhenTheProcessExits() async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["0.3"]
    try process.run()
    let fired = Counter()
    let watcher = ProcessWatcher()
    watcher.watch(pid: Int(process.processIdentifier)) { fired.increment() }
    #expect(await waitFor(fired))
    #expect(fired.value == 1)
    watcher.cancel()
}

@Test func processWatcherFiresAtOnceForAProcessThatIsAlreadyGone() async throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    let fired = Counter()
    let watcher = ProcessWatcher()
    watcher.watch(pid: Int(process.processIdentifier)) { fired.increment() }
    #expect(await waitFor(fired))
}

@Test func processWatcherTreatsANonPositivePidAsAlreadyGone() async throws {
    for pid in [0, -1] {
        let fired = Counter()
        let watcher = ProcessWatcher()
        watcher.watch(pid: pid) { fired.increment() }
        #expect(await waitFor(fired))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(fired.value == 1)
        watcher.cancel()
    }
}

@Test func tailerKeepsTheLastProblemUntilListeningOrANewFile() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appendingPathComponent("Runner_20261129-003000-utc.log")
    try append(listening, to: log)
    let tailer = LogTailer(diagDir: dir)
    _ = tailer.poll()

    try append("[2026-11-29 01:00:00Z ERR  Terminal] WRITE ERROR: Failed to connect\n", to: log)
    #expect(tailer.poll().snapshot.lastProblem == "Failed to connect")
    try append(listening, to: log)
    #expect(tailer.poll().snapshot.lastProblem == nil)

    try append("[2026-11-29 01:05:00Z ERR  Terminal] WRITE ERROR: Again\n", to: log)
    #expect(tailer.poll().snapshot.lastProblem == "Again")
    try append(listening, to: dir.appendingPathComponent("Runner_20261129-010000-utc.log"))
    #expect(tailer.poll().snapshot.lastProblem == nil)
}

/// The wait after a wake ends by its limit at the latest, reachable network or not.
@Test func theWaitForTheNetworkEndsByItsLimit() async {
    let clock = ContinuousClock()
    let start = clock.now
    await Reachability.waitUntilReachable(limit: .milliseconds(300))
    #expect(clock.now - start < .seconds(2))
}
