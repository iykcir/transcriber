import Foundation

// Pure UI decisions shared by the SwiftUI views and AppModel. Port of
// src/ui-logic.js; `CommandAvailability` replaces `shortcutAction`.

public enum AppState: Sendable { case empty, recording, resolving, loaded, transcribing, transcribed }

public enum ProgressPhase: Sendable { case download, transcribe }

public func progressText(_ phase: ProgressPhase, _ pct: Int, isStream: Bool) -> String {
    if phase == .download { return "Downloading model… \(pct)%" }
    if pct < 5 { return isStream ? "Fetching audio…" : "Preparing audio…" }
    return "Transcribing… \(pct)%"
}

/// Short label for when a saved transcript was made: "Just now", "5 min ago",
/// "3 hr ago" (today), "Yesterday", "Oct 3", or "Dec 30, 2025" (other years).
public func relativeTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let mins = Int((now.timeIntervalSince(date) / 60).rounded(.down))
    let sameDay = calendar.isDate(date, inSameDayAs: now)
    if sameDay && mins < 1 { return "Just now" }
    if sameDay && mins < 60 { return "\(mins) min ago" }
    if sameDay { return "\(mins / 60) hr ago" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
       calendar.isDate(date, inSameDayAs: yesterday) {
        return "Yesterday"
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    formatter.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "MMMdy")
    return formatter.string(from: date)
}

/// A new file may be loaded unless recording or transcribing. Dropping one
/// while an episode link is still resolving replaces it, as in Electron.
public func canLoadMedia(_ s: AppState) -> Bool {
    s != .recording && s != .transcribing
}

nonisolated(unsafe) private let bracketedRE: Regex<Substring> = /\[[^\]]*\]|\([^)]*\)/
nonisolated(unsafe) private let letterOrDigitRE: Regex<Substring> = /[\p{L}\p{N}]/

/// Whether a transcript has any spoken words. Whisper writes silence as
/// markers ("[00:00:00.000 --> 00:00:10.000] [BLANK_AUDIO]"), so timestamps and
/// bracketed or parenthesised tags don't count.
public func hasSpokenText(_ text: String) -> Bool {
    text.replacing(bracketedRE, with: " ").firstMatch(of: letterOrDigitRE) != nil
}

/// A topic's start time as M:SS, or H:MM:SS from an hour up; "" when unknown. A time that can't
/// be one (NaN, infinite, negative, absurdly large) counts as unknown: summaries come from
/// history.json, and `Int(_:)` traps on those.
public func formatTopicTime(_ sec: Double?) -> String {
    guard let sec, sec.isFinite, sec >= 0, sec < 1e12 else { return "" }
    return clock(Int(sec.rounded(.down)))
}

private func clock(_ total: Int) -> String {
    let h = total / 3600, m = total % 3600 / 60, s = total % 60
    let ss = s < 10 ? "0\(s)" : "\(s)"
    if h > 0 { return "\(h):\(m < 10 ? "0\(m)" : "\(m)"):\(ss)" }
    return "\(m):\(ss)"
}

/// "1 word", "1,204 words", with the audio length when known: "1,204 words · 12:05".
public func statsLabel(words: Int, durationSec: Double = 0) -> String {
    if words == 0 { return "" }
    let formatter = NumberFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.numberStyle = .decimal
    let count = formatter.string(from: NSNumber(value: words)) ?? "\(words)"
    let w = "\(count) \(words == 1 ? "word" : "words")"
    if durationSec < 1 { return w }
    return "\(w) · \(clock(Int(durationSec.rounded())))"
}

/// Which menu commands are enabled; all are off while Settings is open.
public struct CommandAvailability: Equatable {
    public let transcribe: Bool
    public let export: Bool
    public let copy: Bool

    public init(state: AppState, settingsOpen: Bool) {
        transcribe = !settingsOpen && state == .loaded
        export = !settingsOpen && state == .transcribed
        copy = export
    }
}
