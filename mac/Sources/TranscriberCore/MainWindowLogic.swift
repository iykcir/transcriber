import Foundation

// Pure decisions behind the main window's views, so they can be tested.

/// Which transcript toolbar buttons show, and whether they can be pressed.
public struct ToolbarButtons: Equatable, Sendable {
    public var showTranslate: Bool
    public var translateEnabled: Bool
    public var translateLabel: String
    public var showSummarize: Bool
    public var summarizeEnabled: Bool
    public var summarizeHelp: String
    public var copyEnabled: Bool
    public var exportEnabled: Bool
}

public let summarizeNeedsKeyHelp = "Add your Anthropic API key in Settings to summarize"

/// Translate shows for a finished transcript that may not be English, until it's translated.
/// One job runs at a time: Translate waits for a summary, Summarize for a translation.
public func toolbarButtons(state: AppState, summary: SummaryView, settings: Settings,
                           translating: Bool = false, translated: Bool = false,
                           summarizing: Bool = false) -> ToolbarButtons {
    let commands = CommandAvailability(state: state, settingsOpen: false)
    return ToolbarButtons(
        showTranslate: state == .transcribed && offersTranslation(settings: settings) && !translated,
        translateEnabled: !translating && !summarizing,
        translateLabel: translating ? translatingButtonLabel : translateButtonLabel,
        showSummarize: summary.showSummarizeButton,
        summarizeEnabled: summary.summarizeEnabled && !translating,
        summarizeHelp: summary.summarizeEnabled ? "" : summarizeNeedsKeyHelp,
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

/// The footer under the transcript: the audio length is what was transcribed (the trim
/// selection), and unknown without a waveform. Only finite, positive lengths are passed on.
public func transcriptStats(_ text: String, duration: Double?, start: Double? = nil, end: Double? = nil) -> String {
    var length = 0.0
    if let duration {
        let l = (end ?? duration) - (start ?? 0)
        if l.isFinite && l > 0 { length = l }
    }
    return statsLabel(words: countWords(text), durationSec: length)
}

/// The spelling-hints explanation, shown while the field has focus and text (src/index.html:1230).
public let spellingHintsHelp = "Optional: names or terms to spell exactly, separated by commas — e.g. Okonkwo, Kubernetes, MBS"

/// The file a drop carries: the first file URL. Links (http, https) are not files.
public func droppedFileURL(from urls: [URL]) -> URL? {
    urls.first(where: \.isFileURL)
}
