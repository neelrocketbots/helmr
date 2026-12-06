import Foundation
import Testing
@testable import HelmrCore
@testable import HelmrTestSupport

@Test func theScheduleAsksAtOnceThenOnItsInterval() {
    var schedule = RemoteSchedule()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var asks: [Bool] = []
    asks.append(schedule.claim(at: start, after: nil, force: false)) // never asked
    asks.append(schedule.claim(at: start.addingTimeInterval(59), after: .connecting, force: false))
    asks.append(schedule.claim(at: start.addingTimeInterval(60), after: .connecting, force: false))
    asks.append(schedule.claim(at: start.addingTimeInterval(359), after: .online, force: false))
    asks.append(schedule.claim(at: start.addingTimeInterval(359), after: .online, force: true))
    schedule.askAtNextTick()
    asks.append(schedule.claim(at: start.addingTimeInterval(360), after: .online, force: false))
    #expect(asks == [true, false, true, false, true, true])
    #expect(schedule.answeredAt == nil)
    schedule.answered(at: start)
    #expect(schedule.answeredAt == start)
}

@Test func healthyStatesAreAskedAboutEveryFiveMinutes() {
    for state: RunnerState in [.online, .busy(job: nil), .stopped, .blockedPublicRepo] {
        #expect(RemoteSchedule.interval(after: state) == 300)
    }
    for state: RunnerState? in [nil, .connecting, .offline, .registrationLost, .needsAttention("x"), .unknown("x")] {
        #expect(RemoteSchedule.interval(after: state) == 60)
    }
    #expect(Supervisor.interval(after: .online) == RemoteSchedule.interval(after: .online))
}

@Test func theUsersLastActionWins() {
    var intent = UserIntent(userStopped: false)
    #expect(!intent.abandoned)
    let before = intent.stopCount
    intent.stop()
    #expect(intent.abandoned && !intent.startStillWanted(stopsBefore: before))
    intent.userStopped = false
    #expect(intent.startStillWanted(stopsBefore: intent.stopCount))
    intent.remove()
    #expect(intent.removed && intent.abandoned && !intent.startStillWanted(stopsBefore: intent.stopCount))
    intent.removalFailed()
    #expect(!intent.removed && intent.userStopped)
}

private actor TurnUser {
    let turn = OperationTurn()
    var order: [String] = []
    func tryTick() -> Bool {
        guard turn.take() else { return false }
        return true
    }
    func waitAndRecord(_ name: String) async {
        await turn.acquire()
        order.append(name)
        turn.release()
    }
    func release() { turn.release() }
    var waiting: Int { turn.waiting }
}

@Test(.timeLimit(.minutes(1))) func oneOperationAtATime() async {
    let user = TurnUser()
    #expect(await user.tryTick())
    #expect(!(await user.tryTick())) // a second tick returns at once
    async let start: Void = user.waitAndRecord("start")
    while await user.waiting == 0 { await Task.yield() }
    #expect(await user.order.isEmpty)
    await user.release()
    await start
    #expect(await user.order == ["start"])
    #expect(await user.tryTick()) // free again
}

@Test func theForkPolicyIsReadOnlyForAPublicRepositoryWhenAskedFor() async throws {
    let github = FakeGitHub()
    #expect(try await RepositoryCheck.visibility(of: github, readForkPolicy: true) == .isPrivate)
    #expect(github.forkPolicyCalls == 0)
    github.repo = .success(RepoInfo(isPrivate: false))
    #expect(try await RepositoryCheck.visibility(of: github, readForkPolicy: false) == .isPublic(policy: nil))
    #expect(github.forkPolicyCalls == 0)
    github.forkPolicy = .success(.firstTimeContributors)
    #expect(try await RepositoryCheck.visibility(of: github, readForkPolicy: true) == .isPublic(policy: .firstTimeContributors))
    github.repo = .failure(.rateLimited)
    await #expect(throws: GitHubError.rateLimited) { try await RepositoryCheck.visibility(of: github, readForkPolicy: true) }
}
