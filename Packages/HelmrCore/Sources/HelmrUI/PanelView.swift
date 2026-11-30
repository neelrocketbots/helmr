import HelmrCore
import SwiftUI

/// Everything the panel's views can ask for. A value of closures, so the gallery can pass none.
public struct PanelActions {
    public var add: () -> Void = {}
    public var settings: () -> Void = {}
    public var back: () -> Void = {}
    public var select: (String) -> Void = { _ in }
    public var pause: (String) -> Void = { _ in }
    public var resume: (String) -> Void = { _ in }
    public var remove: (_ id: String, _ deleteFolder: Bool) -> Void = { _, _ in }
    public var fix: (FixAction, String) -> Void = { _, _ in }
    public var openJob: (AppModel.Runner) -> Void = { _ in }
    public var openRepository: (AppModel.Runner) -> Void = { _ in }
    public var openRunnerSettings: (AppModel.Runner) -> Void = { _ in }
    public var revealLogs: (AppModel.Runner) -> Void = { _ in }
    public var revealRunnerLog: (AppModel.Runner) -> Void = { _ in }
    public var revealServiceLog: (AppModel.Runner) -> Void = { _ in }
    public var openEntry: (HistoryEntry) -> Void = { _ in }

    public init() {}
    public static var none: PanelActions { PanelActions() }
}

public enum PanelMetrics {
    public static let width: CGFloat = 320
    static let inset: CGFloat = 14
}

/// An icon-only button. Always has a tooltip and an accessibility label.
struct IconButton: View {
    let symbol: String
    let label: String
    var role: ButtonRole?
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Text that opens a page on GitHub. Looks like a link and says so to assistive technology.
struct LinkText: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(text) \(Image(systemName: "arrow.up.right"))")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .accessibilityHint("Opens on GitHub")
    }
}

/// The question, the answer in one sentence, the reason, and at most one button.
struct AnswerHeader: View {
    let question: String
    let answer: Answer
    var onFix: ((FixAction) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(question.uppercased())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: answer.symbolName)
                        .foregroundStyle(answer.tone.color)
                        .accessibilityHidden(true)
                    Text(answer.headline)
                        .font(.title3.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let reason = answer.reason {
                    Text(Phrase.clip(reason))
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            if let fix = answer.fix, let onFix {
                fixButton(fix, onFix)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PanelMetrics.inset)
        .padding(.vertical, 10)
    }

    @ViewBuilder private func fixButton(_ fix: FixAction, _ onFix: @escaping (FixAction) -> Void) -> some View {
        if fix.isPrimary {
            Button(fix.title) { onFix(fix) }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
        } else {
            Button(fix.title) { onFix(fix) }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
        }
    }
}

/// All runners: one overall answer, then a row for each.
public struct RunnerListContent: View {
    let runners: [AppModel.Runner]
    let overall: Answer
    let now: Date
    let actions: PanelActions

    public init(runners: [AppModel.Runner], overall: Answer, now: Date, actions: PanelActions) {
        self.runners = runners
        self.overall = overall
        self.now = now
        self.actions = actions
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Helmr").font(.headline).foregroundStyle(.secondary)
                Spacer()
                IconButton(symbol: "plus", label: "Add Runner", action: actions.add)
                IconButton(symbol: "gearshape", label: "Settings", action: actions.settings)
            }
            .padding(.leading, PanelMetrics.inset)
            .padding(.trailing, 8)
            .padding(.top, 8)

            AnswerHeader(question: runners.count == 1 ? "Will my next job run?" : "Will my next jobs run?",
                         answer: overall)

            if runners.isEmpty {
                Button("Add a Runner", action: actions.add)
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, PanelMetrics.inset)
                    .padding(.bottom, 12)
            }
            ForEach(runners) { runner in
                Divider()
                Button {
                    actions.select(runner.id)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: runner.answer.symbolName)
                            .foregroundStyle(runner.answer.tone.color)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(runner.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                            Text(runner.rowSubtitle(now: now)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, PanelMetrics.inset)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(runner.name), \(runner.rowSubtitle(now: now))")
            }
            if !runners.isEmpty { Spacer().frame(height: 6) }
        }
        .frame(width: PanelMetrics.width)
    }
}

/// The panel: the list, or one runner. Built when the popover opens.
public struct PanelView: View {
    @Bindable var model: AppModel
    let onAdd: () -> Void
    let onSettings: () -> Void

    public init(model: AppModel, onAdd: @escaping () -> Void, onSettings: @escaping () -> Void) {
        self.model = model
        self.onAdd = onAdd
        self.onSettings = onSettings
    }

    private var actions: PanelActions {
        var actions = PanelActions()
        actions.add = onAdd
        actions.settings = onSettings
        actions.back = { model.selectedID = nil }
        actions.select = { model.selectedID = $0 }
        actions.pause = { id in Task { await model.pause(id) } }
        actions.resume = { id in Task { await model.resume(id) } }
        actions.remove = { id, deleteFolder in Task { await model.remove(id, deleteFolder: deleteFolder) } }
        actions.fix = { fix, id in Task { await model.perform(fix, for: id) } }
        actions.openJob = { model.openJob($0) }
        actions.openRepository = { model.openRepository($0) }
        actions.openRunnerSettings = { model.openRunnerSettings($0) }
        actions.revealLogs = { model.revealLogs($0) }
        actions.revealRunnerLog = { model.revealRunnerLog($0) }
        actions.revealServiceLog = { model.revealServiceLog($0) }
        actions.openEntry = { model.open($0) }
        return actions
    }

    public var body: some View {
        // The time is read once per draw; a TimelineView keeps running times fresh while open.
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            VStack(spacing: 0) {
                if let runner = model.shownRunner {
                    RunnerPageContent(
                        runner: runner, canGoBack: model.canGoBack, isBusy: model.busyActions.contains(runner.id),
                        detailsOpen: $model.detailsOpen, now: timeline.date,
                        formatTime: { $0.formatted(date: .omitted, time: .shortened) }, actions: actions)
                    // Its own identity per runner, so the page's local state never carries over.
                    .id(runner.id)
                } else {
                    RunnerListContent(runners: model.runners, overall: model.overall, now: timeline.date,
                                      actions: actions)
                }
                if let error = model.actionError {
                    Divider()
                    HStack(alignment: .firstTextBaseline) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(Phrase.clip(error)).font(.caption).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        IconButton(symbol: "xmark", label: "Dismiss") { model.actionError = nil }
                    }
                    .padding(.horizontal, PanelMetrics.inset)
                    .padding(.vertical, 6)
                }
            }
            .frame(width: PanelMetrics.width)
        }
    }
}
