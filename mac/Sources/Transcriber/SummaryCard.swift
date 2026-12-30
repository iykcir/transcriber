import SwiftUI
import TranscriberCore

/// The Summary card above the transcript, a pure function of `model.summaryCard` and the saved
/// summaries. Port of `renderSummary` and the card's CSS in the Electron app.
struct SummaryCard: View {
    let model: AppModel

    var body: some View {
        SummaryCardContent(
            view: model.summaryCard, summary: model.summaries[model.summaryShown],
            shown: model.summaryShown, collapsed: model.summaryCollapsed,
            actions: SummaryCardActions(
                toggleCollapsed: { model.toggleSummaryCollapsed() },
                choose: { model.chooseSummaryKind($0) },
                make: { kind in Task { await model.summarize(kind) } },
                cancel: { model.cancelSummary() }))
    }
}

struct SummaryCardActions {
    var toggleCollapsed: () -> Void = {}
    var choose: (SummaryKind) -> Void = { _ in }
    var make: (SummaryKind) -> Void = { _ in }
    var cancel: () -> Void = {}
}

/// Electron caps the card at 40% of the window and scrolls it as a whole, header kept in reach.
/// Here the header stays outside the scroll view and the body scrolls under this cap.
private let bodyMaxHeight: CGFloat = 260

struct SummaryCardContent: View {
    let view: SummaryView
    let summary: Summary?
    let shown: SummaryKind
    let collapsed: Bool
    var actions = SummaryCardActions()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if view.card != .hidden {
            VStack(alignment: .leading, spacing: 6) {
                header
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
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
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
                Button { actions.make(shown) } label: { Text("⟳").font(.system(size: 18)) }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 6)
                    .disabled(view.blockedBy != nil)
                    .help(summaryRegenTitle(blockedBy: view.blockedBy))
                    .accessibilityLabel("Summarize again")
            }
        }
    }

    /// Short content sits as is; content taller than the cap scrolls under the header.
    private var cardBody: some View {
        ViewThatFits(in: .vertical) {
            styledContent
            ScrollView { styledContent }.scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: bodyMaxHeight)
    }

    private var styledContent: some View {
        content
            .font(.system(size: 13))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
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
                            .help(summaryWaitTitle(blockedBy: view.blockedBy))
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
                    .help(summaryWaitTitle(blockedBy: view.blockedBy))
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

/// The Overview | Notes switch. One Tab stop; ←/→/↑/↓ flip and Home/End pick the ends, handled
/// only while the switch itself has focus, so they never reach the transcript editor's caret.
private struct KindPicker: View {
    let shown: SummaryKind
    let choose: (SummaryKind) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            segment("Overview", .overview)
            segment("Notes", .notes)
        }
        .padding(2)
        .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        .focusable()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end]) { press in
            guard focused else { return .ignored }
            let key: SummaryPickerKey = switch press.key {
            case .leftArrow: .left
            case .rightArrow: .right
            case .upArrow: .up
            case .downArrow: .down
            case .home: .home
            default: .end
            }
            choose(summaryKind(afterKey: key, shown: shown))
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Summary kind")
    }

    private func segment(_ title: String, _ kind: SummaryKind) -> some View {
        let selected = shown == kind
        return Button { choose(kind) } label: {
            Text(title).font(.system(size: 11))
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, 8).padding(.vertical, 1)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 5).fill(.background)
                            .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
