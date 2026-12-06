import Foundation

/// How far an image build has got: the step it is on, of how many.
public struct BuildProgress: Sendable, Equatable {
    public var step: Int
    public var total: Int
    /// What the step does, as the Containerfile says it, cut short.
    public var label: String

    public init(step: Int, total: Int, label: String = "") {
        self.step = step
        self.total = total
        self.label = label
    }

    /// "step 3 of 5"
    public var summary: String { "step \(step) of \(total)" }

    /// How much of the build is done, from 0 to 1.
    public var fraction: Double { total > 0 ? min(1, max(0, Double(step) / Double(total))) : 0 }

    /// The step a line of build output starts, when it starts one, else nil. Reads BuildKit's
    /// plain progress, as `container build --progress plain` and `docker build` print it
    /// (`#7 [3/5] RUN …`, or `#7 [stage-1 3/5] RUN …` in a stage with a name), and the
    /// lines of Docker's legacy builder (`Step 3/5 : RUN …`). A step's own output
    /// (`#7 0.512 …`) and its end (`#7 DONE 12.3s`, `#7 CACHED`) are not steps.
    public static func parse(_ line: String) -> BuildProgress? {
        if let match = line.wholeMatch(of: /#\d+ \[(?:\S+ )?(\d+)\/(\d+)\](?: (.*))?/) {
            return make(match.1, match.2, match.3.map(String.init))
        }
        if let match = line.wholeMatch(of: /Step (\d+)\/(\d+) : (.*)/) {
            return make(match.1, match.2, String(match.3))
        }
        return nil
    }

    private static func make(_ step: Substring, _ total: Substring, _ label: String?) -> BuildProgress? {
        guard let step = Int(step), let total = Int(total), step >= 1, total >= step else { return nil }
        return BuildProgress(step: step, total: total,
                             label: Phrase.clip(label ?? "", limit: 60))
    }
}

/// The highest step a build has reached. Stages built side by side print their steps out of
/// order: a lower step seen later changes nothing.
struct BuildProgressTracker {
    private(set) var highest: BuildProgress?

    /// The new progress when `line` starts a step past the highest so far, else nil.
    mutating func see(_ line: String) -> BuildProgress? {
        guard let progress = BuildProgress.parse(line), progress.step > (highest?.step ?? 0) else { return nil }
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
