import HelmrCore
import SwiftUI

/// One runner: the answer, links to its job, its history, and details on request.
public struct RunnerPageContent: View {
    let runner: AppModel.Runner
    let canGoBack: Bool
    let isBusy: Bool
    @Binding var detailsOpen: Bool
    let now: Date
    let formatTime: (Date) -> String
    let actions: PanelActions

    @State private var confirmingRemove = false
    /// The user closed Details while the runner is bad. Forgotten when it stops being bad, and
    /// never stored: the saved preference only follows the toggle outside that case.
    @State private var closedWhileBad = false

    public init(runner: AppModel.Runner, canGoBack: Bool, isBusy: Bool, detailsOpen: Binding<Bool>, now: Date,
                formatTime: @escaping (Date) -> String, actions: PanelActions) {
        self.runner = runner
        self.canGoBack = canGoBack
        self.isBusy = isBusy
        _detailsOpen = detailsOpen
        self.now = now
        self.formatTime = formatTime
        self.actions = actions
    }

    private var isPaused: Bool { runner.status.state == .stopped }
    /// Details open by themselves when something is wrong.
    private var isBad: Bool { runner.answer.tone == .bad }
    private var showsDetails: Bool { isBad ? !closedWhileBad : detailsOpen }

    /// The width of the label column in Recent and Details, so their values start in one line.
    private static let labelColumn: CGFloat = 92

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
            if confirmingRemove {
                removeConfirmation
            } else {
                AnswerHeader(question: "\(runner.name) · will my next job run?", answer: runner.answer,
                             onFix: { fix in actions.fix(fix, runner.id) }) {
                    if runner.status.state.isBusy { jobLine }
                }
                // The one line on the page: it closes the answer. Everything below is set apart by
                // space and its small heads.
                Divider().padding(.horizontal, PanelMetrics.inset)
                VStack(spacing: 4) {
                    row("Repository") {
                        LinkText(text: "\(runner.status.config.owner)/\(runner.status.config.repo)") {
                            actions.openRepository(runner)
                        }
                    }
                    row("Runner") {
                        LinkText(text: runner.status.config.runnerName) { actions.openRunnerSettings(runner) }
                    }
                }
                .padding(.top, 10)
                if !runner.history.isEmpty { recent }
                details
            }
        }
        .frame(width: PanelMetrics.width)
        .onChange(of: runner.answer.tone) { _, tone in
            if tone != .bad { closedWhileBad = false }
        }
    }

    // MARK: Pieces

    private var topRow: some View {
        TopBar {
            if canGoBack {
                Button(action: actions.back) {
                    Label {
                        Text("All runners")
                    } icon: {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                    }
                    .labelStyle(BackLabelStyle())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
            } else {
                PanelName()
            }
        } controls: {
            if !canGoBack {
                // No list to go back to, so its two controls live here.
                IconButton(symbol: "plus", label: "Add Runner", action: actions.add)
                IconButton(symbol: "gearshape", label: "Settings", action: actions.settings)
            }
            // The remove question is modal: answer it before pausing or removing again.
            IconButton(symbol: isPaused ? "play.fill" : "pause.fill",
                       label: isPaused ? "Resume Runner" : "Pause Runner", disabled: isBusy || confirmingRemove) {
                isPaused ? actions.resume(runner.id) : actions.pause(runner.id)
            }
            IconButton(symbol: "trash", label: "Remove Runner", role: .destructive,
                       disabled: isBusy || confirmingRemove) {
                confirmingRemove = true
            }
        }
    }

    private var removeConfirmation: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Remove this runner?").font(PanelType.answer)
            Text("Helmr stops \(runner.name)’s runner and removes its registration from GitHub. Jobs that ask for it will wait until another runner takes them.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            VStack(spacing: 8) {
                WideButton(title: "Remove and Delete Folder", role: .destructive) {
                    confirmingRemove = false
                    actions.remove(runner.id, true)
                }
                WideButton(title: "Remove, Keep Folder") {
                    confirmingRemove = false
                    actions.remove(runner.id, false)
                }
                Button("Cancel", role: .cancel) { confirmingRemove = false }
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .padding(.top, 2)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, PanelMetrics.inset)
        .padding(.top, 6)
        .padding(.bottom, PanelMetrics.inset)
    }

    private var jobLine: some View {
        HStack(spacing: 4) {
            if let job = runner.status.job {
                LinkText(text: job.name) { actions.openJob(runner) }
            }
            if let startedAt = runner.status.jobStartedAt {
                Text("· \(Phrase.running(since: startedAt, now: now))").foregroundStyle(.secondary)
            }
            if let job = runner.status.job {
                Text("·").foregroundStyle(.secondary)
                LinkText(text: "run #\(job.runNumber)") { actions.openJob(runner) }
            }
            Spacer(minLength: 0)
        }
    }

    private func row(_ label: String, @ViewBuilder value: () -> some View) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            value()
        }
        .padding(.horizontal, PanelMetrics.inset)
    }

    /// A small uppercase head after a gap, with an optional control on the right.
    private func sectionHead(_ title: String, @ViewBuilder trailing: () -> some View = { EmptyView() })
        -> some View {
        HStack {
            CapsText(title)
            Spacer()
            trailing()
        }
        .padding(.horizontal, PanelMetrics.inset)
        .padding(.top, PanelMetrics.groupSpacing + 4)
        .padding(.bottom, 5)
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHead("Recent")
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(runner.history.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(when(entry.date)).foregroundStyle(.secondary).monospacedDigit()
                            .frame(width: 58, alignment: .leading)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: symbol(for: entry.kind)).font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(accessibilityWord(for: entry.kind))
                            if entry.url != nil {
                                LinkText(text: entry.text) { actions.openEntry(entry) }
                            } else {
                                Text(entry.text).lineLimit(2)
                            }
                            Spacer(minLength: 0)
                            if let duration = entry.duration {
                                Text(Phrase.duration(duration)).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    }
                }
            }
            .font(.callout)
            .padding(.horizontal, PanelMetrics.inset)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if isBad { closedWhileBad.toggle() } else { detailsOpen.toggle() }
            } label: {
                sectionHead("Details") {
                    HStack(spacing: 3) {
                        CapsText(showsDetails ? "Hide" : "Show")
                        Image(systemName: showsDetails ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 9)
                    }
                    .accessibilityHidden(true)
                }
                .padding(.bottom, showsDetails ? 0 : 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsDetails ? "Hide details" : "Show details")

            if showsDetails {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 0, verticalSpacing: 4) {
                    ForEach(DetailRows.rows(for: runner.status, now: now, formatTime: formatTime)) { item in
                        GridRow {
                            Text(item.label).foregroundStyle(.secondary)
                                .frame(width: Self.labelColumn, alignment: .leading)
                            Text(item.value).font(PanelType.mono).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    GridRow {
                        Text("Logs").foregroundStyle(.secondary)
                            .frame(width: Self.labelColumn, alignment: .leading)
                        HStack(spacing: 4) {
                            Button("Runner log") { actions.revealRunnerLog(runner) }
                                .accessibilityHint("Shows in Finder")
                            Text("·").foregroundStyle(.secondary).accessibilityHidden(true)
                            Button("Service log") { actions.revealServiceLog(runner) }
                                .accessibilityHint("Shows in Finder")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                    }
                }
                .font(PanelType.small)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PanelMetrics.inset)
                .padding(.top, 2)
                .padding(.bottom, 14)
            }
        }
    }

    // MARK: Words

    /// Today's entries show the time; older ones show the day.
    private func when(_ date: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: now)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.day().month(.abbreviated))
    }

    private func symbol(for kind: HistoryEntry.Kind) -> String {
        switch kind {
        case .jobSucceeded: "checkmark"
        case .jobFailed: "xmark"
        case .repaired: "wrench.and.screwdriver"
        case .problem: "exclamationmark.triangle"
        }
    }

    private func accessibilityWord(for kind: HistoryEntry.Kind) -> String {
        switch kind {
        case .jobSucceeded: "Succeeded"
        case .jobFailed: "Failed"
        case .repaired: "Repaired"
        case .problem: "Problem"
        }
    }
}

/// "‹ All runners": a small chevron close to its words.
private struct BackLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
        .font(PanelType.top.weight(.regular))
    }
}
