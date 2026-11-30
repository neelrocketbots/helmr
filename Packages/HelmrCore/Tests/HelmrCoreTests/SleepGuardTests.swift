import Foundation
import Testing
@testable import HelmrCore

private final class FakeAsserter: PowerAsserting {
    var isHeld = false
    var holds = 0
    func hold(reason: String) {
        isHeld = true
        holds += 1
    }
    func release() { isHeld = false }
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Test func policy() {
    func hold(enabled: Bool = true, busy: Bool = false, queued: Int = 0, ac: Bool = true,
              battery: Bool = false, last: Date? = nil, now: Date = t0) -> Bool {
        SleepPolicy.shouldHold(enabled: enabled, busy: busy, queuedMatchingJobs: queued, onACPower: ac,
                               allowOnBattery: battery, lastActiveAt: last, now: now)
    }
    #expect(hold(busy: true))
    #expect(hold(queued: 1))
    #expect(!hold())
    #expect(!hold(enabled: false, busy: true))
    #expect(!hold(busy: true, ac: false))
    #expect(hold(busy: true, ac: false, battery: true))
    #expect(hold(last: t0.addingTimeInterval(-119)))   // lingers two minutes after the last work
    #expect(!hold(last: t0.addingTimeInterval(-120)))
}

@Test func guardHoldsLingersAndReleases() {
    let asserter = FakeAsserter()
    let sleepGuard = SleepGuard(asserter: asserter, isOnACPower: { true })

    #expect(sleepGuard.update(enabled: true, allowOnBattery: false, busy: true, queuedMatchingJobs: 0, now: t0))
    #expect(sleepGuard.update(enabled: true, allowOnBattery: false, busy: true, queuedMatchingJobs: 0,
                              now: t0.addingTimeInterval(15)))
    #expect(asserter.holds == 1) // held once, not once per tick

    #expect(sleepGuard.update(enabled: true, allowOnBattery: false, busy: false, queuedMatchingJobs: 0,
                              now: t0.addingTimeInterval(60)))
    #expect(!sleepGuard.update(enabled: true, allowOnBattery: false, busy: false, queuedMatchingJobs: 0,
                               now: t0.addingTimeInterval(140)))
    #expect(!asserter.isHeld)
}

@Test func theGuardSaysWhenTheLingerEnds() {
    let sleepGuard = SleepGuard(asserter: FakeAsserter(), isOnACPower: { true })
    sleepGuard.update(enabled: true, allowOnBattery: false, busy: true, queuedMatchingJobs: 0, now: t0)
    #expect(sleepGuard.releaseAt == nil) // busy: no end yet
    sleepGuard.update(enabled: true, allowOnBattery: false, busy: false, queuedMatchingJobs: 0,
                      now: t0.addingTimeInterval(30))
    #expect(sleepGuard.releaseAt == t0.addingTimeInterval(SleepPolicy.linger))
    sleepGuard.update(enabled: true, allowOnBattery: false, busy: false, queuedMatchingJobs: 0,
                      now: t0.addingTimeInterval(SleepPolicy.linger))
    #expect(sleepGuard.releaseAt == nil) // released
    sleepGuard.update(enabled: true, allowOnBattery: false, busy: false, queuedMatchingJobs: 2, now: t0)
    #expect(sleepGuard.releaseAt == nil) // queued jobs hold it until an update says otherwise
}

@Test func turningTheSettingOffReleasesAtOnce() {
    let asserter = FakeAsserter()
    let sleepGuard = SleepGuard(asserter: asserter, isOnACPower: { true })
    sleepGuard.update(enabled: true, allowOnBattery: false, busy: true, queuedMatchingJobs: 0, now: t0)
    #expect(!sleepGuard.update(enabled: false, allowOnBattery: false, busy: true, queuedMatchingJobs: 0, now: t0))
    #expect(!asserter.isHeld)
}

@Test func theRealAsserterHoldsAndReleases() {
    let asserter = IOPMSleepAsserter()
    asserter.hold(reason: "Helmr test")
    #expect(asserter.isHeld)
    asserter.hold(reason: "Helmr test") // holding twice keeps one assertion
    asserter.release()
    #expect(!asserter.isHeld)
    _ = PowerSource.isOnACPower() // must not crash on a desktop Mac with no battery
}
