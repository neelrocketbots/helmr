import Foundation
import Testing
import HelmrCore
@testable import HelmrTestSupport
@testable import HelmrUI

@MainActor @Test func selectionFollowsTheNumberOfRunners() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.load()
    #expect(model.runners.isEmpty)
    #expect(model.showsList)
    #expect(model.overall.headline == "No runners yet")

    await model.added(rig.widget)
    #expect(model.runners.map(\.name) == ["widget"])
    #expect(model.shownRunner?.name == "widget") // one runner: straight to its page
    #expect(!model.showsList)
    #expect(!model.canGoBack)

    await model.added(rig.gadget)
    model.selectedID = nil
    #expect(model.showsList)
    #expect(model.canGoBack)
    model.selectedID = rig.gadget.serviceLabel
    #expect(model.shownRunner?.name == "gadget")
    #expect(rig.settings.runners == [rig.widget, rig.gadget]) // added runners are remembered
}

@MainActor @Test func storedRunnersLoadWithTheirAnswers() async {
    let rig = ModelRig()
    rig.settings.add(rig.widget)
    let model = rig.model()
    await model.load()
    await model.refresh()
    #expect(model.runners.first?.status.state == .online)
    #expect(model.runners.first?.answer.headline == "Yes")
    #expect(model.overall.headline == "Yes")
}

@MainActor @Test func aStoredPausedRunnerStaysPaused() async {
    let rig = ModelRig()
    rig.settings.add(rig.widget)
    rig.settings.setPaused(true, rig.widget)
    let model = rig.model()
    await model.load()
    await model.refresh()
    #expect(model.runners.first?.answer.headline == "No, paused")
    #expect(!rig.service.calls.contains("load"))
}

@MainActor @Test func pauseAndResumeArePersisted() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    let id = rig.widget.serviceLabel

    await model.pause(id)
    #expect(rig.settings.pausedRunners == [id])
    #expect(model.runners.first?.status.state == .stopped)

    await model.resume(id)
    #expect(rig.settings.pausedRunners.isEmpty)
    #expect(model.runners.first?.status.state != .stopped)
    #expect(model.actionError == nil)
}

@MainActor @Test(.timeLimit(.minutes(1))) func aSecondActionWhileOneRunsIsIgnored() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    let id = rig.widget.serviceLabel
    await model.pause(id)
    rig.service.calls = []
    let gate = Gate()
    rig.service.duringLoad = { try? await gate.pass() }

    async let first: Void = model.resume(id)
    await gate.reached()
    #expect(model.busyActions == [id])
    await model.resume(id) // ignored while the first is still loading
    await model.pause(id)  // so is a different action on the same runner
    gate.open()
    await first

    #expect(rig.service.calls.filter { $0 == "load" }.count == 1)
    #expect(model.busyActions.isEmpty)
    #expect(rig.settings.pausedRunners.isEmpty)
}

@MainActor @Test func aFailedActionIsShownAndClearsTheBusyMark() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    await model.pause(rig.widget.serviceLabel)
    #expect(model.actionError?.contains("Operation not permitted") == true)
    #expect(model.busyActions.isEmpty)
}

@MainActor @Test func aRefusalToTouchAnotherFoldersAgentIsWordedAsHelmrs() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    rig.service.uninstallError = ServiceError.notHelmrs("/Users/someone/actions-runner")
    await model.pause(rig.widget.serviceLabel)
    #expect(model.actionError
        == "Helmr left a launch agent alone because it belongs to another folder: /Users/someone/actions-runner.")
}

@MainActor @Test func aRepairNotifiesAndShowsInTheAnswer() async {
    let rig = ModelRig()
    let model = rig.model()
    rig.settings.add(rig.widget)
    await model.load()
    model.start(runTimer: false)
    defer { model.stop() }

    rig.github.runnerResult = .success(nil) // GitHub dropped the registration
    await rig.fleet.refresh(rig.widget.serviceLabel)
    #expect(await eventually { rig.notifier.posts.count == 1 })
    #expect(rig.notifier.posts.first?.title == "Helmr repaired widget")

    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(60)
    await model.refresh(forceRemote: true)
    #expect(model.runners.first?.answer.fix == .showHistory)
    #expect(model.runners.first?.answer.reason == "Helmr re-registered this runner at 14:43. Nothing for you to do.")
    #expect(model.runners.first?.history.first?.kind == .repaired)
    #expect(rig.notifier.posts.count == 1) // coming back online is not news
}

