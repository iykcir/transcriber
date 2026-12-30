import Testing
import Foundation
@testable import TranscriberCore

private func seg(_ start: String, _ end: String, _ text: String) -> String {
    "[\(start) --> \(end)]   \(text)"
}

private func ts(_ s: Double) -> String {
    let h = Int(s / 3600)
    let m = Int(s / 60) % 60
    let sec = s.truncatingRemainder(dividingBy: 60)
    let secText = String(format: "%06.3f", sec)
    return String(format: "%02d:%02d:", h, m) + secText
}

private func raw(_ segs: [(Double, Double, String)]) -> String {
    segs.map { seg(ts($0.0), ts($0.1), $0.2) }.joined(separator: "\n")
}

@Suite struct TranscriptTextTests {
    @Test func shortConsecutiveSegmentsFlowIntoOneLine() {
        let out = reflowSegments(raw([(0, 1, "in devotion to the Lord"), (1, 2, "and therefore"), (2, 3, "a sense of overflow")]))
        #expect(out == "in devotion to the Lord and therefore a sense of overflow")
    }

    @Test func sentenceSplitAcrossSegmentsIsRejoined() {
        let out = reflowSegments(raw([(0, 5, "We ask whether anyone"), (5, 6, "noticed.")]))
        #expect(out == "We ask whether anyone noticed.")
    }

    @Test func paragraphBreaksAfterSentenceOnceLongEnough() {
        let long = String(repeating: "word ", count: 70).trimmingCharacters(in: .whitespaces) + "."
        let out = reflowSegments(raw([(0, 5, "Short one."), (5, 9, long), (9, 10, "Next thought here.")]))
        #expect(out == "Short one. \(long)\n\nNext thought here.")
    }

    @Test func longPauseStartsNewParagraph() {
        let out = reflowSegments(raw([(0, 2, "First part."), (2, 3, "still first"), (6, 7, "after a pause")]))
        #expect(out == "First part. still first\n\nafter a pause")
    }

    @Test func unpunctuatedSpeechBreaksIntoBoundedParagraphs() {
        let segs = (0..<60).map { (Double($0), Double($0 + 1), "phrase number \($0) without punctuation") }
        let paras = reflowSegments(raw(segs)).components(separatedBy: "\n\n")
        #expect(paras.count > 1)
        for p in paras { #expect(p.count <= 700, "paragraph too long: \(p.count)") }
        #expect(paras.joined(separator: " ").components(separatedBy: " ").count == 60 * 5)
    }

    @Test func untimedLinesKeptAsText() {
        #expect(reflowSegments("hello there\ngeneral text") == "hello there general text")
        #expect(reflowSegments("   \n") == "")
    }

    @Test func removeFillersTidiesPunctuationAndCapitals() {
        #expect(removeFillers("So, um, we went to the store.") == "So we went to the store.")
        #expect(removeFillers("I was, uh, going to call.") == "I was going to call.")
        #expect(removeFillers("Um, the point is simple.") == "The point is simple.")
        #expect(removeFillers("It was great. Uh, then we left.") == "It was great. Then we left.")
        #expect(removeFillers("We went, um.") == "We went.")
        #expect(removeFillers("and uh we went um home") == "and we went home")
        #expect(removeFillers("Uhh, ummm, hmm... okay.") == "Okay.")
        #expect(removeFillers("Er, ah, mm, erm, uhm, well.") == "Well.")
        #expect(removeFillers("um") == "")
    }

    @Test func removeFillersLeavesRealWordsAlone() {
        let keep = "Bring an umbrella for her, the hum of the hummingbird, mm-hmm, uh-oh, like you know, I mean well."
        #expect(removeFillers(keep) == keep)
    }

    @Test func removeFillersFromRawCleansTimedLinesAndDropsFillerOnly() {
        let input = "[00:00:00.000 --> 00:00:01.000]   Um.\n[00:00:01.000 --> 00:00:03.000]   So, uh, we started.\n[00:00:03.000 --> 00:00:04.000]   Then we left."
        #expect(removeFillersFromRaw(input) == "[00:00:01.000 --> 00:00:03.000]   So we started.\n[00:00:03.000 --> 00:00:04.000]   Then we left.")
    }

    @Test func detectedLanguageReadsAutoDetectLine() {
        #expect(detectedLanguage("...\nwhisper_full_with_state: auto-detected language: de (p = 0.996292)\n...") == "de")
        #expect(detectedLanguage("no detection here") == nil)
    }

    @Test func parseSegmentReadsSegmentLine() {
        #expect(parseSegment("[00:01:02.500 --> 00:01:05.000]   Hello there. ") == Segment(start: 62.5, end: 65, text: "Hello there."))
    }

    @Test func parseSegmentIgnoresOtherLines() {
        #expect(parseSegment("") == nil)
        #expect(parseSegment("whisper_init: loading model") == nil)
    }

    @Test func countWordsIgnoresTimestamps() {
        #expect(countWords("") == 0)
        #expect(countWords("Hello, world. It’s 2026 — well-known!") == 5)
        #expect(countWords("[00:00:00.000 --> 00:00:02.000]   Welcome back.\n[00:00:02.000 --> 00:00:04.500]   Hi") == 3)
        #expect(countWords("don't stop") == 2)
    }
}
