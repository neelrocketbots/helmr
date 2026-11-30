import Foundation

/// Holds a fake's work at one point until the test opens the gate, so a test can look at a state
/// in progress without a wall-clock window that a loaded machine could overrun.
///
/// The fake calls `pass()`; the test waits with `reached()`, checks what it wants, then calls
/// `open()`. A cancelled task leaves the gate at once with `CancellationError`, as `Task.sleep`
/// would.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var arrivals = 0
    private var held: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var watchers: [CheckedContinuation<Void, Never>] = []

    init() {}

    /// Waits until the gate is open. Throws `CancellationError` when the task is cancelled.
    func pass() async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let (goNow, arrived) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
                    arrivals += 1
                    let arrived = watchers
                    watchers = []
                    // A cancel that came before this point found nothing to resume.
                    if isOpen || Task.isCancelled { return (true, arrived) }
                    held[id] = continuation
                    return (false, arrived)
                }
                arrived.forEach { $0.resume() }
                if goNow { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { held.removeValue(forKey: id) }?.resume()
        }
        try Task.checkCancellation()
    }

    /// Returns once work has reached the gate.
    func reached() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if arrivals > 0 { return true }
                watchers.append(continuation)
                return false
            }
            if now { continuation.resume() }
        }
    }

    /// Lets every waiting and later `pass()` through.
    func open() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { held = [:] }
            return Array(held.values)
        }
        waiting.forEach { $0.resume() }
    }
}