@MainActor @Test func seeWhatHappenedAcknowledgesTheRepair() async {
    let rig = ModelRig()
    let model = rig.model()
    rig.settings.add(rig.widget)
    await model.load()
    model.start(runTimer: false)
    defer { model.stop() }
    let id = rig.widget.serviceLabel

    rig.github.runnerResult = .success(nil) // GitHub dropped the registration
    await rig.fleet.refresh(id)
    #expect(await eventually { rig.notifier.posts.count == 1 })
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(60)
    await model.refresh(forceRemote: true)
    #expect(model.runners.first?.answer.fix == .showHistory)
    #expect(!model.detailsOpen)

    await model.perform(.showHistory, for: id)
    #expect(model.runners.first?.answer.fix == nil) // the notice is gone
    #expect(model.runners.first?.answer.reason == "Online and waiting for work.")
    #expect(model.detailsOpen)
    #expect(model.runners.first?.history.first?.text == "Re-registered by Helmr") // still in Recent

    await model.refresh(forceRemote: true)
    #expect(model.runners.first?.answer.fix == nil) // and it stays acknowledged
}

@MainActor @Test func turningBadNotifiesOnceAndRespectsTheSetting() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    model.start(runTimer: false) // notifications come from the fleet's updates
    defer { model.stop() }
    let online = RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false)
    let offline = RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false)
    #expect(rig.notifier.posts.isEmpty)

    func goOffline() async {
        rig.github.runnerResult = .success(offline)
        rig.service.current = ServiceStatus(loaded: true, pid: nil, lastExitCode: 1)
        await model.refresh(forceRemote: true)
    }
    func goOnline() async {
        rig.github.runnerResult = .success(online)
        rig.service.current = ServiceStatus(loaded: true, pid: 100)
        await model.refresh(forceRemote: true)
        _ = await eventually { model.runners.first?.answer.tone == .good }
    }

    await goOffline()
    #expect(model.runners.first?.answer.tone == .bad)
    #expect(await eventually { !rig.notifier.posts.isEmpty })
    #expect(rig.notifier.posts.map(\.title) == ["widget will not run jobs"])
    await model.refresh(forceRemote: true)
    await settle()
    #expect(rig.notifier.posts.count == 1) // still bad: no second notification

    await goOnline()
    await goOffline()
    #expect(await eventually { rig.notifier.posts.count == 2 }) // bad again after a recovery

    await goOnline()
    model.notify = false
    await goOffline()
    await settle()
    #expect(rig.notifier.posts.count == 2)
    #expect(rig.settings.notify == false)
}

@MainActor @Test func theWorkFolderLimitIsStoredWhenChanged() {
    let rig = ModelRig()
    let model = rig.model()
    #expect(model.workFolderLimitGB == 20)
    model.workFolderLimitGB = 50
    #expect(rig.settings.workFolderLimitGB == 50)
}

@MainActor @Test func keepAwakeHoldsWhileAJobRuns() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    #expect(!rig.asserter.isHeld)

    model.keepAwake = true
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    await model.refresh(forceRemote: true)
    #expect(rig.asserter.isHeld)
    #expect(rig.settings.keepAwake)

    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    rig.clock.advance(121)
    await model.refresh(forceRemote: true)
    #expect(!rig.asserter.isHeld)
}

@MainActor @Test func aRejectedCredentialOffersSignIn() async {
    let rig = ModelRig()
    let model = rig.model()
    rig.github.repo = .failure(.unauthorized)
    await model.added(rig.widget)
    #expect(model.runners.first?.answer.headline == "Can’t tell")
    #expect(model.runners.first?.answer.fix == .signInAgain)

    var asked = 0
    model.onSignIn = { asked += 1 }
    await model.perform(.signInAgain, for: rig.widget.serviceLabel)
    #expect(asked == 1)
}

