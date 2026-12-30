import Foundation
import Testing
@testable import TranscriberCore

private let overviewSummary = Summary(kind: .overview, overview: "O.", topics: [SummaryTopic(title: "A", startSec: 65)], createdAt: 0)
private let notesSummary = Summary(kind: .notes, overview: "O.", topics: [SummaryTopic(title: "A", startSec: 65, points: ["p1"])], createdAt: 0)

private let testZone = TimeZone(identifier: "America/Los_Angeles")!

private func date(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = testZone
    return cal.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
}

@Suite struct TextExportsTests {
    @Test func plainTranscriptBecomesOneSRTCueWithNoBlankLines() {
        let srt = exportSRT("First paragraph here.\n\nSecond paragraph.\n\n\nThird.")
        #expect(srt == "1\n00:00:00,000 --> 00:00:00,001\nFirst paragraph here.\nSecond paragraph.\nThird.\n")
    }

    @Test func timestampedTranscriptKeepsOneCuePerSegment() {
        let srt = exportSRT("[00:00:00.000 --> 00:00:02.500]   Hello there.\n[00:00:02.500 --> 00:00:04.000]   General Kenobi.")
        #expect(srt == "1\n00:00:00,000 --> 00:00:02,500\nHello there.\n\n2\n00:00:02,500 --> 00:00:04,000\nGeneral Kenobi.\n")
    }

    @Test func srtTimestampsSurviveFloatingPointRoundTrip() {
        let srt = exportSRT("[01:02:03.007 --> 10:59:59.999] x")
        #expect(srt == "1\n01:02:03,007 --> 10:59:59,999\nx\n")
    }

    /// A hand-edited transcript can hold any digits: an hour too big for Int, or for Double
    /// (infinite), is clamped to SRT's largest time instead of trapping.
    @Test func absurdTimestampsAreClampedNotACrash() {
        let huge = String(repeating: "9", count: 400) // parses to +infinity
        let srt = exportSRT("[\(huge):00:00.000 --> 99999999999999999999:00:00.000] x\n[100:00:00.000 --> 100:00:01.000] y")
        #expect(srt == "1\n99:59:59,999 --> 99:59:59,999\nx\n\n2\n99:59:59,999 --> 99:59:59,999\ny\n")
    }

    @Test func markdownPutsSummaryBeforeDividerAndTranscript() {
        let md = exportMarkdown("Body text.", title: "Ep", date: date(2026, 10, 28), timeZone: testZone, summary: overviewSummary)
        let iSummary = md.range(of: "## Summary")!.lowerBound
        let iDivider = md.range(of: "---")!.lowerBound
        #expect(iSummary < iDivider)
        #expect(iDivider < md.range(of: "Body text.")!.lowerBound)
        #expect(md.contains("- **1:05** A"))
    }

    @Test func markdownWithoutSummaryHasNoSummarySection() {
        let md = exportMarkdown("  body \n", title: "Talk", date: date(2026, 10, 28), timeZone: testZone, summary: nil)
        #expect(md == "# Talk\n\n*Transcribed on October 28, 2026*\n\n---\n\nbody\n")
    }

    @Test func markdownWithNotesNestsPoints() {
        let md = exportMarkdown("Body.", title: "Ep", date: date(2026, 10, 28), timeZone: testZone, summary: notesSummary)
        #expect(md.contains("## Notes\n\nO.\n\n- **1:05** A\n  - p1\n"))
    }

    @Test func textPrependsSummaryOnlyWhenThereIsOne() {
        #expect(exportText("Body.", summary: nil) == "Body.")
        #expect(exportText("Body.", summary: overviewSummary) == "Summary\n\nO.\n\n• 1:05 A\n\nBody.")
        #expect(exportText("Body.", summary: notesSummary) == "Notes\n\nO.\n\n• 1:05 A\n    – p1\n\nBody.")
    }

    @Test func transcribedOnLineUsesEnglishLongDate() {
        #expect(transcribedOnLine(date(2026, 10, 28), timeZone: testZone) == "Transcribed on October 28, 2026")
        #expect(transcribedOnLine(date(2026, 1, 5), timeZone: testZone) == "Transcribed on January 5, 2026")
    }

    @Test func exportFormatsKeepMenuOrderAndLabels() {
        #expect(ExportFormat.allCases.map(\.rawValue) == ["txt", "md", "docx", "srt", "pdf"])
        #expect(ExportFormat.allCases.map(\.ext) == ["txt", "md", "docx", "srt", "pdf"])
        #expect(ExportFormat.allCases.map(\.menuTitle) == ["Plain text", "Markdown", "Word", "Subtitles", "PDF"])
        #expect(ExportFormat.allCases.map(\.saveTitle) == ["Text", "Markdown", "Word Document", "Subtitles", "PDF"])
        #expect(ExportFormat.pdf.contentType.conforms(to: .pdf))
    }
}
