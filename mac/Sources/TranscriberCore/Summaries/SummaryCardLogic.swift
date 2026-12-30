import Foundation

public func otherKind(_ k: SummaryKind) -> SummaryKind {
    k == .notes ? .overview : .notes
}

/// Keys the Overview | Notes switch answers while it has focus.
public enum SummaryPickerKey: Sendable { case left, right, up, down, home, end }

/// The kind a key picks: with two kinds every arrow flips; Home and End pick the ends.
public func summaryKind(afterKey key: SummaryPickerKey, shown: SummaryKind) -> SummaryKind {
    switch key {
    case .left, .right, .up, .down: otherKind(shown)
    case .home: .overview
    case .end: .notes
    }
}

private func kindWord(_ k: SummaryKind) -> String { k == .notes ? "notes" : "overview" }

public func summaryRunningText(_ k: SummaryKind) -> String { k == .notes ? "Making notes…" : "Summarizing…" }
public func summaryEmptyText(_ k: SummaryKind) -> String { "No \(kindWord(k)) yet" }
public func summaryMakeLabel(_ k: SummaryKind) -> String { "Make \(kindWord(k))" }
/// The tooltip on a disabled Make, ⟳ or Retry; "" when nothing is blocking.
public func summaryWaitTitle(blockedBy: SummaryKind?) -> String {
    blockedBy.map { "Wait for the \(kindWord($0)) to finish" } ?? ""
}
public func summaryRegenTitle(blockedBy: SummaryKind?) -> String {
    blockedBy == nil ? "Summarize again" : summaryWaitTitle(blockedBy: blockedBy)
}

/// Which kind the Summary card opens on: a kind being made; else the kind the
/// user last chose on the switch, if this transcript has it; else the kind it
/// has; else the last chosen kind.
public func pickSummaryKind(summaries: Summaries, running: SummaryKind?, lastChosen: SummaryKind) -> SummaryKind {
    if let running { return running }
    if summaries[lastChosen] != nil { return lastChosen }
    let other = otherKind(lastChosen)
    return summaries[other] != nil ? other : lastChosen
}

public enum SummaryCardState: Sendable { case hidden, running, error, summary, empty }

public struct SummaryView: Equatable, Sendable {
    public var card: SummaryCardState
    public var showSummarizeButton: Bool
    public var summarizeEnabled: Bool
    public var canRegenerate: Bool
    public var canMake: Bool
    public var blockedBy: SummaryKind?
    public var showError: Bool
    public var errorText: String
}

/// What the Summary card and Summarize button show, for the kind on screen.
/// Saved summaries stay visible without a key (read-only); making new ones
/// needs a key, and a running or failed request only counts while a key is
/// saved (removing the key aborts it). A failed remake keeps the previous
/// summary on screen with an error line, so what you see matches the export.
/// Only one kind is made at a time: while one runs, `blockedBy` names it on
/// the other kind's view so its Make and ⟳ can be disabled. Each kind keeps
/// its own error message.
public func summaryView(
    hasKey: Bool, summaries: Summaries, shown: SummaryKind,
    running: SummaryKind?, errors: [SummaryKind: String]
) -> SummaryView {
    let run = hasKey ? running : nil
    func failed(_ k: SummaryKind) -> Bool { hasKey && !(errors[k] ?? "").isEmpty }
    let card: SummaryCardState
    if summaries.isEmpty && run == nil && !failed(.overview) && !failed(.notes) { card = .hidden }
    else if run == shown { card = .running }
    else if summaries[shown] != nil { card = .summary }
    else if failed(shown) { card = .error }
    else { card = .empty }
    return SummaryView(
        card: card,
        showSummarizeButton: card == .hidden,
        summarizeEnabled: hasKey,
        canRegenerate: card == .summary && hasKey,
        canMake: card == .empty && hasKey,
        blockedBy: run != nil && run != shown ? run : nil,
        showError: failed(shown),
        errorText: failed(shown) ? errors[shown] ?? "" : "")
}

/// The summary an export includes: the kind on screen, else the other kind.
public func exportSummary(_ s: Summaries, shown: SummaryKind) -> Summary? {
    s[shown] ?? s[otherKind(shown)]
}

/// Whether to start a summary on its own once a transcription is saved: only
/// when it's turned on and a key is saved, the transcript isn't blank
/// (silence), and the user hasn't loaded other media in the meantime.
public func shouldAutoSummarize(autoSummarize: Bool, hasKey: Bool, text: String, sameMedia: Bool) -> Bool {
    autoSummarize && hasKey && sameMedia && hasSpokenText(text)
}