@MainActor @Test func signingInAgainLetsAStuckRepairTryAgain() async {
    let rig = ModelRig()
    let model = rig.model()
    rig.github.runnerResult = .success(nil)          // the registration is gone
    rig.github.tokenResult = .failure(.unauthorized) // and GitHub rejects Helmr's credential
    await model.added(rig.widget)                    // attempt 1
    rig.clock.advance(60)
    await model.refresh()                            // attempt 2
    rig.clock.advance(300)
    await model.refresh()                            // attempt 3, then it gives up
    #expect(model.runners.first?.status.attention == .credentialRejected)
    #expect(model.runners.first?.answer.fix == .signInAgain)
    rig.clock.advance(3600)
    await model.refresh(forceRemote: true)
    #expect(model.runners.first?.answer.fix == .signInAgain) // a refresh alone changes nothing
    #expect(rig.github.tokenCalls == 3)

    // The user signs in again; GitHub lists the runner once it is registered.
    rig.github.tokenResult = .success("REG")
    rig.registrar.afterConfigure = { [github = rig.github] in
        github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    }
    await model.credentialChanged()
    await model.refresh()
    #expect(rig.github.tokenCalls == 4)
    #expect(["Yes", "Not yet, fixing it"].contains(model.runners.first?.answer.headline ?? ""))
    #expect(model.runners.first?.status.attention == nil)
}

@MainActor @Test func fixActionsDoWhatTheySay() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    await model.added(rig.gadget)
    let id = rig.widget.serviceLabel
    model.selectedID = nil

    await model.perform(.keepAwakeOnBattery, for: id)
    #expect(model.keepAwake && model.allowOnBattery)
    #expect(rig.settings.keepAwake && rig.settings.allowOnBattery)

    let before = rig.github.runnerCalls
    await model.perform(.checkAgain, for: id)
    #expect(rig.github.runnerCalls > before) // it really asked GitHub

    await model.perform(.showHistory, for: id)
    #expect(model.selectedID == id)
    #expect(model.detailsOpen) // the page shows what happened

    var explained = 0
    model.onExplainPublicBlock = { explained += 1 }
    await model.perform(.explainPublicBlock, for: id)
    #expect(explained == 1)

    await model.pause(id)
    await model.perform(.resume, for: id)
    #expect(rig.settings.pausedRunners.isEmpty)

    await model.perform(.installEngine(.dockerDesktop), for: id)
    await model.perform(.openForkSettings, for: id)
    #expect(rig.opened.suffix(2) == [URL(string: "https://www.docker.com/products/docker-desktop/")!,
                                     URL(string: "https://github.com/acme/widget/settings/actions")!])
}

@MainActor @Test func removeForgetsTheRunnerAndWarnsWhenGitHubWasNotTold() async {
    let rig = ModelRig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9 // the runner GitHub lists is the one this folder registered
    let model = rig.model()
    await model.added(rig.widget)
    await model.remove(rig.widget.serviceLabel, deleteFolder: false)
    #expect(model.runners.isEmpty)
    #expect(rig.settings.runners.isEmpty)
    #expect(rig.github.deleted == [9])
    #expect(model.actionError == nil)

    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    await model.added(rig.widget)
    rig.registrar.configured = true
    rig.registrar.agentID = 9 // provably Helmr's: only the failure keeps GitHub from being told
    rig.github.runnerResult = .failure(.transport("offline"))
    await model.remove(rig.widget.serviceLabel, deleteFolder: false)
    #expect(model.runners.isEmpty)
    #expect(model.actionError?.contains("may still be listed") == true)
}

@MainActor @Test func openAtLoginFollowsTheLoginItem() async {
    let rig = ModelRig()
    let model = rig.model()
    #expect(!model.openAtLogin)
    model.setOpenAtLogin(true)
    #expect(model.openAtLogin && rig.loginItem.isEnabled)

    rig.loginItem.error = ServiceError.launchctl("not allowed")
    model.setOpenAtLogin(false)
    #expect(model.openAtLogin) // unchanged, because the system refused
    #expect(model.actionError != nil)
}

