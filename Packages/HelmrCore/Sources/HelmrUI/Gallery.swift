#if DEBUG
import HelmrCore
import SwiftUI

public struct GalleryScene: Identifiable {
    public var title: String
    public var runner: AppModel.Runner
    public var id: String { title }
}

/// Fixtures for every state the panel can show. Used by the gallery and by nothing else, and
/// built into Debug builds only. The names are made up.
@MainActor
public enum GalleryData {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let longRepo = "a-repository-with-a-very-long-name-that-goes-on-and-on-to-test-how-the-panel-truncates-it"
    static let longError = "config.sh failed: Http response code: NotFound from 'POST https://api.github.com/actions/runner-registration' (Request Id: C0FF:EE00:1234567:89ABCDE:65A1B2C3) {\"message\":\"Not Found\",\"documentation_url\":\"https://docs.github.com/rest\"} Response status code does not indicate success: 404 (Not Found). An error occurred: Not configured."

    static func runner(_ repo: String, _ state: RunnerState, job: JobLink? = nil, jobStartedAt: Date? = nil,
                       attention: AttentionKind? = nil, details: RunnerDetails? = nil, repairedAt: Date? = nil,
                       onACPower: Bool = true, history: [HistoryEntry] = []) -> AppModel.Runner {
        let config = RunnerConfig(owner: "acme", repo: repo, runnerName: "Mac-\(repo)",
                                  labels: [repo])
        let healthy = RunnerDetails(
            pid: 4242, loaded: true,
            remote: .runner(RemoteRunner(id: 9, name: config.runnerName, isOnline: true, busy: state.isBusy)),
            remoteCheckedAt: now.addingTimeInterval(-20))
        let status = RunnerStatus(
            config: config, state: state, job: job, jobStartedAt: jobStartedAt, checkedAt: now,
            attention: attention, details: details ?? healthy, runnerVersion: "2.338.2",
            processStartedAt: now.addingTimeInterval(-11_520))
        let context = AnswerContext(job: job, repairedAt: repairedAt, now: now, onACPower: onACPower,
                                    keepsAwakeOnBattery: false, formatTime: { _ in "14:43" }, attention: attention,
                                    processRunning: status.details.pid != nil,
                                    listenerPolling: status.details.listenerPolling)
        return AppModel.Runner(status: status, answer: AnswerBuilder.answer(for: state, context: context),
                               history: history)
    }

    static let job = JobLink(name: "build and test",
                             url: URL(string: "https://github.com/acme/widget/actions/runs/5/job/2")!,
                             runNumber: 412, branch: "feat/search")
    static let history = [
        HistoryEntry(date: now.addingTimeInterval(-600), kind: .jobSucceeded, text: "build and test succeeded",
                     url: job.url, duration: 152),
        HistoryEntry(date: now.addingTimeInterval(-900), kind: .jobFailed, text: "build and test failed",
                     url: job.url, duration: 59),
        HistoryEntry(date: now.addingTimeInterval(-1_800), kind: .jobFailed, text: "release build canceled",
                     url: job.url, duration: 94),
        HistoryEntry(date: now.addingTimeInterval(-90_000), kind: .repaired, text: "Re-registered by Helmr"),
    ]
    static let broken = RunnerDetails(
        pid: nil, lastExitCode: 1, loaded: true, remote: .failed(.unauthorized),
        remoteCheckedAt: now.addingTimeInterval(-40),
        repairAttempts: [now.addingTimeInterval(-360), now.addingTimeInterval(-300), now])

