import SwiftUI
import TranscriberCore

/// The Summary card above the transcript, a pure function of `model.summaryCard` and the saved
/// summaries. Port of `renderSummary` and the card's CSS in the Electron app.
struct SummaryCard: View {
    let model: AppModel
    /// The height of the column the card sits in; the card takes at most 40% of it.
    let columnHeight: CGFloat

    var body: some View {
        SummaryCardContent(
            view: model.summaryCard, summary: model.summaries[model.summaryShown],
            shown: model.summaryShown, collapsed: model.summaryCollapsed,
            maxHeight: summaryCardMaxHeight(column: columnHeight),
            actions: SummaryCardActions(
                toggleCollapsed: { model.toggleSummaryCollapsed() },
                choose: { model.chooseSummaryKind($0) },
                make: { kind in Task { await model.summarize(kind) } },
                cancel: { model.cancelSummary() }))
    }
}

struct SummaryCardActions {
    var toggleCollapsed: @MainActor @Sendable () -> Void = {}
    var choose: @MainActor @Sendable (SummaryKind) -> Void = { _ in }
    var make: @MainActor @Sendable (SummaryKind) -> Void = { _ in }
    var cancel: @MainActor @Sendable () -> Void = {}
}

struct SummaryCardContent: View {
    let view: SummaryView
    let summary: Summary?
    let shown: SummaryKind
    let collapsed: Bool
    /// The cap for the whole card, header included; the body scrolls beneath it.
    var maxHeight: CGFloat = .infinity
    var actions = SummaryCardActions()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bodyHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0

    var body: some View {
        if view.card != .hidden {
            VStack(alignment: .leading, spacing: 6) {
                header
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                if !collapsed { cardBody }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)))
            .frame(maxWidth: readingWidth)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Summary")
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button(action: actions.toggleCollapsed) {
                HStack(spacing: 4) {
                    Text("Summary").font(.system(size: 12, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: collapsed)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Summary")
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            .accessibilityHint(collapsed ? "Expands the summary" : "Collapses the summary")
            KindPicker(shown: shown, choose: actions.choose).padding(.leading, 8)
            Spacer(minLength: 0)
            if view.canRegenerate {
                Button { actions.make(shown) } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.borderless)
                    .disabled(view.blockedBy != nil)
                    .tooltip(summaryRegenTitle(blockedBy: view.blockedBy))
                    .accessibilityLabel("Summarize again")
            }
        }
    }

    /// One scroll view whatever the height, so crossing the cap never swaps the view tree (which
    /// would reset the scroll position and the text selection). It is as tall as its content, and
    /// the card's cap squeezes it when that doesn't fit.
    private var cardBody: some View {
        ScrollView {
            content
                .font(.system(size: 13))
                .lineSpacing(4) // line-height 1.5
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bodyHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: 0, maxHeight: min(bodyHeight > 0 ? bodyHeight : .infinity, bodyCap))
    }

    /// The card is as tall as its content, up to `maxHeight`; only the body scrolls, so the cap
    /// is what's left after the header, the spacing and the padding. (A max-height frame on the
    /// whole card stretched it to the cap and centred short summaries in empty space.)
    private var bodyCap: CGFloat {
        guard maxHeight.isFinite else { return .infinity }
        return max(40, maxHeight - headerHeight - 6 - 20)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch view.card {
            case .summary:
                if let summary { summaryContent(summary) }
                if view.showError { statusLine }
            case .running, .error:
                statusLine
            case .empty:
                HStack(spacing: 6) {
                    Text(summaryEmptyText(shown)).foregroundStyle(.secondary)
                    if view.canMake {
                        linkButton(summaryMakeLabel(shown)) { actions.make(shown) }
                            .disabled(view.blockedBy != nil)
                            .tooltip(summaryWaitTitle(blockedBy: view.blockedBy))
                    }
                }
            case .hidden:
                EmptyView()
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder private func summaryContent(_ s: Summary) -> some View {
        Text(s.overview).fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(s.topics.enumerated()), id: \.offset) { _, topic in
                TopicRow(topic: topic)
            }
        }
    }

    /// The running line (with Cancel) or the error line (with Retry).
    @ViewBuilder private var statusLine: some View {
        let isRunning = view.card == .running
        HStack(spacing: 6) {
            if isRunning {
                Text(summaryRunningText(shown)).foregroundStyle(.secondary)
                linkButton("Cancel") { actions.cancel() }
            } else {
                Text(view.errorText).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                linkButton("Retry") { actions.make(shown) }
                    .disabled(view.blockedBy != nil)
                    .tooltip(summaryWaitTitle(blockedBy: view.blockedBy))
            }
        }
    }

    private func linkButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).foregroundStyle(.tint)
    }
}

/// `• 4:05 Title`, its points nested under it.
private struct TopicRow: View {
    let topic: SummaryTopic

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                let time = formatTopicTime(topic.startSec)
                (time.isEmpty ? Text("") : Text(time + "  ").monospacedDigit().foregroundStyle(.secondary))
                    + Text(topic.title)
            }
            if let points = topic.points, !points.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("–")
                            Text(point)
                        }
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.leading, 22)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The Overview | Notes switch: a native segmented control, so it is one radio group with one
/// Tab stop and the arrow keys move it while it has focus (never the transcript's caret).
private struct KindPicker: View {
    let shown: SummaryKind
    let choose: @MainActor @Sendable (SummaryKind) -> Void

    var body: some View {
        Picker("Summary kind", selection: Binding(get: { shown }, set: choose)) {
            Text("Overview").tag(SummaryKind.overview)
            Text("Notes").tag(SummaryKind.notes)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }
}

private extension View {
    /// `.help` on the enclosing container: SwiftUI doesn't reliably show it on a disabled Button.
    @ViewBuilder func tooltip(_ text: String) -> some View {
        if text.isEmpty { self } else { HStack(spacing: 0) { self }.contentShape(Rectangle()).help(text) }
    }
}
