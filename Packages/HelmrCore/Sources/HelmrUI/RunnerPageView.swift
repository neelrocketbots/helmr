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
    /// While a job runs, the answer's reason is that job's name. The link to the job says it
    /// already, so the reason gives way to the link rather than repeat it.
    private var showsJobLink: Bool { runner.status.state.isBusy && runner.status.job != nil }
    private var shownAnswer: Answer {
        var answer = runner.answer
        if showsJobLink { answer.reason = nil }
        return answer
    }

    /// The width of the label column in Recent and Details, so their values start in one line.
    private static let labelColumn: CGFloat = 92

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
            if confirmingRemove {
                removeConfirmation
            } else {
                AnswerHeader(question: "\(runner.name) · will my next job run?", answer: shownAnswer,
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
                    if let isolated = runner.status.config.isolated {
                        row("Runs in") { Text("Isolated · \(isolated.engine.displayName)") }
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
                .foregroundStyle(Brand.accentText)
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
                    .foregroundStyle(Brand.accentText)
                    .keyboardShortcut(.cancelAction)
                    .padding(.top, 2)
            }
            .padding(.top, 12)
        }
        .padding(.horizontal, PanelMetrics.inset)
        .padding(.top, 6)
        .padding(.bottom, PanelMetrics.inset)
    }

    /// The running job, once: its name links to it on GitHub, then how long it has run and the
    /// run's number in plain text (they open the same page, so one link is enough).
    @ViewBuilder private var jobLine: some View {
        let running = runner.status.jobStartedAt.map { Phrase.running(since: $0, now: now) }
        if let job = runner.status.job {
            HStack(spacing: 4) {
                LinkText(text: job.name, prominent: true) { actions.openJob(runner) }
                    .layoutPriority(1)
                Text(([running].compactMap { $0 } + ["run #\(job.runNumber)"]).map { "· \($0)" }
                    .joined(separator: " "))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 0)
            }
        } else if let running {
            Text("Running for \(running)").foregroundStyle(.secondary)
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
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(runner.history.enumerated()), id: \.offset) { _, entry in
                    HistoryRow(entry: entry, when: when(entry.date)) { actions.openEntry(entry) }
                }
            }
            .font(.callout)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if isBad { closedWhileBad.toggle() } else { detailsOpen.toggle() }
            } label: {
                sectionHead("Details") {
                    // A disclosure chevron says open or closed without a second caps word.
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(showsDetails ? 90 : 0))
                        .frame(width: 12, height: 12)
                        .accessibilityHidden(true)
                }
                .padding(.bottom, showsDetails ? 0 : 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(showsDetails ? "Hide details" : "Show details")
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
                        HStack(spacing: 12) {
                            ForEach(LogLink.links(for: runner.status.config)) { link in
                                LinkText(text: link.title, symbol: "folder", hint: "Shows in Finder",
                                         tooltip: "Show in Finder") {
                                    switch link {
                                    case .runner: actions.revealRunnerLog(runner)
                                    case .service: actions.revealServiceLog(runner)
                                    case .container: actions.revealContainerLog(runner)
                                    }
                                }
                            }
                        }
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

/// One line of a runner's history: when, how it ended, what, and how long. The symbol says how a
/// job ended, so its name is shown without "succeeded" or "failed". A row with a page on GitHub is
/// one button that highlights under the pointer, rather than another blue link.
private struct HistoryRow: View {
    let entry: HistoryEntry
    let when: String
    let open: () -> Void

    @State private var hovering = false

    var body: some View {
        if entry.url != nil {
            Button(action: open) { line }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Open on GitHub")
                .accessibilityHint("Opens on GitHub")
        } else {
            line
        }
    }

    private var outcome: (name: String, result: String)? { entry.jobOutcome }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(when).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: 58, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                    .accessibilityLabel(accessibilityWord)
                Text(outcome?.name ?? entry.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // Words only for an ending the symbol cannot say, such as "canceled".
                if let result = outcome?.result, !["succeeded", "failed"].contains(result) {
                    Text(result).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                Spacer(minLength: 6)
                if hovering {
                    Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(Brand.accentText)
                        .accessibilityHidden(true)
                }
                if let duration = entry.duration {
                    Text(Phrase.duration(duration)).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize()
                }
            }
        }
        .padding(.vertical, 2)
        .modifier(RowHighlight(hovering: hovering))
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch entry.kind {
        case .jobSucceeded: "checkmark"
        case .jobFailed: outcome?.result == "failed" || outcome == nil ? "xmark" : "minus"
        case .repaired: "wrench.and.screwdriver"
        case .problem: "exclamationmark.triangle"
        }
    }

    private var accessibilityWord: String {
        if let result = outcome?.result { return result.prefix(1).uppercased() + result.dropFirst() }
        return switch entry.kind {
        case .jobSucceeded: "Succeeded"
        case .jobFailed: "Failed"
        case .repaired: "Repaired"
        case .problem: "Problem"
        }
    }
}

/// The Logs links of a runner's Details: an isolated runner has a container log, no `_diag` folder.
enum LogLink: String, Identifiable {
    case runner, service, container
    var id: String { rawValue }
    var title: String {
        switch self {
        case .runner: "Runner log"
        case .service: "Service log"
        case .container: "Container log"
        }
    }
    static func links(for config: RunnerConfig) -> [LogLink] {
        config.isolated == nil ? [.runner, .service] : [.container]
    }
}
