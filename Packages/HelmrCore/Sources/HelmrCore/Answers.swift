import Foundation

/// The one thing the user can do about a runner's state.
public enum FixAction: Equatable, Hashable, Sendable {
    case signInAgain
    case retry
    case start
    case resume
    case keepAwakeOnBattery
    case explainPublicBlock
    case checkAgain
    case showHistory
    /// Start an isolated runner's engine, and try again.
    case startEngine(EngineKind)
    /// Open the engine's install page.
    case installEngine(EngineKind)
    /// Open the repository's Actions settings, where fork pull request approval is set.
    case openForkSettings
}

/// The answer to "will my next job run?" for one runner, or for all of them.
public struct Answer: Equatable, Sendable {
    /// Ordered from fine to worst. The menu bar icon shows the worst tone among all runners.
    public enum Tone: Int, Sendable, Comparable {
        case good, working, paused, unknown, warning, bad
        public static func < (lhs: Tone, rhs: Tone) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var tone: Tone
    public var headline: String
    public var reason: String?
    public var fix: FixAction?
    /// Nothing is wrong, but the next job cannot start yet ("Not yet"). The tone stays calm; the
    /// answer for all runners does not count this one as running.
    public var waitsForNow: Bool

    public init(tone: Tone, headline: String, reason: String?, fix: FixAction?, waitsForNow: Bool = false) {
        self.tone = tone
        self.headline = headline
        self.reason = reason
        self.fix = fix
        self.waitsForNow = waitsForNow
    }

    /// An SF Symbol. Each tone has its own shape, so colour is never the only signal.
    public var symbolName: String {
        switch tone {
        case .good: "checkmark.circle.fill"
        case .working: "arrow.triangle.2.circlepath"
        case .paused: "pause.circle"
        case .unknown: "questionmark.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .bad: "xmark.octagon.fill"
        }
    }

    var willRun: Bool { !waitsForNow && (tone == .good || tone == .working) }
}

public struct AnswerContext: Sendable {
    public var job: JobLink?
    /// When Helmr last re-registered this runner.
    public var repairedAt: Date?
    public var now: Date
    public var onACPower: Bool
    /// True when keep-awake is on and allowed on battery.
    public var keepsAwakeOnBattery: Bool
    public var formatTime: @Sendable (Date) -> String
    /// Why the runner needs the user, when it does. Decides the fix for `needsAttention`.
    public var attention: AttentionKind?
    /// The runner's service has a running process. Start cannot help an offline runner then.
    public var processRunning: Bool
    /// The runner's own log shows its requests to GitHub getting through.
    public var listenerPolling: Bool
    /// An isolated runner's engine and fork approval policy. nil for a runner on this Mac.
    public var isolated: IsolatedDetails?

    public init(job: JobLink?, repairedAt: Date?, now: Date, onACPower: Bool, keepsAwakeOnBattery: Bool,
                formatTime: @escaping @Sendable (Date) -> String, attention: AttentionKind? = nil,
                processRunning: Bool = false, listenerPolling: Bool = false, isolated: IsolatedDetails? = nil) {
        self.isolated = isolated
        self.listenerPolling = listenerPolling
        self.job = job
        self.repairedAt = repairedAt
        self.now = now
        self.onACPower = onACPower
        self.keepsAwakeOnBattery = keepsAwakeOnBattery
        self.formatTime = formatTime
        self.attention = attention
        self.processRunning = processRunning
    }
}

public enum AnswerBuilder {
    /// How long a repair stays in the headline area.
    static let repairNewsLifetime: TimeInterval = 3600