@MainActor @Test func theFirstRunnerTurnsOnOpenAtLoginOnce() async {
    let rig = ModelRig()
    let model = rig.model()
    #expect(!model.openAtLogin)
    await model.added(rig.widget)
    #expect(rig.loginItem.changes == [true])
    #expect(model.openAtLogin && rig.loginItem.isEnabled)
    #expect(rig.settings.loginItemRegistered)

    model.setOpenAtLogin(false) // the user turns it off in Settings
    await model.added(rig.gadget)
    #expect(rig.loginItem.changes == [true, false]) // never turned back on
    #expect(!model.openAtLogin)

    let relaunched = rig.model() // nor after a relaunch
    await relaunched.load()
    await relaunched.added(RunnerConfig(owner: "acme", repo: "gizmo", runnerName: "Mac-gizmo", labels: ["gizmo"]))
    #expect(rig.loginItem.changes == [true, false])
}

@MainActor @Test func linksOpenTheRightPlaces() async throws {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    let runner = try #require(model.runners.first)

    model.openRepository(runner)
    model.openRunnerSettings(runner)
    model.open(HistoryEntry(date: rig.clock.date, kind: .jobSucceeded, text: "build succeeded",
                            url: URL(string: "https://github.com/acme/widget/actions/runs/5")))
    model.open(HistoryEntry(date: rig.clock.date, kind: .repaired, text: "no link")) // nothing to open
    #expect(rig.opened.map(\.absoluteString) == [
        "https://github.com/acme/widget",
        "https://github.com/acme/widget/settings/actions/runners",
        "https://github.com/acme/widget/actions/runs/5",
    ])

    model.openJob(runner) // no job is running: nothing more is opened
    #expect(rig.opened.count == 3)
}

@MainActor @Test func wakingAsksGitHubAgain() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    let before = rig.github.runnerCalls
    await model.didWake()
    #expect(rig.github.runnerCalls > before)
}

@MainActor @Test func eachLogLinkRevealsItsOwnFolder() async throws {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    let runner = try #require(model.runners.first)

    model.revealRunnerLog(runner)
    model.revealServiceLog(runner)
    #expect(rig.revealed == [[rig.paths.diagDir(rig.widget)], [rig.paths.logDir(rig.widget)]])
}

@MainActor @Test func theContainerLogLinkRevealsTheContainersLogFile() async throws {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    let runner = try #require(model.runners.first)

    model.revealContainerLog(runner)
    #expect(rig.revealed == [[rig.paths.containerLog(rig.widget)]])
}

@MainActor @Test func aFailedRemoveKeepsTheRunnerPaused() async {
    let rig = ModelRig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9
    let model = rig.model()
    await model.added(rig.widget)
    let id = rig.widget.serviceLabel

    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    await model.remove(id, deleteFolder: false)
    #expect(model.actionError?.contains("Operation not permitted") == true)
    #expect(model.runners.map(\.id) == [id]) // still listed
    #expect(rig.settings.runners == [rig.widget]) // still remembered
    #expect(rig.settings.pausedRunners == [id]) // and paused, also after a relaunch
    #expect(rig.github.deleted.isEmpty)

    rig.service.uninstallError = nil
    await model.refresh(forceRemote: true)
    #expect(model.runners.first?.answer.headline == "No, paused")
    #expect(!rig.service.calls.contains("load"))

    await model.remove(id, deleteFolder: false) // Remove can be pressed again
    #expect(model.runners.isEmpty)
    #expect(rig.settings.runners.isEmpty)
    #expect(rig.github.deleted == [9])
    #expect(model.actionError == nil)
}

// MARK: - Timing, notifications and the login item (Task 3)

@MainActor @Test func keepAwakeIsReleasedWhenTheLingerEnds() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    model.keepAwake = true
    await model.refresh()
    #expect(rig.scheduler.pending.isEmpty) // nothing busy, nothing lingering: no timer

    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: true))
    await model.refresh(forceRemote: true)
    #expect(rig.asserter.isHeld)
    #expect(rig.scheduler.pending.isEmpty) // busy: the update that ends the job decides
    let lastBusy = rig.clock.date

    rig.clock.advance(30)
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: true, busy: false))
    await model.refresh(forceRemote: true)
    #expect(rig.asserter.isHeld) // the two minutes after a job
    #expect(rig.scheduler.pending == [lastBusy.addingTimeInterval(SleepPolicy.linger)]) // one timer, for its end

    rig.clock.advance(SleepPolicy.linger - 30)
    rig.scheduler.fire(now: rig.clock.date) // no fleet update comes
    #expect(!rig.asserter.isHeld)
    #expect(rig.scheduler.pending.isEmpty)
}

