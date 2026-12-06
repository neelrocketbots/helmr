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
    public var revealRunnerLog: (AppModel.Runner) -> Void = { _ in }
    public var revealServiceLog: (AppModel.Runner) -> Void = { _ in }
    public var revealContainerLog: (AppModel.Runner) -> Void = { _ in }
    public var openEntry: (HistoryEntry) -> Void = { _ in }

    public init() {}
    public static var none: PanelActions { PanelActions() }
}

/// One set of measures for every piece of the panel, so insets and hairlines line up.
public enum PanelMetrics {
    public static let width: CGFloat = 320
    /// Left and right inset of all text. Hairlines run the full width.
    static let inset: CGFloat = 14
    /// The icon buttons at the top sit this far from the right edge, so their glyphs line up
    /// with the inset text below.
    static let trailingControls: CGFloat = 8
    /// Space between a status mark and the text it belongs to.
    static let markSpacing: CGFloat = 8
    /// A list row's hover highlight stops this far from the panel's edges, like a menu item's;
    /// the row's text keeps the full `inset`.
    static let highlightInset: CGFloat = 6
    /// Space between groups, which the panel separates with space rather than lines.
    static let groupSpacing: CGFloat = 14
}

/// The panel's few text styles, so each level of the hierarchy looks the same everywhere.
enum PanelType {
    /// The small grey name or back link at the top.
    static let top = Font.body.weight(.semibold)
    /// The question above an answer, and section heads such as Recent and Details.
    static let caps = Font.caption2.weight(.medium)
    /// The one-line answer.
    static let answer = Font.title2.weight(.bold)
    /// Second lines and small values.
    static let small = Font.subheadline
    /// Values from the runner itself, such as process ids and versions.
    static let mono = Font.subheadline.monospaced()
}

/// A small uppercase label: the question above an answer, or a section head.
struct CapsText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(PanelType.caps)
            .tracking(0.5)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

/// The coloured mark for an answer. A symbol rather than a plain dot, so the shape says the
/// same as the colour.
struct StatusMark: View {
    let answer: Answer
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: answer.symbolName)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(answer.tone.color)
            .accessibilityHidden(true)
    }
}

/// An icon-only button. Always has a tooltip and an accessibility label.
struct IconButton: View {
    let symbol: String
    let label: String
    var role: ButtonRole?
    var disabled = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        // Grey like its neighbours at rest; a destructive one turns red only under the pointer.
        .foregroundStyle(role == .destructive && hovering && !disabled
                         ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        .onHover { hovering = $0 }
        .disabled(disabled)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Text that opens a page on GitHub, marked by a small ↗ and saying so to assistive technology.
/// Quiet by default: the words keep the text colour and turn to the tint under the pointer, so a
/// page of links does not become a wall of blue. `prominent` keeps the tint for the one link that
/// matters most, the running job.
struct LinkText: View {
    let text: String
    var prominent = false
    /// The small mark after the words: ↗ for a page on GitHub, a folder for a file in Finder.
    var symbol = "arrow.up.right"
    var hint = "Opens on GitHub"
    var tooltip = "Open on GitHub"
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        let lit = prominent || hovering
        Button(action: action) {
            (Text(text).foregroundStyle(lit ? AnyShapeStyle(Brand.accentText) : AnyShapeStyle(.primary))
                + Text(" ")
                + Text(Image(systemName: symbol))
                .foregroundStyle(lit ? AnyShapeStyle(Brand.accentText) : AnyShapeStyle(.tertiary)))
                .lineLimit(1)
                .truncationMode(.middle)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tooltip)
        .accessibilityHint(hint)
    }
}

/// The highlight under a clickable row while the pointer is over it: rounded and inset from the
/// panel's edges like a menu item's, so the row's text keeps the panel's inset.
struct RowHighlight: ViewModifier {
    let hovering: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, PanelMetrics.inset - PanelMetrics.highlightInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .padding(.horizontal, PanelMetrics.highlightInset)
    }
}

/// A button as wide as the panel's text, for the one action an answer or a screen offers.
/// Prominent for a fix; bordered for the remove question's choices.
struct WideButton: View {
    let title: String
    var role: ButtonRole?
    var prominent = false
    let action: () -> Void

