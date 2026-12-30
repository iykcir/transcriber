import Foundation

// Pure decisions behind the main window's views, so they can be tested.

/// Which transcript toolbar buttons show. Translate (Task 22) has no slot here yet.
public struct ToolbarButtons: Equatable, Sendable {
    public var showSummarize: Bool
    public var summarizeEnabled: Bool
    public var summarizeHelp: String
    public var copyEnabled: Bool
    public var exportEnabled: Bool
}

public let summarizeNeedsKeyHelp = "Add your Anthropic API key in Settings to summarize"

public func toolbarButtons(state: AppState, summary: SummaryView) -> ToolbarButtons {
    let commands = CommandAvailability(state: state, settingsOpen: false)
    return ToolbarButtons(
        showSummarize: summary.showSummarizeButton,
        summarizeEnabled: summary.summarizeEnabled,
        summarizeHelp: summary.summarizeEnabled ? "Summarize this transcript" : summarizeNeedsKeyHelp,
        copyEnabled: commands.copy,
        exportEnabled: commands.export)
}

/// A recent entry shows a link icon for http(s) sources, else a file icon.
public func isLinkSource(_ source: String) -> Bool {
    let lower = source.lowercased()
    return lower.hasPrefix("http://") || lower.hasPrefix("https://")
}

/// "5 min ago · 1,204 words": the recent row's meta line.
public func recentMeta(_ item: HistorySummary, now: Date = .now) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(item.createdAt) / 1000)
    return [relativeTime(date, now: now), statsLabel(words: item.words)].filter { !$0.isEmpty }.joined(separator: " · ")
}

/// The footer under the transcript. Passes only finite durations to `statsLabel`.
public func transcriptStats(_ text: String, duration: Double?) -> String {
    let d = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
    return statsLabel(words: countWords(text), durationSec: d)
}

/// The spelling-hints explanation, shown while the field has focus and text (src/index.html:1230).
public let spellingHintsHelp = "Optional: names or terms to spell exactly, separated by commas — e.g. Okonkwo, Kubernetes, MBS"
