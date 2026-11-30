import Foundation
import Network

/// Tells you once when a process exits, using a kernel event instead of polling.
public final class ProcessWatcher {
    private var source: (any DispatchSourceProcess)?
    private let queue: DispatchQueue

    public init(queue: DispatchQueue = .global(qos: .utility)) {
        self.queue = queue
    }

    deinit { cancel() }

    public func watch(pid: Int, onExit: @escaping @Sendable () -> Void) {
        cancel()
        // A non-positive pid names no process (0 and -1 address groups). A real one may also be
        // gone before the kernel event can be registered.
        guard pid > 0, kill(pid_t(pid), 0) == 0 || errno == EPERM else {
            queue.async(execute: onExit)
            return
        }
        let source = DispatchSource.makeProcessSource(identifier: pid_t(pid), eventMask: .exit, queue: queue)
        source.setEventHandler { [weak source] in
            source?.cancel() // one exit, one call
            onExit()
        }
        self.source = source
        source.resume()
    }

    public func cancel() {
        source?.cancel()
        source = nil
    }
}

/// Tells you when a file or folder changes, using a kernel event instead of polling.
public final class FileWatcher {
    private let source: any DispatchSourceFileSystemObject

    /// Returns nil when the path cannot be opened.
    public init?(url: URL, queue: DispatchQueue = .global(qos: .utility),
                 onChange: @escaping @Sendable () -> Void) {
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .rename, .delete], queue: queue)
        source.setEventHandler(handler: onChange)
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit { cancel() }

    public func cancel() {
        source.cancel()
    }
}

/// Follows the newest listener log and reads only what was added since the last poll.
public final class LogTailer {
    static let attachBytes: UInt64 = 512 * 1024

    private let diagDir: URL
    public private(set) var currentFile: URL?
    private var offset: UInt64 = 0
    private var partial = Data()
    private var snapshot = LogSnapshot.empty

    public init(diagDir: URL) {
        self.diagDir = diagDir
    }

    private func newestLog() -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: diagDir.path)) ?? []
        // File names carry a sortable UTC timestamp, so the last name is the newest log.
        return names.filter { $0.hasPrefix("Runner_") && $0.hasSuffix(".log") }.max()
            .map { diagDir.appendingPathComponent($0) }
    }

    public func poll() -> (snapshot: LogSnapshot, events: [RunnerLogEvent]) {
        guard let newest = newestLog(), let handle = try? FileHandle(forReadingFrom: newest) else {
            return (snapshot, [])
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0

        var reportEvents = true
        var skipCutLine = false
        if newest != currentFile {
            let firstAttach = currentFile == nil
            currentFile = newest
            partial = Data()
            snapshot = .empty
            if firstAttach {
                // Helmr just started: catch up quietly from the tail of an existing log.
                offset = size > Self.attachBytes ? size - Self.attachBytes : 0
                skipCutLine = offset > 0
                reportEvents = false
            } else {
                offset = 0 // the listener restarted: everything in the new file is news
            }
        }
        if size < offset { offset = 0 } // the file was truncated or replaced

        guard size > offset else { return (snapshot, []) }
        try? handle.seek(toOffset: offset)
        let added = (try? handle.readToEnd()) ?? Data()
        offset += UInt64(added.count)
        partial.append(added)

        var events: [RunnerLogEvent] = []
        while let newline = partial.firstIndex(of: 0x0A) {
            let line = String(decoding: partial[partial.startIndex..<newline], as: UTF8.self)
            partial.removeSubrange(partial.startIndex...newline)
            if skipCutLine {
                skipCutLine = false // the first line of a tail read is cut off mid-line
                continue
            }
            if let event = snapshot.apply(line: line), reportEvents { events.append(event) }
        }
        return (snapshot, events)
    }
}

/// Whether this Mac can reach the network, from `NWPathMonitor`.
public enum Reachability {
    /// Returns once the network is reachable, or after `limit`, whichever comes first. A Mac that
    /// just woke may take some seconds to rejoin its network; asking GitHub before then fails.
    public static func waitUntilReachable(limit: Duration = .seconds(15)) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let monitor = NWPathMonitor()
                let (statuses, continuation) = AsyncStream.makeStream(of: NWPath.Status.self)
                monitor.pathUpdateHandler = { continuation.yield($0.status) }
                continuation.onTermination = { _ in monitor.cancel() }
                monitor.start(queue: DispatchQueue(label: "app.helmr.reachability"))
                // Ends early, without a reachable path, when the group is cancelled.
                for await status in statuses where status == .satisfied { break }
                continuation.finish()
            }
            group.addTask { try? await Task.sleep(for: limit) }
            await group.next()
            group.cancelAll()
        }
    }
}
