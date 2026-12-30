import Foundation

// Turns whisper-cli's segment-per-line output into readable paragraphs, strips
// filler words, and parses single segment lines. Port of src/transcript-text.js
// plus countWords from src/ui-logic.js.

public struct Segment: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

nonisolated(unsafe) private let segmentRE: Regex<(Substring, Substring, Substring, Substring, Substring, Substring, Substring, Substring)> = /^\[(\d+):(\d+):(\d+(?:\.\d+)?)\s*-->\s*(\d+):(\d+):(\d+(?:\.\d+)?)\]\s*(.*)$/
nonisolated(unsafe) private let sentenceEndRE: Regex<Substring> = /[.!?…]["'”’)\]]*$/
nonisolated(unsafe) private let fillerRE: Regex<Substring> = /^(?:u+h+m*|u+m+|e+r+m*|a+h+|h+m+|m{2,})$/.ignoresCase()
nonisolated(unsafe) private let tokenRE: Regex<(Substring, Substring, Substring, Substring)> = /^(["“'‘(]*)(.*?)([,.!?;:…)"”'’]*)$/
nonisolated(unsafe) private let endsSentenceRE: Regex<Substring> = /[.!?…]["”')’]*$/
nonisolated(unsafe) private let timestampRE: Regex<Substring> = /\[[^\]]*-->[^\]]*\]/
nonisolated(unsafe) private let wordRE: Regex<Substring> = /[\p{L}\p{N}][\p{L}\p{N}'’-]*/
nonisolated(unsafe) private let sentencePunctRE: Regex<Substring> = /[.!?…]+/
nonisolated(unsafe) private let linePrefixRE: Regex<Substring> = /\[[^\]]*\]\s*/
nonisolated(unsafe) private let languageRE: Regex<(Substring, Substring)> = /auto-detected language:\s*([a-z]{2,3})\b/

private func toSeconds(_ h: Substring, _ m: Substring, _ s: Substring) -> Double {
    (Double(h) ?? 0) * 3600 + (Double(m) ?? 0) * 60 + (Double(s) ?? 0)
}

private func matchSegment(_ line: String) -> Regex<(Substring, Substring, Substring, Substring, Substring, Substring, Substring, Substring)>.Match? {
    line.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: segmentRE)
}

/// Whisper's segments are decoding windows, not sentences, so they're joined
/// into paragraphs: a paragraph ends after a sentence once it reaches `minPara`
/// characters, at a silence of `pauseSec` or more, or (for unpunctuated speech)
/// once it reaches `maxPara` characters. Paragraphs are separated by a blank line.
public func reflowSegments(_ raw: String, minPara: Int = 300, maxPara: Int = 600, pauseSec: Double = 2) -> String {
    var paragraphs: [String] = []
    var para = ""
    var prevEnd: Double?

    for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
        let m = matchSegment(String(line))
        let text = (m.map { String($0.7) } ?? String(line)).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { continue }
        let start = m.map { toSeconds($0.1, $0.2, $0.3) }

        if !para.isEmpty {
            let paused = start != nil && prevEnd != nil && start! - prevEnd! >= pauseSec
            let sentenceDone = para.count >= minPara && para.contains(sentenceEndRE)
            if paused || sentenceDone || para.count >= maxPara {
                paragraphs.append(para)
                para = ""
            }
        }
        para = para.isEmpty ? text : "\(para) \(text)"
        if let m { prevEnd = toSeconds(m.4, m.5, m.6) }
    }
    if !para.isEmpty { paragraphs.append(para) }
    return paragraphs.joined(separator: "\n\n")
}

private func capitalizingFirst(_ s: String) -> String {
    guard let first = s.first else { return s }
    return first.uppercased() + s.dropFirst()
}

/// Removes standalone filler words (uh, um, er, erm, ah, hmm, mm), mending the
/// punctuation around them ("So, um, we" -> "So we", "went, um." -> "went.")
/// and keeping a sentence's capital letter ("Um, the point" -> "The point").
/// Hyphenated forms ("mm-hmm", "uh-oh") and ambiguous fillers ("like") are kept.
public func removeFillers(_ text: String) -> String {
    var out: [String] = []
    var capitalizeNext = false

    for token in text.split(whereSeparator: { $0.isWhitespace }).map(String.init) {
        guard let m = token.wholeMatch(of: tokenRE) else { continue }
        let lead = String(m.1), core = String(m.2), trail = String(m.3)
        if core.isEmpty || core.wholeMatch(of: fillerRE) == nil {
            out.append(capitalizeNext ? lead + capitalizingFirst(core) + trail : token)
            capitalizeNext = false
            continue
        }
        let last = out.count - 1
        let startsSentence = last < 0 || out[last].contains(endsSentenceRE)
        if last >= 0 {
            if let end = trail.firstMatch(of: sentencePunctRE) {
                // "went, um." -> "went."
                var prev = out[last]
                while let c = prev.last, ",;:".contains(c) { prev.removeLast() }
                out[last] = prev.contains(endsSentenceRE) ? prev : prev + end.output
            } else if trail.hasPrefix(","), out[last].hasSuffix(",") {
                // "So, um, we" -> "So we"
                out[last].removeLast()
            }
        }
        if startsSentence, let c = core.first, c.isASCII, c.isUppercase { capitalizeNext = true }
    }
    return out.joined(separator: " ")
}

/// Applies `removeFillers` to each line of whisper output, keeping any
/// "[start --> end]" prefix and dropping lines that were only fillers.
public func removeFillersFromRaw(_ raw: String) -> String {
    raw.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line -> String? in
        let line = String(line)
        var prefix = ""
        var text = line
        if let m = line.prefixMatch(of: linePrefixRE) {
            prefix = String(m.output)
            text = String(line[m.range.upperBound...])
        }
        let cleaned = removeFillers(text)
        return cleaned.isEmpty ? nil : prefix + cleaned
    }.joined(separator: "\n")
}

/// The language whisper detected in auto mode, from its log output.
public func detectedLanguage(_ stderr: String) -> String? {
    stderr.firstMatch(of: languageRE).map { String($0.1) }
}

/// One line of whisper-cli stdout as a segment, or nil if it isn't one.
public func parseSegment(_ line: String) -> Segment? {
    guard let m = matchSegment(line) else { return nil }
    return Segment(
        start: toSeconds(m.1, m.2, m.3), end: toSeconds(m.4, m.5, m.6),
        text: m.7.trimmingCharacters(in: .whitespacesAndNewlines))
}

/// Words in a transcript, ignoring "[start --> end]" timestamps.
public func countWords(_ text: String) -> Int {
    text.replacing(timestampRE, with: " ").matches(of: wordRE).count
}
