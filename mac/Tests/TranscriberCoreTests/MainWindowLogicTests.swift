import Foundation
import Testing
@testable import TranscriberCore

@Suite struct MainWindowLogicTests {
    @Test func saveNamesAndTitles() {
        #expect(ExportFormat.docx.defaultFileName(for: "talk") == "talk.docx")
        #expect(ExportFormat.docx.panelTitle == "Save Transcript as Word Document")
        #expect(ExportFormat.txt.panelTitle == "Save Transcript as Text")
        #expect(ExportFormat.allCases.map(\.menuLabel) ==
            ["Plain text .txt", "Markdown .md", "Word .docx", "Subtitles .srt", "PDF .pdf"])
    }

    @Test func toolbarFollowsStateAndKey() {
        let none = summaryView(hasKey: false, summaries: Summaries(), shown: .overview, running: nil, errors: [:])
        let t = toolbarButtons(state: .transcribed, summary: none, settings: Settings())
        #expect(t.showSummarize && !t.summarizeEnabled && t.copyEnabled && t.exportEnabled)
        #expect(t.summarizeHelp == "Add your Anthropic API key in Settings to summarize")
        let keyed = summaryView(hasKey: true, summaries: Summaries(), shown: .overview, running: nil, errors: [:])
        #expect(toolbarButtons(state: .transcribed, summary: keyed, settings: Settings()).summarizeEnabled)
        #expect(toolbarButtons(state: .transcribed, summary: keyed, settings: Settings()).summarizeHelp == "")
        let loaded = toolbarButtons(state: .loaded, summary: keyed, settings: Settings())
        #expect(!loaded.copyEnabled && !loaded.exportEnabled)
    }

    @Test func translateFollowsSettingsAndRuns() {
        let keyed = summaryView(hasKey: true, summaries: Summaries(), shown: .overview, running: nil, errors: [:])
        var fr = Settings()
        fr.language = "fr"
        let idle = toolbarButtons(state: .transcribed, summary: keyed, settings: fr)
        #expect(idle.showTranslate && idle.translateEnabled && idle.translateLabel == "Translate to English")
        #expect(idle.summarizeEnabled)

        var en = fr
        en.language = "en"
        #expect(!toolbarButtons(state: .transcribed, summary: keyed, settings: en).showTranslate)
        var whisperTranslated = fr
        whisperTranslated.translate = true
        #expect(!toolbarButtons(state: .transcribed, summary: keyed, settings: whisperTranslated).showTranslate)
        #expect(!toolbarButtons(state: .loaded, summary: keyed, settings: fr).showTranslate)
        #expect(!toolbarButtons(state: .transcribing, summary: keyed, settings: fr).showTranslate)
        // Hidden once translated, as Electron does.
        #expect(!toolbarButtons(state: .transcribed, summary: keyed, settings: fr, translated: true).showTranslate)

        // One job at a time: translating blocks Summarize, summarizing blocks Translate.
        let running = toolbarButtons(state: .transcribed, summary: keyed, settings: fr, translating: true)
        #expect(running.showTranslate && !running.translateEnabled && running.translateLabel == "Translating…")
        #expect(!running.summarizeEnabled)
        let summarizing = toolbarButtons(state: .transcribed, summary: keyed, settings: fr, summarizing: true)
        #expect(summarizing.showTranslate && !summarizing.translateEnabled)
        #expect(summarizing.translateLabel == "Translate to English")
    }

    @Test func recentRows() {
        #expect(isLinkSource("HTTPS://x.com/a.mp3"))
        #expect(!isLinkSource("/Users/a/talk.mp3"))
        let now = Date(timeIntervalSince1970: 1_000_000)
        let item = HistorySummary(id: "1", name: "n", fileName: "n", source: "/a", createdAt: 1_000_000_000 - 120_000,
                                  chars: 5, words: 1204)
        #expect(recentMeta(item, now: now) == "2 min ago · 1,204 words")
        let empty = HistorySummary(id: "1", name: "n", fileName: "n", source: "/a", createdAt: 1_000_000_000,
                                   chars: 0, words: 0)
        #expect(recentMeta(empty, now: now) == "Just now")
    }

    @Test func statsIgnoreNonFiniteDurations() {
        #expect(transcriptStats("one two", duration: .nan) == "2 words")
        #expect(transcriptStats("one two", duration: .infinity) == "2 words")
        #expect(transcriptStats("one two", duration: 125) == "2 words · 2:05")
        #expect(transcriptStats("", duration: 10) == "")
    }

    @Test func statsUseTheTrimmedLength() {
        #expect(transcriptStats("one two", duration: 600, start: 60, end: 185) == "2 words · 2:05")
        #expect(transcriptStats("one two", duration: 600, start: nil, end: 125) == "2 words · 2:05")
        #expect(transcriptStats("one two", duration: 600, start: 475, end: nil) == "2 words · 2:05")
        #expect(transcriptStats("one two", duration: nil, start: 60, end: 185) == "2 words")
        #expect(transcriptStats("one two", duration: 600, start: 300, end: 100) == "2 words")
    }

    @Test func droppedFileURLIgnoresLinks() {
        let file = URL(fileURLWithPath: "/tmp/a.mp3")
        let link = URL(string: "https://example.com/a.mp3")!
        #expect(droppedFileURL(from: [link, file]) == file)
        #expect(droppedFileURL(from: [link]) == nil)
        #expect(droppedFileURL(from: []) == nil)
    }

    @Test func savedLabelsMatchElectron() {
        #expect(ExportFormat.allCases.map(\.savedLabel) == ["TXT", "Markdown", "DOCX", "SRT", "PDF"])
    }

    @Test func exportIncludesTheSummary() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let summary = Summary(kind: .overview, overview: "A short overview.", topics: [], createdAt: 0)
        for format in [ExportFormat.txt, .md] {
            let url = dir.appending(path: "s.\(format.ext)")
            try writeExport(format, transcript: "hello", title: "t", summary: summary, to: url)
            #expect(try String(contentsOf: url, encoding: .utf8).contains("A short overview."), "\(format)")
        }
    }

    @Test func writesEachFormat() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for format in ExportFormat.allCases {
            let url = dir.appending(path: format.defaultFileName(for: "talk"))
            try writeExport(format, transcript: "hello world", title: "talk", summary: nil, to: url)
            #expect((try Data(contentsOf: url)).count > 0, "\(format)")
        }
        let md = try String(contentsOf: dir.appending(path: "talk.md"), encoding: .utf8)
        #expect(md.hasPrefix("# talk\n"))
        #expect(try String(contentsOf: dir.appending(path: "talk.txt"), encoding: .utf8) == "hello world")
    }
}
