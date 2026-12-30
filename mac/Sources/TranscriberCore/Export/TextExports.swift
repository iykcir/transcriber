import Foundation
import UniformTypeIdentifiers

/// The export menu's formats, in menu order.
public enum ExportFormat: String, CaseIterable, Sendable {
    case txt, md, docx, srt, pdf

    public var ext: String { rawValue }

    public var menuTitle: String {
        switch self {
        case .txt: "Plain text"
        case .md: "Markdown"
        case .docx: "Word"
        case .srt: "Subtitles"
        case .pdf: "PDF"
        }
    }

    public var saveTitle: String {
        switch self {
        case .txt: "Text"
        case .md: "Markdown"
        case .docx: "Word Document"
        case .srt: "Subtitles"
        case .pdf: "PDF"
        }
    }

    public var contentType: UTType {
        switch self {
        case .txt: .plainText
        case .md: UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
        case .docx: UTType(filenameExtension: "docx") ?? .data
        case .srt: UTType(filenameExtension: "srt", conformingTo: .plainText) ?? .plainText
        case .pdf: .pdf
        }
    }
}

/// "Transcribed on October 28, 2026", with a fixed en_US locale and format.
/// The day is read in `timeZone` (default: the user's, so it is the day they
/// transcribed); tests pass an explicit zone.
public func transcribedOnLine(_ date: Date, timeZone: TimeZone = .current) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.timeZone = timeZone
    formatter.dateFormat = "MMMM d, y"
    return "Transcribed on \(formatter.string(from: date))"
}

nonisolated(unsafe) private let paragraphBreakRE = /\n\s*\n/

public func exportSRT(_ transcript: String) -> String {
    let segments = transcript.split(separator: "\n").compactMap { parseSegment(String($0)) }
    if segments.isEmpty {
        // A blank line ends an SRT cue, so paragraph breaks become single line breaks.
        let body = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(paragraphBreakRE, with: "\n")
        return "1\n00:00:00,000 --> 00:00:00,001\n\(body)\n"
    }
    return segments.enumerated().map { i, s in
        "\(i + 1)\n\(srtTime(s.start)) --> \(srtTime(s.end))\n\(s.text)"
    }.joined(separator: "\n\n") + "\n"
}

/// SRT's largest time, 99:59:59,999.
private let maxSRTSeconds = 359_999.999

/// A time clamped to 0…99:59:59,999 (NaN as 0): a hand-edited timestamp can be too big for
/// `Int(_:)`, or infinite, and that traps.
private func srtTime(_ seconds: Double) -> String {
    let clamped = seconds.isNaN ? 0 : min(max(seconds, 0), maxSRTSeconds)
    let total = Int((clamped * 1000).rounded())
    let (h, m, s, ms) = (total / 3_600_000, total / 60_000 % 60, total / 1000 % 60, total % 1000)
    return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
}

public func exportMarkdown(
    _ transcript: String, title: String, date: Date, timeZone: TimeZone = .current, summary: Summary?
) -> String {
    let summaryBlock = summary.map { "\(summaryToMarkdown($0))\n" } ?? ""
    let body = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    return "# \(title)\n\n*\(transcribedOnLine(date, timeZone: timeZone))*\n\n\(summaryBlock)---\n\n\(body)\n"
}

/// The summary (when there is one) above the transcript.
public func exportText(_ transcript: String, summary: Summary?) -> String {
    summary.map { "\(summaryToText($0))\n\(transcript)" } ?? transcript
}
