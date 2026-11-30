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
    public static func event(fromLine line: String) -> RunnerLogEvent? {
        if line.contains("The runner registration has been deleted from the server") {
            return .registrationDeleted
        }
        guard let marker = line.range(of: "WRITE LINE: ") else { return nil }
        let message = line[marker.upperBound...]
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
}

/// What the newest listener log says right now.
public struct LogSnapshot: Equatable, Sendable {
    public var currentJob: String?
    public var registrationDeleted: Bool
    public var updating: Bool

    public init(currentJob: String? = nil, registrationDeleted: Bool = false, updating: Bool = false) {
        self.currentJob = currentJob
        self.registrationDeleted = registrationDeleted
        self.updating = updating
    }

    public static let empty = LogSnapshot()

    public init(text: String) {
        self = .empty
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if let event = RunnerLogParser.event(fromLine: String(line)) { apply(event) }
        }
    }

    /// Folds one more log event into the snapshot. `LogTailer` (Task 14) uses this too.
    public mutating func apply(_ event: RunnerLogEvent) {
        switch event {
        case .listening: self = .empty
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
