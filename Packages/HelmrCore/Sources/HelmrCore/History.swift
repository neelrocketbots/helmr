import Foundation

public struct HistoryEntry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case jobSucceeded
        case jobFailed
        case repaired
        case problem
    }
    public var date: Date
    public var kind: Kind
    public var text: String
    /// The job's or run's page on GitHub, when there is one.
    public var url: URL?
    /// How long a finished job ran, when Helmr saw it start. Files written before this field
    /// existed decode with nil.
    public var duration: TimeInterval?

    public init(date: Date, kind: Kind, text: String, url: URL? = nil, duration: TimeInterval? = nil) {
        self.date = date
        self.kind = kind
        self.text = text
        self.url = url
        self.duration = duration
    }
}

public extension HistoryEntry {
    /// A finished job's entry split into the job's name and how it ended (`succeeded`, `failed`,
    /// `canceled`), from its text, which Helmr writes as "<name> <result>". Nil for other entries,
    /// so the panel can show the outcome once, as a symbol, instead of also in words.
    var jobOutcome: (name: String, result: String)? {
        guard kind == .jobSucceeded || kind == .jobFailed, let space = text.lastIndex(of: " ") else {
            return nil
        }
        let name = text[..<space].trimmingCharacters(in: .whitespaces)
        let result = text[text.index(after: space)...]
        guard !name.isEmpty, !result.isEmpty else { return nil }
        return (name, String(result))
    }
}

public extension HelmrPaths {
    var historyFile: URL { home.appendingPathComponent("Library/Application Support/Helmr/history.json") }
}

/// The last few things that happened to each runner, keyed by service label.
public final class HistoryStore: @unchecked Sendable {
    public static let limit = 10
    private let fileURL: URL
    private let lock = NSLock()
    private var loaded: [String: [HistoryEntry]]?

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    private func all() -> [String: [HistoryEntry]] {
        if let loaded { return loaded }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let value = (try? Data(contentsOf: fileURL))
            .flatMap { try? decoder.decode([String: [HistoryEntry]].self, from: $0) } ?? [:]
        loaded = value
        return value
    }

    private func save(_ value: [String: [HistoryEntry]]) {
        loaded = value
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    public func entries(for label: String) -> [HistoryEntry] {
        lock.withLock { all()[label] ?? [] }
    }

    public func append(_ entry: HistoryEntry, for label: String) {
        lock.withLock {
            var value = all()
            value[label] = Array(([entry] + (value[label] ?? [])).prefix(Self.limit))
            save(value)
        }
    }

    public func forget(_ label: String) {
        lock.withLock {
            var value = all()
            value[label] = nil
            save(value)
        }
    }
}