@MainActor @Test func wakingWaitsForTheNetworkThenAsksGitHubOnce() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    let before = rig.github.runnerCalls
    let callsWhileWaiting = Counter()
    rig.network.during = { [github = rig.github] in
        for _ in 0..<(github.runnerCalls - before) { callsWhileWaiting.increment() }
    }
    await model.didWake()
    #expect(rig.network.waits == 1)
    #expect(callsWhileWaiting.value == 0) // GitHub is asked only after the wait
    #expect(rig.github.runnerCalls == before + 1)
}

@MainActor @Test func aRepairGivenUpNotifiesOnce() async {
    let rig = ModelRig()
    let model = rig.model()
    rig.github.runnerResult = .success(nil) // the registration is gone
    rig.registrar.configureError = RegistrarError.configFailed("Http response code: NotFound")
    await model.added(rig.widget)           // attempt 1
    rig.clock.advance(60)
    await model.refresh()                   // attempt 2
    rig.clock.advance(300)

    model.start(runTimer: false)
    defer { model.stop() }
    await model.refresh()                   // attempt 3 fails: the repair gives up
    #expect(model.runners.first?.answer.tone == .bad)
    #expect(await eventually { !rig.notifier.posts.isEmpty })
    await settle()
    #expect(rig.notifier.posts.map(\.title) == ["widget needs you"])
}

@MainActor @Test func onlyTheFleetsUpdatesNotify() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.added(rig.widget)
    rig.github.runnerResult = .success(RemoteRunner(id: 9, name: "Mac-widget", isOnline: false, busy: false))
    rig.service.current = ServiceStatus(loaded: true, pid: nil, lastExitCode: 1)
    await model.refresh(forceRemote: true) // nobody listens to the fleet yet
    #expect(model.runners.first?.answer.tone == .bad) // the state is updated
    #expect(rig.notifier.posts.isEmpty) // but only the listener notifies

    model.start(runTimer: false)
    defer { model.stop() }
    await model.refresh(forceRemote: true)
    #expect(await eventually { !rig.notifier.posts.isEmpty })
    await settle()
    #expect(rig.notifier.posts.map(\.title) == ["widget will not run jobs"])
}

@MainActor @Test func openAtLoginCountsAsOfferedOnlyOnceItIsOn() async {
    let rig = ModelRig()
    let model = rig.model()
    rig.loginItem.error = ServiceError.launchctl("not allowed")
    await model.added(rig.widget)
    #expect(rig.loginItem.changes == [true])
    #expect(!rig.settings.loginItemRegistered) // it did not work, so it is offered again
    #expect(!model.openAtLogin)

    rig.loginItem.error = nil
    await model.added(rig.gadget)
    #expect(rig.loginItem.changes == [true, true])
    #expect(rig.settings.loginItemRegistered)
    #expect(model.openAtLogin)
}

@MainActor @Test func settingsLogsLinkRevealsTheRunnersServiceLogs() async {
    let rig = ModelRig()
    let model = rig.model()
    model.revealServiceLogs()
    #expect(rig.revealed == [[rig.home.appendingPathComponent(".helmr")]]) // no runners: Helmr's folder

    await model.added(rig.widget)
    await model.added(rig.gadget)
    model.revealServiceLogs()
    #expect(rig.revealed.last == [rig.paths.logDir(rig.widget), rig.paths.logDir(rig.gadget)])
}

// MARK: - Fix round 1

@MainActor @Test func theSettingsSwitchIsFinalEvenAfterARefusedFirstTry() async {
    let rig = ModelRig()
    let model = rig.model()
    rig.loginItem.error = ServiceError.launchctl("not allowed")
    await model.added(rig.widget) // the automatic try is refused
    rig.loginItem.error = nil
    model.setOpenAtLogin(true)    // the user turns it on in Settings
    model.setOpenAtLogin(false)   // and off again
    await model.added(rig.gadget)
    #expect(rig.loginItem.changes == [true, true, false]) // never turned back on by Helmr
    #expect(!model.openAtLogin)
    #expect(rig.settings.loginItemRegistered)
}

