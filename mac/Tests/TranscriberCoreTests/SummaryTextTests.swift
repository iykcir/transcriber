import Foundation
import Testing
@testable import TranscriberCore

private func summary(_ kind: SummaryKind = .overview, overview: String = "O.", topics: [SummaryTopic]) -> Summary {
    Summary(kind: kind, overview: overview, topics: topics, createdAt: 0)
}

private func topicDict(_ title: String, _ startSec: Any, points: Any? = nil) -> [String: Any] {
    var d: [String: Any] = ["title": title, "startSec": startSec]
    if let points { d["points"] = points }
    return d
}

@Suite struct SummaryTextTests {
    @Test func overviewKeepsFirstSixNonEmptyTopicsAndNullsBadTimes() throws {
        var topics: [[String: Any]] = [topicDict("", 1), topicDict("x", -5), topicDict("y", "ten")]
        for i in 0..<6 { topics.append(topicDict("t\(i)", i * 60)) }
        let s = try normalizeSummary(["overview": " A. ", "topics": topics], kind: .overview, now: { 42 })
        #expect(s.overview == "A.")
        #expect(s.kind == .overview)
        #expect(s.topics.count == 6)
        #expect(s.topics[0] == SummaryTopic(title: "x", startSec: nil))
        #expect(s.topics[1] == SummaryTopic(title: "y", startSec: nil))
        #expect(s.topics[2] == SummaryTopic(title: "t0", startSec: 0))
        #expect(s.createdAt == 42)
    }

    @Test func invalidOverviewThrows() {
        #expect(throws: (any Error).self) { try normalizeSummary(["topics": []], kind: .overview, now: { 0 }) }
        #expect(throws: (any Error).self) { try normalizeSummary(NSNull(), kind: .overview, now: { 0 }) }
        #expect(throws: (any Error).self) { try normalizeSummary(["overview": "  "], kind: .notes, now: { 0 }) }
        #expect(throws: (any Error).self) { try normalizeSummary("text", kind: .overview, now: { 0 }) }
    }

    @Test func missingTopicsTolerated() throws {
        let s = try normalizeSummary(["overview": "O."], kind: .overview, now: { 1 })
        #expect(s.topics.isEmpty)
    }

    @Test func booleanStartSecIsNotANumber() throws {
        let s = try normalizeSummary(["overview": "O.", "topics": [topicDict("T", true)]], kind: .overview, now: { 1 })
        #expect(s.topics[0].startSec == nil)
    }

    @Test func notesKeepEightTopicsEightPointsTrimmedAndOneLine() throws {
        let points: [String] = [" a\n b\t c ", "", "  "] + (0..<10).map { "p\($0)" }
        let topics = (0..<10).map { topicDict("t\($0)", NSNull(), points: points) }
        let s = try normalizeSummary(["overview": "O.", "topics": topics], kind: .notes, now: { 7 })
        #expect(s.kind == .notes)
        #expect(s.topics.count == 8)
        #expect(s.topics[0].points?.count == 8)
        #expect(s.topics[0].points?[0] == "a b c")
        #expect(s.createdAt == 7)
    }

    @Test func notesTopicWithoutPointsKeepsEmptyList() throws {
        let s = try normalizeSummary(["overview": "O.", "topics": [topicDict("T", 3)]], kind: .notes, now: { 0 })
        #expect(s.topics[0] == SummaryTopic(title: "T", startSec: 3, points: []))
    }

    @Test func overviewIgnoresPoints() throws {
        let s = try normalizeSummary(["overview": "O.", "topics": [topicDict("T", NSNull(), points: ["x"])]], kind: .overview, now: { 0 })
        #expect(s.topics[0] == SummaryTopic(title: "T", startSec: nil, points: nil))
    }

    @Test func notesStripLeadingBullets() throws {
        let points = ["- dash", "• bullet", "* star", "– en dash", "—em dash", "-5% growth", "2. second", "·  middot"]
        let s = try normalizeSummary(["overview": "O.", "topics": [topicDict("T", NSNull(), points: points)]], kind: .notes, now: { 0 })
        #expect(s.topics[0].points == ["dash", "bullet", "star", "en dash", "—em dash", "-5% growth", "2. second", "middot"])
    }

    @Test func notesDropPointThatWasOnlyABullet() throws {
        let s = try normalizeSummary(["overview": "O.", "topics": [topicDict("T", NSNull(), points: ["- ", "•", "kept"])]], kind: .notes, now: { 0 })
        #expect(s.topics[0].points == ["kept"])
    }

    @Test func notesSkipNonStringPoints() throws {
        let s = try normalizeSummary(["overview": "O.", "topics": [topicDict("T", NSNull(), points: [1, "ok", NSNull()])]], kind: .notes, now: { 0 })
        #expect(s.topics[0].points == ["ok"])
    }

    @Test func textAndMarkdownWithoutPoints() {
        let s = summary(topics: [SummaryTopic(title: "A", startSec: 65), SummaryTopic(title: "B", startSec: nil)])
        #expect(summaryToText(s) == "Summary\n\nO.\n\n• 1:05 A\n• B\n")
        #expect(summaryToMarkdown(s) == "## Summary\n\nO.\n\n- **1:05** A\n- B\n")
    }

    @Test func textAndMarkdownNestNotesPoints() {
        let n = summary(.notes, topics: [
            SummaryTopic(title: "A", startSec: 65, points: ["p1", "p2"]),
            SummaryTopic(title: "B", startSec: nil, points: []),
        ])
        #expect(summaryToText(n) == "Notes\n\nO.\n\n• 1:05 A\n    – p1\n    – p2\n• B\n")
        #expect(summaryToMarkdown(n) == "## Notes\n\nO.\n\n- **1:05** A\n  - p1\n  - p2\n- B\n")
    }

    @Test func headings() {
        #expect(summaryHeading(summary(.overview, topics: [])) == "Summary")
        #expect(summaryHeading(summary(.notes, topics: [])) == "Notes")
    }

    @Test func oldSummaryWithoutKindIsHeadedSummary() throws {
        let json = #"{"overview":"O.","topics":[{"title":"A","startSec":null}],"createdAt":0}"#
        let s = try JSONDecoder().decode(Summary.self, from: Data(json.utf8))
        #expect(summaryToText(s) == "Summary\n\nO.\n\n• A\n")
    }

    @Test func replyTextReadsAfterLastFallback() {
        let content: [[String: Any]] = [
            ["type": "text", "text": "{\"overv"],
            ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"]],
            ["type": "text", "text": "{\"overview\":\"From fallback.\",\"topics\":[]}"],
        ]
        #expect(summaryReplyText(content) == "{\"overview\":\"From fallback.\",\"topics\":[]}")
    }

    @Test func replyTextWithoutFallbackTakesLastTextBlock() {
        #expect(summaryReplyText([["type": "text", "text": "a"], ["type": "text", "text": "b"]]) == "b")
    }

    @Test func replyTextNilWhenNothingAfterFallback() {
        #expect(summaryReplyText([["type": "text", "text": "a"], ["type": "fallback"]]) == nil)
        #expect(summaryReplyText([]) == nil)
    }
}
