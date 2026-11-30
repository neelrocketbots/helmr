import Foundation

/// Fixed English wording for times. Pure, so it is tested without a UI.
public enum Phrase {
    /// How long a finished job took: `45s`, `2m 32s`, `1h 04m`.
    public static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return "\(total)s" }
        if total < 3600 { return "\(total / 60)m \(pad(total % 60))s" }
        return "\(total / 3600)h \(pad(total % 3600 / 60))m"
    }

    /// How long a job has been running: `under a minute`, `2 min`, `1h 04m`.
    public static func running(since start: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        if total < 60 { return "under a minute" }
        if total < 3600 { return "\(total / 60) min" }
        return "\(total / 3600)h \(pad(total % 3600 / 60))m"
    }

    /// `just now`, `20s ago`, `2 min ago`, `3h ago`, `2d ago`.
    public static func ago(_ date: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(date)))
        if total < 5 { return "just now" }
        if total < 60 { return "\(total)s ago" }
        if total < 3600 { return "\(total / 60) min ago" }
        if total < 86_400 { return "\(total / 3600)h ago" }
        return "\(total / 86_400)d ago"
    }

    /// One line of at most `limit` characters: whitespace runs become one space, the end is cut with `…`.
    public static func clip(_ text: String, limit: Int = 240) -> String {
        let oneLine = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard oneLine.count > limit, limit > 1 else { return oneLine }
        return String(oneLine.prefix(limit - 1)) + "…"
    }

    private static func pad(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }
}

public struct DetailRow: Equatable, Sendable, Identifiable {
    public var label: String
    public var value: String
    public var id: String { label }

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

/// The rows of the panel's Details section.
public enum DetailRows {
    public static func rows(for status: RunnerStatus, now: Date, formatTime: (Date) -> String) -> [DetailRow] {
        let details = status.details
        var rows: [DetailRow] = []

        let process: String
        if let pid = details.pid {
            let uptime = status.processStartedAt.map { " · up \(Phrase.duration(now.timeIntervalSince($0)))" } ?? ""
            process = "pid \(pid)\(uptime)"
        } else {
            process = details.loaded ? "not running" : "not loaded"
        }
        rows.append(DetailRow(label: "Process", value: process))
        rows.append(DetailRow(label: "Last exit", value: details.lastExitCode.map { "code \($0)" } ?? "never exited"))

        let checked = details.remoteCheckedAt.map { " · \(Phrase.ago($0, now: now))" } ?? ""
        let gitHub: String
        switch details.remote {
        case .runner(let runner):
            gitHub = "\(runner.isOnline ? "online" : "offline") · \(runner.busy ? "busy" : "idle")\(checked)"
        case .missing:
            gitHub = "no runner with this name\(checked)"
        case .failed(let error):
            gitHub = Phrase.clip(error.explanation, limit: 120)
        case .notAsked:
            gitHub = "not asked yet"
        }
        rows.append(DetailRow(label: "GitHub says", value: gitHub))
        if let logLine = details.logLine {
            rows.append(DetailRow(label: "Log", value: logLine))
        }

        if let version = status.runnerVersion {
            rows.append(DetailRow(label: "Runner version", value: version))
        }
        if !details.repairAttempts.isEmpty {
            let count = details.repairAttempts.count
            let times = details.repairAttempts.map(formatTime).joined(separator: ", ")
            rows.append(DetailRow(label: "Tried", value: "\(count) \(count == 1 ? "time" : "times"): \(times)"))
        }
        return rows
    }
}

/// The text of a notification. nil means the event is recorded in history but not announced.
public enum EventText {
    public static func notification(for event: RunnerEvent,
                                    formatTime: (Date) -> String) -> (title: String, body: String)? {
        let repo = event.config.repo
        switch event.event {
        case .reRegistered(let lostAt, let at):
            return ("Helmr repaired \(repo)",
                    "GitHub dropped this runner’s registration at \(formatTime(lostAt)). Helmr re-registered it at \(formatTime(at)).")
        case .reRegistrationFailed(let message):
            return ("\(repo) needs you", Phrase.clip(message))
        case .repositoryBecamePublic:
            return ("Helmr stopped \(repo)", "The repository is now public, so Helmr stopped its runner.")
        case .sessionCreateRemoved:
            return nil
        }
    }

    /// For a runner whose answer just became "No" without an event of its own.
    public static func turnedBad(repo: String, answer: Answer) -> (title: String, body: String) {
        ("\(repo) will not run jobs", Phrase.clip(answer.reason ?? answer.headline))
    }
}