@MainActor @Test func removeNeverAsksToDeleteARunnerThatMayBeAnotherMacs() async {
    let rig = ModelRig()
    rig.registrar.configured = true
    rig.registrar.agentID = 5 // this folder registered runner 5; GitHub lists runner 9 under the name
    let model = rig.model()
    await model.added(rig.widget)
    await model.remove(rig.widget.serviceLabel, deleteFolder: false)
    #expect(model.runners.isEmpty)
    #expect(rig.github.deleted.isEmpty)
    #expect(model.actionError == "GitHub lists a runner named Mac-widget that may belong to another Mac, so Helmr left it there. "
        + "If it is this Mac’s, remove it on the repository’s runner settings page.")
}

@MainActor @Test func aRemovalUnfinishedOnThisMacStaysPausedUntilRemoveFinishesIt() async {
    let rig = ModelRig()
    rig.registrar.configured = true
    rig.registrar.agentID = 9
    let model = rig.model()
    await model.added(rig.widget)
    let id = rig.widget.serviceLabel

    rig.registrar.clearError = CocoaError(.fileWriteNoPermission)
    await model.remove(id, deleteFolder: false)
    #expect(rig.github.deleted == [9]) // GitHub was told
    #expect(model.actionError?.contains("Press Remove again") == true)
    #expect(model.runners.map(\.id) == [id])
    #expect(rig.settings.runners == [rig.widget])
    #expect(rig.settings.pausedRunners == [id])

    await model.resume(id) // does nothing for it
    await model.perform(.resume, for: id)
    #expect(rig.settings.pausedRunners == [id]) // never unpaused
    #expect(!rig.service.calls.contains("install"))
    #expect(!rig.service.calls.contains("load"))
    #expect(model.actionError?.contains("Press Remove again") == true)

    #expect(rig.settings.unfinishedRemovals == [id]) // the mark is on disk, not just in the fleet
    rig.relaunchFleet() // a fresh fleet over the same settings and home
    let relaunched = rig.model() // nor after a relaunch
    await relaunched.load()
    await relaunched.resume(id)
    #expect(rig.settings.pausedRunners == [id])
    #expect(!rig.service.calls.contains("load"))

    rig.registrar.clearError = nil
    await model.remove(id, deleteFolder: false) // Remove again finishes the job
    #expect(model.runners.isEmpty)
    #expect(rig.settings.runners.isEmpty)
    #expect(rig.settings.pausedRunners.isEmpty)
    #expect(rig.settings.unfinishedRemovals.isEmpty)
    #expect(model.actionError == nil)
}

@MainActor @Test func setupSavesTheRunnerAtOnceAndForgetsItWhenSetupIsUndone() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.load()
    await model.setupAdded(rig.site)
    #expect(rig.settings.runners == [rig.site]) // a quit during the wait leaves it adoptable
    #expect(await rig.fleet.statuses().map(\.config) == [rig.site])

    #expect(await model.setupRemoved(rig.site)) // finished
    #expect(rig.settings.runners.isEmpty)
    #expect(await rig.fleet.statuses().isEmpty)
}

@MainActor @Test func theNormalAddAfterSetupLeavesExactlyOneEntry() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.load()
    await model.setupAdded(rig.site)
    await model.added(rig.site)
    #expect(rig.settings.runners == [rig.site])
    #expect(model.runners.map(\.name) == ["site"])
}

@MainActor @Test func aFailedUndoOfSetupKeepsTheRunnerStoredAndShowsTheError() async {
    let rig = ModelRig()
    rig.registrar.configured = true
    let model = rig.model()
    await model.load()
    await model.setupAdded(rig.widget)
    rig.service.uninstallError = ServiceError.launchctl("Operation not permitted")
    #expect(await model.setupRemoved(rig.widget) == false) // setup must not say nothing was left
    #expect(model.actionError?.contains("Operation not permitted") == true)
    #expect(rig.settings.runners == [rig.widget]) // the next launch adopts and cleans it
    #expect(rig.settings.pausedRunners == [rig.widget.serviceLabel])
    #expect(await rig.fleet.statuses().count == 1)
}

