import Foundation

/// How far an image build has got: the step it is on, of how many, or that it is finishing.
public struct BuildProgress: Sendable, Equatable {
    public var step: Int
    public var total: Int
    /// What the step does, as the Containerfile says it, cut short.
    public var label: String
    /// Every step ran and the image is being written out. BuildKit names no metadata step
    /// (`USER`, `CMD`), so the last step it names may be below the total: the finish, not the
    /// total, says the steps are done.
    public var finishing: Bool

    public init(step: Int, total: Int, label: String = "", finishing: Bool = false) {
        self.step = step
        self.total = total
        self.label = label
        self.finishing = finishing
    }

    /// The image is being written out, after the last of `total` steps.
    public static func finishing(total: Int) -> BuildProgress {
        BuildProgress(step: total, total: total, finishing: true)
    }

    /// "step 3 of 5"
    public var summary: String { "step \(step) of \(total)" }

    /// How much of the build is done, from 0 to 1: all of it once it is finishing.
    public var fraction: Double {
        if finishing { return 1 }
        return total > 0 ? min(1, max(0, Double(step) / Double(total))) : 0
    }

    /// Further on than `other`: a higher step, or the finish after any step.
    public func isPast(_ other: BuildProgress?) -> Bool {
        guard let other else { return true }
        if other.finishing { return false }
        return finishing || step > other.step
    }

    /// What a line of build output says of the build's progress, else nil.
    ///
    /// A step: BuildKit's plain progress, as `container build --progress plain` and `docker build`
    /// print it (`#7 [3/5] RUN …`, with any platform and stage before the count, as in
    /// `#7 [linux/arm64 3/5] RUN …` or `#7 [linux/arm64 build 3/5] RUN …`), and the lines of
    /// Docker's legacy builder (`Step 3/5 : RUN …`). A step's own output (`#7 0.512 …`) and its
    /// end (`#7 DONE 12.3s`, `#7 CACHED`) are not steps.
    ///
    /// The finish, with a total of 0 (the caller knows the total): BuildKit starting the export
    /// (`#9 exporting to oci image format`, `#11 exporting to image`), or the legacy builder's
    /// `Successfully built …` and `Successfully tagged …`.
    public static func parse(_ line: String) -> BuildProgress? {
        if let match = line.wholeMatch(of: /#\d+ \[(?:\S+ )*(\d+)\/(\d+)\](?: (.*))?/) {
            return make(match.1, match.2, match.3.map(String.init))
        }
        if let match = line.wholeMatch(of: /Step (\d+)\/(\d+) : (.*)/) {
            return make(match.1, match.2, String(match.3))
        }
        if line.wholeMatch(of: /#\d+ exporting to .+/) != nil || line.hasPrefix("Successfully built ")
            || line.hasPrefix("Successfully tagged ") {
            return .finishing(total: 0)
        }
        return nil
    }

    private static func make(_ step: Substring, _ total: Substring, _ label: String?) -> BuildProgress? {
        guard let step = Int(step), let total = Int(total), step >= 1, total >= step else { return nil }
        return BuildProgress(step: step, total: total,
                             label: Phrase.clip(label ?? "", limit: 60))
    }
}

/// The furthest a build has got. Stages built side by side print their steps out of order: a
/// lower step seen later changes nothing, and nothing does after the finish.
struct BuildProgressTracker {
    private(set) var highest: BuildProgress?

    /// The new progress when `line` takes the build past the furthest so far, else nil.
    mutating func see(_ line: String) -> BuildProgress? {
        guard var progress = BuildProgress.parse(line) else { return nil }
        if progress.finishing { progress = .finishing(total: highest?.total ?? 0) }
        guard progress.isPast(highest) else { return nil }
        highest = progress
        return progress
    }
}

/// Runs an image build's CLI to its end, reporting its steps as they start.
enum BuildStream {
    /// How many of the last lines an error quotes, at most.
    static let tailLines = 6

    /// `what` names the command in a timeout's message. Throws `EngineError.command` with the end
    /// of the output when the CLI fails, `EngineError.timedOut` when `timeout` runs out first (the
    /// CLI is ended), and `CancellationError` when the task is cancelled (the CLI is ended too).
    static func run(_ attachment: any ContainerAttachment, timeout: TimeInterval, what: String,
                    progress: @escaping @Sendable (BuildProgress) -> Void,
                    timer: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) })
        async throws {
        enum Outcome: Sendable {
            case ended(Int32, [String])
            case timedOut
            case cancelled
        }
        let outcome = await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                var tracker = BuildProgressTracker()
                var tail: [String] = []
                for await line in attachment.lines {
                    if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                        tail.append(line)
                        if tail.count > tailLines { tail.removeFirst() }
                    }
                    if let step = tracker.see(line) { progress(step) }
                }
                return .ended(await attachment.exitCode(), tail)
            }
            group.addTask {
                await timer(timeout)
                return Task.isCancelled ? .cancelled : .timedOut
            }
            let first = await group.next() ?? .cancelled
            if case .ended = first {} else { attachment.detach() }
            group.cancelAll()
            return first
        }
        switch outcome {
        case .ended(0, _): return
        case .ended(let code, let tail): throw EngineError.command(detail(tail, code: code))
        case .timedOut: throw EngineError.timedOut(what)
        case .cancelled: throw CancellationError()
        }
    }

    /// The last lines that fit in 200 characters, the last one always: a build says why it
    /// failed at the end.
    static func detail(_ tail: [String], code: Int32) -> String {
        var kept: [String] = []
        var length = 0
        for line in tail.reversed() {
            let text = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !kept.isEmpty, length + text.count + 1 > 200 { break }
            kept.insert(text, at: 0)
            length += text.count + 1
        }
        return kept.isEmpty ? "exit code \(code)" : Phrase.clip(kept.joined(separator: " "), limit: 200)
    }
}
