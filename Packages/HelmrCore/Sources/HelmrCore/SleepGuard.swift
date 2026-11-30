import Foundation
import IOKit.ps
import IOKit.pwr_mgt

public enum SleepPolicy {
    /// Stay awake this long after the last job, so a follow-up job is not missed.
    public static let linger: TimeInterval = 120

    public static func shouldHold(enabled: Bool, busy: Bool, queuedMatchingJobs: Int, onACPower: Bool,
                                  allowOnBattery: Bool, lastActiveAt: Date?, now: Date) -> Bool {
        guard enabled, onACPower || allowOnBattery else { return false }
        if busy || queuedMatchingJobs > 0 { return true }
        if let lastActiveAt { return now.timeIntervalSince(lastActiveAt) < linger }
        return false
    }
}

public protocol PowerAsserting: AnyObject {
    var isHeld: Bool { get }
    func hold(reason: String)
    func release()
}

/// Prevents idle system sleep. The display may still sleep. Closing the lid still sleeps the Mac.
public final class IOPMSleepAsserter: PowerAsserting {
    private var assertion: IOPMAssertionID?

    public init() {}
    deinit { release() }

    public var isHeld: Bool { assertion != nil }

    public func hold(reason: String) {
        guard assertion == nil else { return }
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        if result == kIOReturnSuccess { assertion = id }
    }

    public func release() {
        guard let id = assertion else { return }
        IOPMAssertionRelease(id)
        assertion = nil
    }
}

public enum PowerSource {
    /// True on mains power, and on a Mac with no battery.
    public static func isOnACPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue()
        else { return true }
        return (type as String) == kIOPSACPowerValue
    }
}

/// Applies the policy to a power assertion. Call `update` on every tick.
public final class SleepGuard {
    private let asserter: any PowerAsserting
    private let isOnACPower: () -> Bool
    private var lastActiveAt: Date?
    /// While the assertion is held only for the two minutes after a job, the moment they end.
    /// Nil otherwise: while nothing holds it, and while a job runs or waits, when the next
    /// update decides.
    public private(set) var releaseAt: Date?

    public init(asserter: any PowerAsserting, isOnACPower: @escaping () -> Bool) {
        self.asserter = asserter
        self.isOnACPower = isOnACPower
    }

    @discardableResult
    public func update(enabled: Bool, allowOnBattery: Bool, busy: Bool, queuedMatchingJobs: Int, now: Date) -> Bool {
        let active = busy || queuedMatchingJobs > 0
        if active { lastActiveAt = now }
        let hold = SleepPolicy.shouldHold(
            enabled: enabled, busy: busy, queuedMatchingJobs: queuedMatchingJobs, onACPower: isOnACPower(),
            allowOnBattery: allowOnBattery, lastActiveAt: lastActiveAt, now: now)
        releaseAt = hold && !active ? lastActiveAt.map { $0.addingTimeInterval(SleepPolicy.linger) } : nil
        if hold {
            if !asserter.isHeld { asserter.hold(reason: "Helmr: a GitHub Actions job is queued or running") }
        } else if asserter.isHeld {
            asserter.release()
        }
        return hold
    }
}