/// Setup's Try Again after a cleanup that did not finish: the runner left paused in the fleet is
/// resumed, not left paused while setup waits for it.
@MainActor @Test func setupAddingARunnerLeftPausedResumesIt() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.load()
    await model.setupAdded(rig.site)
    await model.refresh()
    await model.pause(rig.site.serviceLabel)
    #expect(rig.settings.pausedRunners == [rig.site.serviceLabel])
    #expect(await rig.fleet.statuses().first?.state == .stopped)

    await model.setupAdded(rig.site)
    #expect(rig.settings.pausedRunners.isEmpty)
    #expect(rig.settings.runners == [rig.site])
    #expect(await rig.fleet.statuses().count == 1)
    #expect(await rig.fleet.statuses().first?.state != .stopped)
}

/// A runner left in the fleet with other settings than the new setup's, such as another engine:
/// the old entry is replaced, so the fleet runs what the settings hold.
@MainActor @Test func setupAddingARunnerWithOtherSettingsReplacesTheEntryLeftBehind() async {
    let rig = ModelRig()
    let model = rig.model()
    await model.load()
    await model.setupAdded(rig.site)
    await model.refresh()
    await model.pause(rig.site.serviceLabel)

    var changed = rig.site
    changed.kind = .isolated(IsolatedSettings(engine: .dockerDesktop, cpus: 2, memoryGB: 2))
    #expect(changed.serviceLabel == rig.site.serviceLabel)
    await model.setupAdded(changed)
    #expect(rig.settings.runners == [changed])
    #expect(rig.settings.pausedRunners.isEmpty)
    let statuses = await rig.fleet.statuses()
    #expect(statuses.map(\.config) == [changed])
    #expect(statuses.first?.state != .stopped)
}

/// Helmr 0.7.0 added a host runner for a repository that has an isolated runner. The host one is
/// shown; the isolated one is cleaned up at launch, and forgotten only once that worked.
@MainActor @Test func anIsolatedRunnerShadowedByAHostRunnerIsCleanedUpThenForgotten() async throws {
    let rig = ModelRig()
    let host = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"])
    rig.settings.add(rig.site)
    rig.defaults.set(try JSONEncoder().encode([host]), forKey: "runners")
    rig.engine.adopt(ContainerInfo(id: "helmr-acme-site-left", labels: [ContainerLabels.runner: rig.site.serviceLabel,
                                                                       ContainerLabels.runnerID: "41"],
                                   state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 41, name: "Mac-site", isOnline: true, busy: false))
    rig.engine.listError = .notRunning("stopped")

    let model = rig.model()
    await model.load()
    #expect(model.runners.map(\.status.config) == [host])
    await model.cleanUpShadowedRunners()
    #expect(rig.settings.shadowedIsolatedRunners == [rig.site]) // the engine did not answer: kept for next launch
    #expect(rig.engine.all.count == 1)

    rig.engine.listError = nil
    await model.cleanUpShadowedRunners()
    #expect(rig.settings.shadowedIsolatedRunners.isEmpty)
    #expect(rig.engine.all.isEmpty)
    #expect(rig.github.deleted == [41])
    #expect(rig.settings.runners == [host])
    #expect(model.runners.map(\.status.config) == [host])
}

@MainActor @Test func aShadowedIsolatedRunnerBusyWithAJobIsKeptUntilItIsDone() async throws {
    let rig = ModelRig()
    let host = RunnerConfig(owner: "acme", repo: "site", runnerName: "Mac-site", labels: ["site"])
    rig.settings.add(rig.site)
    rig.defaults.set(try JSONEncoder().encode([host]), forKey: "runners")
    rig.engine.adopt(ContainerInfo(id: "helmr-acme-site-busy", labels: [ContainerLabels.runner: rig.site.serviceLabel,
                                                                       ContainerLabels.runnerID: "41"],
                                   state: .running))
    rig.github.runnerResult = .success(RemoteRunner(id: 41, name: "Mac-site", isOnline: true, busy: true))

    let model = rig.model()
    await model.load()
    await model.cleanUpShadowedRunners()
    #expect(rig.settings.shadowedIsolatedRunners == [rig.site])
    #expect(rig.engine.live.count == 1)
    #expect(rig.github.deleted.isEmpty)

    rig.github.runnerResult = .success(RemoteRunner(id: 41, name: "Mac-site", isOnline: true, busy: false))
    await model.cleanUpShadowedRunners()
    #expect(rig.settings.shadowedIsolatedRunners.isEmpty)
    #expect(rig.engine.all.isEmpty)
    #expect(rig.github.deleted == [41])
}
