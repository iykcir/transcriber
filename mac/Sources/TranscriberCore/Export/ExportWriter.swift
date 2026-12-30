import Foundation

// What the Export flow shows and writes for each format. The views only present the
// panel; naming and writing live here so they can be tested. Port of EXPORT_FORMATS in src/main.js.

extension ExportFormat {
    /// The save panel's default file name: "<fileName>.<ext>".
    public func defaultFileName(for fileName: String) -> String { "\(fileName).\(ext)" }

    /// The save panel's title.
    public var panelTitle: String { "Save Transcript as \(saveTitle)" }

    /// The toast after a save: "Saved as <label>" (src/renderer.js:864-884).
    public var savedLabel: String {
        switch self {
        case .txt: "TXT"
        case .md: "Markdown"
        case .docx: "DOCX"
        case .srt: "SRT"
        case .pdf: "PDF"
        }
    }

    /// The Export menu's row: "Plain text .txt".
    public var menuLabel: String { "\(menuTitle) .\(ext)" }
}

/// Writes the transcript (and the summary on screen, when there is one) to `url` in `format`.
/// DOCX shells out to /usr/bin/zip, so call this off the main actor.
public func writeExport(
    _ format: ExportFormat, transcript: String, title: String, date: Date = .now,
    timeZone: TimeZone = .current, summary: Summary?, to url: URL
) throws {
    switch format {
    case .txt:
        try Data(exportText(transcript, summary: summary).utf8).write(to: url, options: .atomic)
    case .md:
        let md = exportMarkdown(transcript, title: title, date: date, timeZone: timeZone, summary: summary)
        try Data(md.utf8).write(to: url, options: .atomic)
    case .srt:
        try Data(exportSRT(transcript).utf8).write(to: url, options: .atomic)
    case .docx:
        try exportDOCX(transcript, title: title, date: date, timeZone: timeZone, summary: summary, to: url)
    case .pdf:
        try exportPDF(transcript, title: title, date: date, timeZone: timeZone, summary: summary, to: url)
    }
}
