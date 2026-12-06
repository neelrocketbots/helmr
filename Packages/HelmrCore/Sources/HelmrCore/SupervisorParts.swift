import Foundation

/// When a supervisor next asks GitHub: every 60 seconds while something is wrong or settling,
/// every 300 while the runner is healthy. Shared by both kinds of runner.
struct RemoteSchedule {
    static let activeInterval: TimeInterval = 60
    static let healthyInterval: TimeInterval = 300

    /// When the last ask began. nil until the first, and after `askAtNextTick()`.
    private var askedAt: Date?
    /// When GitHub last answered, for Details.
    private(set) var answeredAt: Date?

    /// The wait before the next ask, given the state the last tick reported.
    static func interval(after state: RunnerState?) -> TimeInterval {
        switch state {
        case .online, .busy, .stopped, .blockedPublicRepo: healthyInterval
        default: activeInterval
        }
    }

    /// Whether this tick asks GitHub. When it does, the ask counts from `now`.
    mutating func claim(at now: Date, after state: RunnerState?, force: Bool) -> Bool {
        let due = askedAt.map { now.timeIntervalSince($0) >= Self.interval(after: state) } ?? true
        guard force || due else { return false }
        askedAt = now
        return true
    }

    mutating func answered(at date: Date) { answeredAt = date }

    /// The next tick asks, whatever the interval.
    mutating func askAtNextTick() { askedAt = nil }
}

/// What the user asked of a runner: paused, removed. The user's last action wins over any
/// operation that was under way.
struct UserIntent {
    var userStopped: Bool
    private(set) var removed = false
    /// Counts Stops and Removes. A Start that waited for its turn gives up if one came meanwhile.
    private(set) var stopCount = 0

    init(userStopped: Bool) {
        self.userStopped = userStopped
    }

    /// Paused or removed: nothing may start the runner.
    var abandoned: Bool { userStopped || removed }

    mutating func stop() {
        userStopped = true
        stopCount += 1
    }

    mutating func remove() {
        removed = true
        stopCount += 1
    }

    /// A removal that failed before GitHub was asked: the runner stays, paused.
    mutating func removalFailed() {
        removed = false
        userStopped = true
    }

    /// A Start that began when `stopCount` was `stopsBefore` is still wanted.
    func startStillWanted(stopsBefore: Int) -> Bool { !removed && stopCount == stopsBefore }
}

/// One operation at a time on a supervisor: a tick, a start or a removal. Lives inside the
/// supervisor actor and runs on it.
final class OperationTurn {
    private(set) var isTaken = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// How many callers wait for the turn.
    var waiting: Int { waiters.count }

    /// Takes the turn if it is free. A tick uses this: it returns at once rather than wait.
    func take() -> Bool {
        guard !isTaken else { return false }
        isTaken = true
        return true
    }

    /// Waits until the turn is free, then takes it.
    func acquire(isolation: isolated (any Actor)? = #isolation) async {
        while isTaken {
            await withCheckedContinuation { waiters.append($0) }
        }
        isTaken = true
    }

    func release() {
        isTaken = false
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }
}

/// A wait with a limit, for work that may never end.
enum Bounded {
    /// Whether `task` ends before `timer(limit)` returns. The timer is cancelled once it does.
    static func ends(_ task: Task<Void, Never>, within limit: TimeInterval,
                     timer: @escaping @Sendable (TimeInterval) async -> Void) async -> Bool {
        let race = Race()
        return await withCheckedContinuation { continuation in
            race.start(continuation)
            let clock = Task {
                await timer(limit)
                race.finish(false)
            }
            Task {
                await task.value
                // Finished first: a cancelled clock returns at once, and would report false.
                race.finish(true)
                clock.cancel()
            }
        }
    }

    /// The first `finish` resumes the waiter; later ones do nothing.
    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var waiter: CheckedContinuation<Bool, Never>?
        private var result: Bool?

        func start(_ continuation: CheckedContinuation<Bool, Never>) {
            let done = lock.withLock { () -> Bool? in
                if result == nil { waiter = continuation }
                return result
            }
            if let done { continuation.resume(returning: done) }
        }

        func finish(_ value: Bool) {
            let waiting = lock.withLock { () -> CheckedContinuation<Bool, Never>? in
                guard result == nil else { return nil }
                result = value
                defer { waiter = nil }
                return waiter
            }
            waiting?.resume(returning: value)
        }
    }
}

/// Whether a repository is private, and for a public one, how it guards fork pull requests.
enum Visibility: Equatable, Sendable {
    case isPrivate
    /// `policy` is nil when it was not asked for.
    case isPublic(policy: ForkApprovalPolicy?)
}

enum RepositoryCheck {
    /// Asks GitHub. The fork approval policy is read only for a public repository, and only when
    /// asked for: a runner on this Mac stops for any public repository, whatever the policy.
    static func visibility(of github: any GitHubAPI, readForkPolicy: Bool) async throws -> Visibility {
        guard try await github.repoInfo().isPrivate == false else { return .isPrivate }
        return .isPublic(policy: readForkPolicy ? try await github.forkApprovalPolicy() : nil)
    }
}