    public static func answer(for state: RunnerState, context: AnswerContext) -> Answer {
        switch state {
        case .online:
            if let repairedAt = context.repairedAt,
               context.now.timeIntervalSince(repairedAt) < repairNewsLifetime {
                return Answer(tone: .good, headline: "Yes",
                              reason: "Helmr re-registered this runner at \(context.formatTime(repairedAt)). Nothing for you to do.",
                              fix: .showHistory)
            }
            if let policy = context.isolated?.forkApproval, policy.isWeakerThanAllExternal {
                return Answer(tone: .good, headline: "Yes", reason: forkWarning(policy), fix: .openForkSettings)
            }
            if !context.onACPower, !context.keepsAwakeOnBattery {
                return Answer(tone: .good, headline: "Yes, while this Mac is awake",
                              reason: "On battery, so Helmr is not keeping it awake. Jobs wait up to 24 hours, then GitHub cancels them.",
                              fix: .keepAwakeOnBattery)
            }
            return Answer(tone: .good, headline: "Yes", reason: "Online and waiting for work.", fix: nil)
        case .busy(let logName):
            return Answer(tone: .working, headline: "Yes, one is running",
                          reason: context.job?.name ?? logName ?? "A job is running.", fix: nil)
        case .connecting:
            return Answer(tone: .working, headline: "Yes, in a moment", reason: "The runner is starting.", fix: nil)
        case .updating:
            return Answer(tone: .working, headline: "Yes, in a moment", reason: "The runner is updating itself.", fix: nil)
        case .preparing(let doing):
            if context.isolated?.waitingForLostJob == true {
                // GitHub frees the runner by itself, usually within 10 minutes: nothing to fix.
                return Answer(tone: .working, headline: "Not yet", reason: doing, fix: nil, waitsForNow: true)
            }
            return Answer(tone: .working, headline: "Yes, in a moment", reason: doing, fix: nil)
        case .registrationLost:
            return Answer(tone: .warning, headline: "Not yet, fixing it",
                          reason: "GitHub removed this runner’s registration. Helmr is registering it again.", fix: nil)
        case .needsAttention(let message):
            let fix: FixAction = switch context.attention {
            case .credentialRejected: .signInAgain
            case .cannotStopRunner: .checkAgain
            case .repairFailed, .containerFailing, .imageBuildFailed: .retry
            case .engineNotRunning: context.isolated.map { .startEngine($0.engine) } ?? .retry
            case .engineMissing: context.isolated.map { .installEngine($0.engine) } ?? .retry
            case nil: message == GitHubError.unauthorized.explanation ? .signInAgain : .retry
            }
            return Answer(tone: .bad, headline: "No", reason: message, fix: fix)
        case .offline:
            if context.processRunning, context.listenerPolling {
                // Seen after a Mac wakes: the listener polls happily and GitHub still lists it
                // offline. A restart does not help; GitHub catches up on its own.
                return Answer(tone: .bad, headline: "No",
                              reason: "GitHub lists the runner as offline, but it is connected and still checking for jobs. This is likely on GitHub’s side, so restarting the runner won’t help. Helmr keeps checking.",
                              fix: .checkAgain)
            }
            // Start Runner only when there is nothing running to start; otherwise look again.
            return Answer(tone: .bad, headline: "No", reason: "The runner is not connected to GitHub.",
                          fix: context.processRunning ? .checkAgain : .start)
        case .stopped:
            return Answer(tone: .paused, headline: "No, paused", reason: "You paused this runner.", fix: .resume)
        case .unknown(let message):
            return Answer(tone: .unknown, headline: "Can’t tell", reason: message,
                          fix: message == GitHubError.unauthorized.explanation ? .signInAgain : .checkAgain)
        case .blockedPublicRepo:
            return Answer(tone: .bad, headline: "No, stopped for safety",
                          reason: "This repository is now public. A pull request from a stranger could run code on this Mac, so Helmr stopped the runner.",
                          fix: .explainPublicBlock)
        }
    }

    /// The warning line of an idle isolated runner on a public repository whose fork pull requests
    /// can run without the owner's approval.
    static func forkWarning(_ policy: ForkApprovalPolicy) -> String {
        "Waiting for a job. " + forkAdvice(policy)
    }

    /// What to do about a public repository's fork approval policy, also shown when setup ends.
    public static func forkAdvice(_ policy: ForkApprovalPolicy) -> String {
        if policy == .unknown {
            return "Helmr could not read whether this public repository asks for your approval before running workflows from forks. Check it on GitHub."
        }
        return "This public repository runs workflows from some outside contributors’ forks without your approval. Require approval for all external contributors."
    }

    /// One answer for the whole Mac. With a single runner it is that runner's own answer.
    public static func overall(_ runners: [(repo: String, answer: Answer)]) -> Answer {
        guard let first = runners.first else {
            return Answer(tone: .unknown, headline: "No runners yet", reason: "Add a runner to get started.", fix: nil)
        }
        if runners.count == 1 { return first.answer }

        let worst = runners.max { $0.answer.tone < $1.answer.tone }!
        let running = runners.count { $0.answer.willRun }
        let total = runners.count
        if running == total {
            return Answer(tone: worst.answer.tone,
                          headline: total == 2 ? "Yes, on both runners" : "Yes, on all \(total) runners",
                          reason: nil, fix: nil)
        }
        let headline = running == 0
            ? (total == 2 ? "No, on neither runner" : "No, on none of the \(total) runners")
            : "On \(running) of \(total) runners"
        // The reason is a runner that will not run: one that waits may have a calmer tone than one that runs.
        let stuck = runners.filter { !$0.answer.willRun }.max { $0.answer.tone < $1.answer.tone } ?? worst
        return Answer(tone: worst.answer.tone, headline: headline,
                      reason: "\(stuck.repo): \(stuck.answer.reason ?? stuck.answer.headline)", fix: nil)
    }
}
