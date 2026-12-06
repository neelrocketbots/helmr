import Foundation

/// What an isolated runner's containers print, one container after another. The supervisor reads
/// it to tell whether the container connected; the fleet polls its events for the job history,
/// as it polls a runner's own log on this Mac. Each line is also written to `container.log`.
public final class ConsoleFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var current = LogSnapshot.empty
    private var pending: [RunnerLogEvent] = []
    private var handle: FileHandle?
    private var changed: (@Sendable () -> Void)?
    private let file: URL?
    private let previousFile: URL?
    private let now: @Sendable () -> Date
    /// The current container's lines read so far, as hashes, the engine CLI's own lines among them.
    private var linesRead: [Int] = []
    /// While the log is printed again after `rejoin`: the lines read before, and how far it got.
    private var replay: (lines: [Int], at: Int)?

    /// `file` nil keeps the output in memory only.
    public init(file: URL? = nil, previousFile: URL? = nil, now: @escaping @Sendable () -> Date = { Date() }) {
        self.file = file
        self.previousFile = previousFile
        self.now = now
    }

    deinit { try? handle?.close() }

    /// Called after each line that changed something, off the caller's actor.
    public func onChange(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { changed = handler }
    }

    /// A new container: a fresh snapshot, and a fresh file. The last container's file is kept.
    public func begin() {
        lock.withLock {
            current = .empty
            linesRead = []
            replay = nil
            try? handle?.close()
            handle = nil
            guard let file else { return }
            let files = FileManager.default
            try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let previousFile {
                try? files.removeItem(at: previousFile)
                try? files.moveItem(at: file, to: previousFile)
            }
            files.createFile(atPath: file.path, contents: nil)
            handle = try? FileHandle(forWritingTo: file)
        }
    }

    /// The current container, followed again after its engine CLI ended: the engine prints its log
    /// again from the start, so the lines read already are skipped. They are matched in order, not
    /// counted: a line read before that the log lacks, such as the dying CLI's own error, or the
    /// start of a log the engine no longer keeps, is passed over. The first line read before that
    /// matches nothing ahead is new.
    public func rejoin() {
        lock.withLock { replay = linesRead.isEmpty ? nil : (linesRead, 0) }
    }

    public func append(_ line: String) {
        let handler = lock.withLock { () -> (@Sendable () -> Void)? in
            let hash = line.hashValue
            if let (lines, at) = replay {
                if let match = lines[at...].firstIndex(of: hash) {
                    replay = match + 1 < lines.count ? (lines, match + 1) : nil
                    return nil
                }
                replay = nil
            }
            linesRead.append(hash)
            try? handle?.write(contentsOf: Data((line + "\n").utf8))
            var noticed = false
            if let problem = RunnerLogParser.problem(fromConsoleLine: line) {
                current.lastProblem = problem
                noticed = true
            }
            if let event = RunnerLogParser.event(fromConsoleLine: line) {
                current.apply(event)
                // The console has no session lines: listening means connected, as of now.
                if event == .listening { current.sessionCreatedAt = now() }
                pending.append(event)
                noticed = true
            }
            return noticed ? changed : nil
        }
        handler?()
    }

    /// The current container's state, without taking its events.
    public var snapshot: LogSnapshot { lock.withLock { current } }

    /// The current state, and the events since the last poll.
    public func poll() -> (snapshot: LogSnapshot, events: [RunnerLogEvent]) {
        lock.withLock {
            defer { pending = [] }
            return (current, pending)
        }
    }
}
