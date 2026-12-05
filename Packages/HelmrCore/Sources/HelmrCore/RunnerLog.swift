import Foundation

public enum RunnerLogEvent: Equatable, Sendable {
    case listening
    case jobStarted(String)
    case jobCompleted(String, result: String)
    case registrationDeleted
    case updateStarted
    case updateFinished
}

/// Recognises the few listener log lines Helmr cares about. The texts come from the
/// runner source (Runner.cs, JobDispatcher.cs, BrokerMessageListener.cs, SelfUpdater.cs).
public enum RunnerLogParser {
    /// The text after `WRITE ERROR: `, clipped to one line of at most 200 characters.
    public static func problem(fromLine line: String) -> String? {
        guard let marker = line.range(of: "WRITE ERROR: ") else { return nil }
        return Phrase.clip(String(line[marker.upperBound...]), limit: 200)
    }

    public static func event(fromLine line: String) -> RunnerLogEvent? {
        if line.contains("The runner registration has been deleted from the server") {
            return .registrationDeleted
        }
        guard let marker = line.range(of: "WRITE LINE: ") else { return nil }
        return event(fromMessage: line[marker.upperBound...])
    }

    /// A line the runner printed to its terminal, as an isolated runner's container shows it. The
    /// listener's log records the same text after `WRITE LINE: `.
    public static func event(fromConsoleLine line: String) -> RunnerLogEvent? {
        event(fromMessage: Substring(line.trimmingCharacters(in: .whitespaces)))
    }

    /// The text after `An error occurred: `, which the runner prints before it exits on an error.
    public static func problem(fromConsoleLine line: String) -> String? {
        guard let marker = line.range(of: "An error occurred: ") else { return nil }
        return Phrase.clip(String(line[marker.upperBound...]), limit: 200)
    }

    private static func event(fromMessage message: Substring) -> RunnerLogEvent? {
        if message.hasPrefix("Runner update in progress") { return .updateStarted }
        if message.hasPrefix("Runner update process finished") { return .updateFinished }
        if message.hasSuffix(": Listening for Jobs") { return .listening }
        if let start = message.range(of: ": Running job: ") {
            return .jobStarted(String(message[start.upperBound...]))
        }
        if let job = message.range(of: ": Job "),
           let end = message.range(of: " completed with result: ", options: .backwards),
           job.upperBound <= end.lowerBound {
            return .jobCompleted(String(message[job.upperBound..<end.lowerBound]),
                                 result: String(message[end.upperBound...]))
        }
        return nil
    }

    /// What a listener line says about its connection to GitHub, with the line's time.
    /// The texts come from BrokerMessageListener.cs, MessageListener.cs and BrokerServer.cs.
    public static func polling(fromLine line: String) -> (Date, PollingSignal)? {
        let signal: PollingSignal
        if line.contains("] Session created.") {
            signal = .sessionCreated
        } else if line.contains("Catch exception during ")
                    || (line.contains(" request to ") && line.contains(" timed out after ")) {
            signal = .failed
        } else {
            return nil
        }
        guard let date = timestamp(fromLine: line) else { return nil }
        return (date, signal)
    }

    public enum PollingSignal: Equatable, Sendable {
        case sessionCreated
        case failed
    }

    /// The UTC time a listener line starts with: `[2026-12-02 02:31:50Z INFO …`.
    static func timestamp(fromLine line: String) -> Date? {
        let chars = Array(line.utf8.prefix(22))
        guard chars.count == 22, chars[0] == UInt8(ascii: "["), chars[11] == UInt8(ascii: " "),
              chars[20] == UInt8(ascii: "Z") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for char in chars[range] {
                guard char >= 48, char <= 57 else { return nil }
                value = value * 10 + Int(char - 48)
            }
            return value
        }
        guard let year = number(1..<5), let month = number(6..<8), let day = number(9..<11),
              let hour = number(12..<14), let minute = number(15..<17), let second = number(18..<20)
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                  hour: hour, minute: minute, second: second))
    }
}

/// What the newest listener log says right now.
public struct LogSnapshot: Equatable, Sendable {
    public var currentJob: String?
    public var registrationDeleted: Bool
    public var updating: Bool
    /// The text of the newest `WRITE ERROR:` line, until the runner listens again.
    public var lastProblem: String?
    /// When the listener last opened a session with GitHub.
    public var sessionCreatedAt: Date?
    /// When one of its requests to GitHub last failed.
    public var lastPollFailureAt: Date?

    public init(currentJob: String? = nil, registrationDeleted: Bool = false, updating: Bool = false,
                lastProblem: String? = nil, sessionCreatedAt: Date? = nil, lastPollFailureAt: Date? = nil) {
        self.lastProblem = lastProblem
        self.sessionCreatedAt = sessionCreatedAt
        self.lastPollFailureAt = lastPollFailureAt
        self.currentJob = currentJob
        self.registrationDeleted = registrationDeleted
        self.updating = updating
    }

    public static let empty = LogSnapshot()

    /// A failing request is logged at least every few minutes: a 100-second timeout, then a
    /// back-off of up to a minute before the next try.
    public static let quietAfterFailure: TimeInterval = 300

    /// The listener has a session and its requests to GitHub are getting through: nothing failed
    /// since the session opened, or for longer than a failing listener stays quiet.
    public func isPolling(at now: Date) -> Bool {
        guard let sessionCreatedAt else { return false }
        guard let lastPollFailureAt, lastPollFailureAt >= sessionCreatedAt else { return true }
        return now.timeIntervalSince(lastPollFailureAt) > Self.quietAfterFailure
    }

    public init(text: String) {
        self = .empty
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            apply(line: String(line))
        }
    }

    /// Folds one log line into the snapshot and returns the event it carried, if any.
    /// `LogTailer` uses this too, so the problem text survives incremental reads.
    @discardableResult
    public mutating func apply(line: String) -> RunnerLogEvent? {
        if let problem = RunnerLogParser.problem(fromLine: line) { lastProblem = problem }
        if let (date, signal) = RunnerLogParser.polling(fromLine: line) {
            switch signal {
            case .sessionCreated: sessionCreatedAt = date
            case .failed: lastPollFailureAt = date
            }
        }
        guard let event = RunnerLogParser.event(fromLine: line) else { return nil }
        apply(event)
        return event
    }

    /// Folds one more log event into the snapshot. `LogTailer` (Task 14) uses this too.
    public mutating func apply(_ event: RunnerLogEvent) {
        switch event {
        case .listening:
            // A new listener starts clean, but the session it just opened still counts.
            self = LogSnapshot(sessionCreatedAt: sessionCreatedAt, lastPollFailureAt: lastPollFailureAt)
        case .jobStarted(let name): currentJob = name
        case .jobCompleted: currentJob = nil
        case .registrationDeleted:
            registrationDeleted = true
            currentJob = nil
        case .updateStarted: updating = true
        case .updateFinished: updating = false
        }
    }
}

public enum RunnerLogReader {
    /// Enough for hours of listener output, small enough to read every 15 seconds.
    static let tailBytes: UInt64 = 512 * 1024

    public static func snapshot(diagDir: URL) -> LogSnapshot {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: diagDir.path)) ?? []
        // File names carry a sortable UTC timestamp, so the last name is the newest log.
        guard let newest = names.filter({ $0.hasPrefix("Runner_") && $0.hasSuffix(".log") }).max(),
              let handle = try? FileHandle(forReadingFrom: diagDir.appendingPathComponent(newest))
        else { return .empty }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let offset = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if offset > 0, let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...]) // drop the cut-off first line
        }
        return LogSnapshot(text: text)
    }
}
