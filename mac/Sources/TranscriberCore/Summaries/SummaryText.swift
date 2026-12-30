import Foundation

private let maxPoints = 8

public struct InvalidSummaryError: Error, LocalizedError {
    public var errorDescription: String? { "Invalid summary" }
}

private func maxTopics(_ kind: SummaryKind) -> Int { kind == .notes ? 8 : 6 }

/// Validates the model's JSON and trims it to what the card shows.
public func normalizeSummary(_ raw: Any, kind: SummaryKind, now: () -> Int64) throws -> Summary {
    let notes = kind == .notes
    let obj = raw as? [String: Any]
    let overview = (obj?["overview"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !overview.isEmpty, let obj else { throw InvalidSummaryError() }
    let rawTopics = (obj["topics"] as? [Any]) ?? []
    var topics: [SummaryTopic] = []
    for case let t as [String: Any] in rawTopics {
        guard let title = (t["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { continue }
        topics.append(SummaryTopic(
            title: title,
            startSec: startSeconds(t["startSec"]),
            points: notes ? normalizePoints(t["points"]) : nil))
        if topics.count == maxTopics(kind) { break }
    }
    return Summary(kind: kind, overview: overview, topics: topics, createdAt: now())
}

private func startSeconds(_ value: Any?) -> Double? {
    // A JSON boolean decodes to an NSNumber too; it isn't a number here.
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let d = n.doubleValue
    return d.isFinite && d >= 0 ? d : nil
}

// A bullet the model typed itself ("- point", "• point"); the card and
// exports add their own. Needs a following space so "-5%" survives.
nonisolated(unsafe) private let leadingBulletRE = /^[-–•*·](?:\s+|$)/
nonisolated(unsafe) private let whitespaceRunRE = /\s+/

/// Each point on one line: model output can carry line breaks or tabs.
private func normalizePoints(_ points: Any?) -> [String] {
    let strings = ((points as? [Any]) ?? []).compactMap { $0 as? String }
    var out: [String] = []
    for p in strings {
        let oneLine = p.replacing(whitespaceRunRE, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let point = oneLine.replacing(leadingBulletRE, with: "")
        if point.isEmpty { continue }
        out.append(point)
        if out.count == maxPoints { break }
    }
    return out
}

/// The text after the last `fallback` block: with a refusal fallback, earlier
/// blocks hold the declining model's partial output.
public func summaryReplyText(_ content: [[String: Any]]) -> String? {
    let lastFallback = content.lastIndex { $0["type"] as? String == "fallback" } ?? -1
    return content[(lastFallback + 1)...]
        .filter { $0["type"] as? String == "text" }
        .last
        .flatMap { $0["text"] as? String }
}

private func topicLine(_ t: SummaryTopic, wrap: (String) -> String) -> String {
    let time = formatTopicTime(t.startSec)
    return time.isEmpty ? t.title : "\(wrap(time)) \(t.title)"
}

/// The export heading for a summary.
public func summaryHeading(_ s: Summary) -> String {
    s.kind == .notes ? "Notes" : "Summary"
}

public func summaryToText(_ s: Summary) -> String {
    let lines = s.topics.flatMap { t in
        ["• \(topicLine(t) { $0 })"] + (t.points ?? []).map { "    – \($0)" }
    }
    return "\(summaryHeading(s))\n\n\(s.overview)\n\n\(lines.joined(separator: "\n"))\n"
}

public func summaryToMarkdown(_ s: Summary) -> String {
    let lines = s.topics.flatMap { t in
        ["- \(topicLine(t) { "**\($0)**" })"] + (t.points ?? []).map { "  - \($0)" }
    }
    return "## \(summaryHeading(s))\n\n\(s.overview)\n\n\(lines.joined(separator: "\n"))\n"
}
