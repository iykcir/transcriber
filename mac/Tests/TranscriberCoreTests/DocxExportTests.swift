import Foundation
import Testing
@testable import TranscriberCore

private let zone = TimeZone(identifier: "America/Los_Angeles")!
private let when = Date(timeIntervalSince1970: 1_793_000_000)

private func tempURL(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "docx-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appending(path: name)
}

private func unzip(_ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(filePath: "/usr/bin/unzip")
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

private func documentXML(_ url: URL) throws -> String { try unzip(["-p", url.path, "word/document.xml"]) }

@Suite struct DocxExportTests {
    @Test func writesEscapedParagraphsAndPackageParts() throws {
        let url = tempURL("out.docx")
        try exportDOCX("Line <one> & \"two\"\nSecond", title: "Q&A", date: when, timeZone: zone, summary: nil, to: url)
        let xml = try documentXML(url)
        #expect(xml.contains("Q&amp;A"))
        #expect(xml.contains("Line &lt;one&gt; &amp; &quot;two&quot;"))
        #expect(xml.contains("Transcribed on"))
        #expect(xml.contains("w:val=\"Heading1\""))
        let afterDate = xml.components(separatedBy: "Transcribed on")[1]
        #expect(afterDate.components(separatedBy: "<w:p>").count - 1 == 2)
        let listing = try unzip(["-l", url.path])
        for part in ["[Content_Types].xml", "_rels/.rels", "word/document.xml", "word/styles.xml"] {
            #expect(listing.contains(part))
        }
    }

    @Test func notesSummaryHasHeadingBoldTimeAndIndentedPoints() throws {
        let url = tempURL("notes.docx")
        let summary = Summary(kind: .notes, overview: "Over.", topics: [
            SummaryTopic(title: "Topic A", startSec: 4, points: ["p1", "p2"]),
        ], createdAt: 0)
        try exportDOCX("Body", title: "T", date: when, timeZone: zone, summary: summary, to: url)
        let xml = try documentXML(url)
        #expect(xml.contains("w:val=\"Heading2\""))
        #expect(xml.contains(">Notes<"))
        #expect(xml.contains("<w:b/><w:sz w:val=\"24\"/></w:rPr><w:t xml:space=\"preserve\">0:04  </w:t>"))
        #expect(xml.components(separatedBy: "<w:ind w:left=\"720\"/>").count - 1 == 2)
        #expect(xml.contains("–  p1"))
    }

    @Test func illegalXMLCharactersAreStripped() throws {
        let url = tempURL("ctrl.docx")
        try exportDOCX("a\u{01}b\u{1B}c\td", title: "T\u{0B}x", date: when, timeZone: zone, summary: nil, to: url)
        let xml = try documentXML(url)
        #expect(xml.contains(">abc\td<"))
        #expect(xml.contains(">Tx<"))
        #expect(!xml.contains("\u{01}") && !xml.contains("\u{1B}"))
    }

    @Test func blankTranscriptLinesBecomeEmptyParagraphs() throws {
        let url = tempURL("blank.docx")
        try exportDOCX("a\n\nb", title: "T", date: when, timeZone: zone, summary: nil, to: url)
        let afterDate = try documentXML(url).components(separatedBy: "Transcribed on")[1]
        #expect(afterDate.components(separatedBy: "<w:p>").count - 1 == 3)
    }

    @Test func replacesExistingFile() throws {
        let url = tempURL("again.docx")
        try exportDOCX("one", title: "T", date: when, timeZone: zone, summary: nil, to: url)
        try exportDOCX("two", title: "T", date: when, timeZone: zone, summary: nil, to: url)
        #expect(try documentXML(url).contains(">two<"))
    }

    @Test func failureThrows() {
        let url = URL(filePath: "/nonexistent-dir-\(UUID().uuidString)/out.docx")
        #expect(throws: (any Error).self) {
            try exportDOCX("x", title: "T", date: when, timeZone: zone, summary: nil, to: url)
        }
    }
}