    public static let scenes: [GalleryScene] = [
        GalleryScene(title: "Idle and healthy", runner: runner("widget", .online, history: history)),
        GalleryScene(title: "Running a job", runner: runner(
            "widget", .busy(job: "build and test"), job: job,
            jobStartedAt: now.addingTimeInterval(-150), history: history)),
        GalleryScene(title: "Starting", runner: runner("widget", .connecting)),
        GalleryScene(title: "Updating itself", runner: runner("widget", .updating)),
        GalleryScene(title: "Registration lost, repairing", runner: runner("widget", .registrationLost)),
        GalleryScene(title: "Repaired", runner: runner(
            "widget", .online, repairedAt: now.addingTimeInterval(-120), history: history)),
        GalleryScene(title: "Needs you: sign in again", runner: runner(
            "widget", .needsAttention(GitHubError.unauthorized.explanation),
            attention: .credentialRejected, details: broken)),
        GalleryScene(title: "Needs you: long error", runner: runner(
            "widget", .needsAttention(longError), attention: .repairFailed, details: broken)),
        GalleryScene(title: "Offline", runner: runner(
            "widget", .offline,
            details: RunnerDetails(pid: nil, lastExitCode: 1, loaded: true,
                                   remote: .runner(RemoteRunner(id: 9, name: "x", isOnline: false, busy: false)),
                                   remoteCheckedAt: now.addingTimeInterval(-125)))),
        GalleryScene(title: "Offline on GitHub only", runner: runner(
            "widget", .offline,
            details: RunnerDetails(pid: 4242, loaded: true,
                                   remote: .runner(RemoteRunner(id: 9, name: "x", isOnline: false, busy: false)),
                                   remoteCheckedAt: now.addingTimeInterval(-20), listenerPolling: true))),
        GalleryScene(title: "Paused", runner: runner("widget", .stopped, details: .empty)),
        GalleryScene(title: "Can’t tell", runner: runner(
            "widget", .unknown(GitHubError.transport("The Internet connection appears to be offline.").explanation))),
        GalleryScene(title: "Repository went public", runner: runner("widget", .blockedPublicRepo, details: .empty)),
        GalleryScene(title: "On battery", runner: runner("widget", .online, onACPower: false)),
        GalleryScene(title: "A very long repository name", runner: runner(
            longRepo, .busy(job: "a job with a long name that should be cut in the middle"),
            job: JobLink(name: "a job with a long name that should be cut in the middle somewhere sensible",
                         url: job.url, runNumber: 1234567, branch: "main"),
            jobStartedAt: now.addingTimeInterval(-3840), history: history)),
    ]

    public static let list: [AppModel.Runner] = [
        runner("widget", .busy(job: "build and test"), job: job, jobStartedAt: now.addingTimeInterval(-150)),
        runner("gadget", .online),
        runner(longRepo, .needsAttention(GitHubError.unauthorized.explanation), attention: .credentialRejected,
               details: broken),
    ]
}

/// Every state of the panel, side by side. Opened with the `--gallery` launch argument of a
/// Debug build, and rendered to images by a test.
public struct GalleryView: View {
    @State private var detailsOpen = true

    public init() {}

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
                .background(.background, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator))
        }
        .frame(width: PanelMetrics.width, alignment: .topLeading)
    }

    private var lists: [(String, [AppModel.Runner])] {
        [("All runners", GalleryData.list), ("One runner in the list", [GalleryData.list[1]]), ("No runners yet", [])]
    }

    public var body: some View {
        let scenes = GalleryData.scenes
        let rows = stride(from: 0, to: scenes.count, by: 3).map { Array(scenes[$0..<min($0 + 3, scenes.count)]) }
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top, spacing: 18) {
                ForEach(lists, id: \.0) { title, runners in
                    card(title) {
                        RunnerListContent(
                            runners: runners,
                            overall: AnswerBuilder.overall(runners.map { ($0.name, $0.answer) }),
                            now: GalleryData.now, actions: .none)
                    }
                }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 18) {
                    ForEach(row) { scene in
                        card(scene.title) {
                            RunnerPageContent(
                                runner: scene.runner, canGoBack: true, isBusy: false, detailsOpen: $detailsOpen,
                                now: GalleryData.now, formatTime: { _ in "14:43" }, actions: .none)
                        }
                    }
                }
            }
        }
        .padding(24)
        .background(.quaternary)
    }
}
#endif
