import Foundation

// The Claude API request for a transcript summary. Schemas and prompts are
// copied from src/summarize.js; keep them identical.

public let summaryModel = "claude-opus-5-5"
/// Sent as the `anthropic-beta` header, not in the body.
public let summaryBeta = "server-side-fallback-2026-07-01"

private let maxTokens = 16000

private func stringSchema() -> [String: Any] { ["type": "string"] }


private func topicsSchema(withPoints: Bool) -> [String: Any] {
    var properties: [String: Any] = [
        "title": ["type": "string"],
        "startSec": ["anyOf": [["type": "number"], ["type": "null"]]],
    ]
    var required = ["title", "startSec"]
    if withPoints {
        properties["points"] = ["type": "array", "items": ["type": "string"]] as [String: Any]
        required.append("points")
    }
    return [
        "type": "array",
        "items": [
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false,
        ] as [String: Any],
    ]
}

private func buildSchema(withPoints: Bool) -> [String: Any] {
    [
        "type": "object",
        "properties": [
            "overview": stringSchema(),
            "topics": topicsSchema(withPoints: withPoints),
        ] as [String: Any],
        "required": ["overview", "topics"],
        "additionalProperties": false,
    ]
}

// Built per use: a global [String: Any] isn't Sendable, and the request is rare.
var summarySchema: [String: Any] { buildSchema(withPoints: false) }
var notesSchema: [String: Any] { buildSchema(withPoints: true) }

// Shared by both prompts.
private let timestampRule = [
    "If the transcript has timestamp markers like [HH:MM:SS.mmm --> HH:MM:SS.mmm], set each topic's startSec to the",
    "number of seconds where that topic begins; otherwise set startSec to null.",
].joined(separator: " ")
private let faithfulRule = "Write in the same language as the transcript. Do not invent details that are not in the transcript."

let systemPrompt = [
    "You summarize podcast and audio transcripts for a listener who is deciding whether to listen.",
    "Write an overview of at most 3 sentences saying what the recording is about and who is talking, if that is clear.",
    "Then list the 4 to 6 main topics in the order they come up, each as a short title of a few words.",
    timestampRule,
    faithfulRule,
].joined(separator: " ")

let notesPrompt = [
    "You take notes on podcast and audio transcripts, as if you had listened and written down what was said,",
    "for a reader who wants to know what was said without listening.",
    "Write an overview of at most 3 sentences saying what the recording is about and who is talking, if that is clear.",
    "Then list the 4 to 8 main topics in the order they come up, each as a short title of a few words,",
    "with 3 to 6 short points under each: the concrete names, numbers, decisions, claims and notable quotes from that part.",
    "Each point is one short line, not a full paragraph.",
    timestampRule,
    faithfulRule,
].joined(separator: " ")

/// The JSON body for POST /v1/messages. The beta travels as a header.
public func summaryRequestBody(_ transcript: String, kind: SummaryKind) -> Data {
    let notes = kind == .notes
    let body: [String: Any] = [
        "model": summaryModel,
        "max_tokens": maxTokens,
        "fallbacks": "default",
        "output_config": [
            "effort": "low",
            "format": ["type": "json_schema", "schema": notes ? notesSchema : summarySchema] as [String: Any],
        ] as [String: Any],
        "system": notes ? notesPrompt : systemPrompt,
        "messages": [["role": "user", "content": transcript]],
    ]
    // Dictionaries of plain strings, numbers and arrays always serialize.
    return try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
}