    var body: some View {
        let button = Button(role: role, action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        if prominent {
            button.prominentAction()
        } else {
            button.buttonStyle(.bordered)
        }
    }
}

/// A borderless button in the accent colour, for actions that explain rather than fix.
struct QuietButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("\(title) \(Image(systemName: "chevron.right"))")
                .fontWeight(.medium)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Brand.accentText)
        .accessibilityLabel(title)
    }
}

/// The row at the top of every screen: a name or a back link on the left, icon buttons on the right.
struct TopBar<Leading: View, Controls: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: 0) {
            leading
            Spacer(minLength: 8)
            HStack(spacing: 2) { controls }
        }
        .frame(minHeight: 26)
        .padding(.leading, PanelMetrics.inset)
        .padding(.trailing, PanelMetrics.trailingControls)
        .padding(.top, 8)
    }
}

/// The app's name, where there is nothing to go back to.
struct PanelName: View {
    var body: some View {
        Text("Helmr").font(PanelType.top).foregroundStyle(.secondary)
    }
}

/// The question, the answer in one sentence, the reason, and at most one button.
struct AnswerHeader<Extra: View>: View {
    let question: String
    let answer: Answer
    var onFix: ((FixAction) -> Void)?
    /// More about the answer under the reason, such as links to the running job.
    @ViewBuilder var extra: Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                CapsText(question)
                HStack(alignment: .center, spacing: PanelMetrics.markSpacing) {
                    StatusMark(answer: answer, size: 13)
                    Text(answer.headline)
                        .font(PanelType.answer)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let reason = answer.reason {
                    Text(Phrase.clip(reason))
                        .foregroundStyle(.secondary)
                        .lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 1)
                }
            }
            .accessibilityElement(children: .combine)
            if Extra.self != EmptyView.self {
                extra.padding(.top, 3)
            }
            if let fix = answer.fix, let onFix {
                if fix.isPrimary {
                    WideButton(title: fix.title, prominent: true) { onFix(fix) }
                        .padding(.top, 10)
                } else {
                    // A fix that only explains needs no box: it reads as a link under the reason.
                    QuietButton(title: fix.title) { onFix(fix) }
                        .padding(.top, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PanelMetrics.inset)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }
}

extension AnswerHeader where Extra == EmptyView {
    init(question: String, answer: Answer, onFix: ((FixAction) -> Void)? = nil) {
        self.init(question: question, answer: answer, onFix: onFix) { EmptyView() }
    }
}

/// One runner in the list: its mark, its name, one line about it, and a chevron.
struct RunnerRow: View {
    let runner: AppModel.Runner
    let now: Date
    let select: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            HStack(spacing: PanelMetrics.markSpacing) {
                StatusMark(answer: runner.answer)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(runner.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    Text(runner.rowSubtitle(now: now)).font(PanelType.small).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .modifier(RowHighlight(hovering: hovering))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("\(runner.name), \(runner.rowSubtitle(now: now))")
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
            TopBar {
                PanelName()
            } controls: {
                IconButton(symbol: "plus", label: "Add Runner", action: actions.add)
                IconButton(symbol: "gearshape", label: "Settings", action: actions.settings)
            }

            AnswerHeader(question: runners.count == 1 ? "Will my next job run?" : "Will my next jobs run?",
                         answer: overall)

            if runners.isEmpty {
                WideButton(title: "Add a Runner", prominent: true, action: actions.add)
                    .padding(.horizontal, PanelMetrics.inset)
                    .padding(.bottom, 14)
            }
            // The rows stand apart from the answer and from each other by space alone.
            VStack(spacing: 0) {
                ForEach(runners) { runner in
                    RunnerRow(runner: runner, now: now) { actions.select(runner.id) }
                }
            }
            .padding(.bottom, runners.isEmpty ? 0 : 8)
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
        actions.revealRunnerLog = { model.revealRunnerLog($0) }
        actions.revealServiceLog = { model.revealServiceLog($0) }
        actions.revealContainerLog = { model.revealContainerLog($0) }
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
                    HStack(alignment: .firstTextBaseline, spacing: PanelMetrics.markSpacing) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(Phrase.clip(error)).font(PanelType.small).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        IconButton(symbol: "xmark", label: "Dismiss") { model.actionError = nil }
                    }
                    .padding(.leading, PanelMetrics.inset)
                    .padding(.trailing, PanelMetrics.trailingControls)
                    .padding(.vertical, 6)
                }
            }
            .frame(width: PanelMetrics.width)
        }
    }
}
