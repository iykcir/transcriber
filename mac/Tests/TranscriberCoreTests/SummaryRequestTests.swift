import Foundation
import Testing
@testable import TranscriberCore

private func body(_ transcript: String, _ kind: SummaryKind) throws -> [String: Any] {
    let data = summaryRequestBody(transcript, kind: kind)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func schema(_ b: [String: Any]) throws -> [String: Any] {
    let oc = try #require(b["output_config"] as? [String: Any])
    let format = try #require(oc["format"] as? [String: Any])
    return try #require(format["schema"] as? [String: Any])
}

private func equalJSON(_ a: Any, _ b: Any) -> Bool {
    (a as? NSObject)?.isEqual(b) ?? false
}

@Suite struct SummaryRequestTests {
    @Test func constants() {
        #expect(summaryModel == "claude-opus-5-5")
        #expect(summaryBeta == "server-side-fallback-2026-07-01")
    }

    @Test func overviewRequestPinsModelEffortFallbackAndSchema() throws {
        let b = try body("[00:00:01.000 --> 00:00:03.000] Hi.", .overview)
        #expect(Set(b.keys) == ["model", "max_tokens", "fallbacks", "output_config", "system", "messages"])
        #expect(b["model"] as? String == "claude-opus-5-5")
        #expect(b["max_tokens"] as? Int == 16000)
        #expect(b["fallbacks"] as? String == "default")
        let oc = try #require(b["output_config"] as? [String: Any])
        #expect(oc["effort"] as? String == "low")
        let format = try #require(oc["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(equalJSON(try schema(b), summarySchema))
        let messages = try #require(b["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == "[00:00:01.000 --> 00:00:03.000] Hi.")
        #expect((b["system"] as? String)?.contains("deciding whether to listen") == true)
    }

    @Test func overviewSchemaHasNoPoints() throws {
        let s = try schema(try body("Hi.", .overview))
        let topics = try #require((s["properties"] as? [String: Any])?["topics"] as? [String: Any])
        let items = try #require(topics["items"] as? [String: Any])
        #expect(items["required"] as? [String] == ["title", "startSec"])
        #expect((items["properties"] as? [String: Any])?["points"] == nil)
    }

    @Test func notesRequestUsesNotesSchemaAndPrompt() throws {
        let b = try body("Hi.", .notes)
        let s = try schema(b)
        #expect(equalJSON(s, notesSchema))
        let topics = try #require((s["properties"] as? [String: Any])?["topics"] as? [String: Any])
        let items = try #require(topics["items"] as? [String: Any])
        #expect(items["required"] as? [String] == ["title", "startSec", "points"])
        #expect(items["additionalProperties"] as? Bool == false)
        let system = try #require(b["system"] as? String)
        #expect(system.lowercased().contains("notes"))
        #expect(system.contains("4 to 8"))
        #expect(system.contains("3 to 6"))
        #expect(b["model"] as? String == "claude-opus-5-5")
        #expect((b["output_config"] as? [String: Any])?["effort"] as? String == "low")
    }

    @Test func promptsAreVerbatim() {
        let rule = "If the transcript has timestamp markers like [HH:MM:SS.mmm --> HH:MM:SS.mmm], set each topic's startSec to the number of seconds where that topic begins; otherwise set startSec to null. Write in the same language as the transcript. Do not invent details that are not in the transcript."
        #expect(systemPrompt == "You summarize podcast and audio transcripts for a listener who is deciding whether to listen. Write an overview of at most 3 sentences saying what the recording is about and who is talking, if that is clear. Then list the 4 to 6 main topics in the order they come up, each as a short title of a few words. " + rule)
        #expect(notesPrompt == "You take notes on podcast and audio transcripts, as if you had listened and written down what was said, for a reader who wants to know what was said without listening. Write an overview of at most 3 sentences saying what the recording is about and who is talking, if that is clear. Then list the 4 to 8 main topics in the order they come up, each as a short title of a few words, with 3 to 6 short points under each: the concrete names, numbers, decisions, claims and notable quotes from that part. Each point is one short line, not a full paragraph. " + rule)
    }
}
