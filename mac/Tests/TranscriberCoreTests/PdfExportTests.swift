import Foundation
import PDFKit
import Testing
@testable import TranscriberCore

private let zone = TimeZone(identifier: "America/Los_Angeles")!
private let when = Date(timeIntervalSince1970: 1_793_000_000)

private func tempURL(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "pdf-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appending(path: name)
}

@Suite struct PdfExportTests {
    @Test func longTranscriptPaginatesWithFooters() throws {
        let url = tempURL("long.pdf")
        let transcript = Array(repeating: "word", count: 20_000).joined(separator: " ")
        try exportPDF(transcript, title: "My Title", date: when, timeZone: zone, summary: nil, to: url)
        let doc = try #require(PDFDocument(url: url))
        let n = doc.pageCount
        #expect(n > 1)
        let first = try #require(doc.page(at: 0)?.string)
        #expect(first.contains("My Title"))
        #expect(first.contains("Transcribed on"))
        #expect(first.contains("Page 1 of \(n)"))
        #expect(try #require(doc.page(at: n - 1)?.string).contains("Page \(n) of \(n)"))
    }

    @Test func summaryAppearsBeforeTranscript() throws {
        let url = tempURL("sum.pdf")
        let summary = Summary(kind: .overview, overview: "The overview text.", topics: [
            SummaryTopic(title: "First topic", startSec: 4, points: ["a point"]),
        ], createdAt: 0)
        try exportPDF("Body line", title: "T", date: when, timeZone: zone, summary: summary, to: url)
        // PDFKit's text extraction collapses runs of spaces, so compare with single spaces.
        let text = try #require(PDFDocument(url: url)?.page(at: 0)?.string).replacing(/\ +/, with: " ")
        #expect(text.contains("Summary"))
        #expect(text.contains("The overview text."))
        #expect(text.contains("• 0:04 First topic"))
        #expect(text.contains("– a point"))
    }

    @Test func emptyTranscriptStillProducesOnePage() throws {
        let url = tempURL("empty.pdf")
        try exportPDF("", title: "T", date: when, timeZone: zone, summary: nil, to: url)
        #expect(PDFDocument(url: url)?.pageCount == 1)
    }

    @Test func unwritableTargetThrows() {
        let url = URL(filePath: "/nonexistent-dir-\(UUID().uuidString)/out.pdf")
        #expect(throws: (any Error).self) {
            try exportPDF("x", title: "T", date: when, timeZone: zone, summary: nil, to: url)
        }
    }
}
