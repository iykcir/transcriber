import Foundation
import Testing
@testable import TranscriberCore

@Suite struct TrimLogicTests {
    @Test func constants() {
        #expect(minimumTrimGap == 0.5)
        #expect(snippetLength == 0.6)
        #expect(trimHint == "Drag the handles to transcribe just part")
    }

    @Test func usableDurationRejectsZeroNegativeAndNonFinite() {
        #expect(usableDuration(12) == 12)
        #expect(usableDuration(nil) == nil)
        #expect(usableDuration(0) == nil)
        #expect(usableDuration(-1) == nil)
        #expect(usableDuration(.nan) == nil)
        #expect(usableDuration(.infinity) == nil)
    }

    @Test func resolvedTrimFillsInTheFileEnds() {
        #expect(resolvedTrim(start: nil, end: nil, duration: 12) == TrimRange(start: 0, end: 12))
        #expect(resolvedTrim(start: 3, end: nil, duration: 12) == TrimRange(start: 3, end: 12))
        #expect(resolvedTrim(start: nil, end: 4, duration: 12) == TrimRange(start: 0, end: 4))
        // Out-of-range values are clamped into the file.
        #expect(resolvedTrim(start: -2, end: 40, duration: 12) == TrimRange(start: 0, end: 12))
    }

    @Test func movingTheStartHandleClampsToZeroAndKeepsTheGap() {
        let r = TrimRange(start: 2, end: 8)
        #expect(movedHandle(.start, to: 5, in: r, duration: 12) == TrimRange(start: 5, end: 8))
        #expect(movedHandle(.start, to: -3, in: r, duration: 12) == TrimRange(start: 0, end: 8))
        #expect(movedHandle(.start, to: 7.9, in: r, duration: 12) == TrimRange(start: 7.5, end: 8))
        #expect(movedHandle(.start, to: 11, in: r, duration: 12) == TrimRange(start: 7.5, end: 8))
    }

    @Test func movingTheEndHandleClampsToDurationAndKeepsTheGap() {
        let r = TrimRange(start: 2, end: 8)
        #expect(movedHandle(.end, to: 10, in: r, duration: 12) == TrimRange(start: 2, end: 10))
        #expect(movedHandle(.end, to: 30, in: r, duration: 12) == TrimRange(start: 2, end: 12))
        #expect(movedHandle(.end, to: 2.1, in: r, duration: 12) == TrimRange(start: 2, end: 2.5))
        #expect(movedHandle(.end, to: -1, in: r, duration: 12) == TrimRange(start: 2, end: 2.5))
    }

    @Test func movingAHandleInAFileShorterThanTheGapStaysInTheFile() {
        let r = TrimRange(start: 0, end: 0.3)
        let s = movedHandle(.start, to: 0.2, in: r, duration: 0.3)
        let e = movedHandle(.end, to: 0.1, in: r, duration: 0.3)
        for m in [s, e] {
            #expect(m.start >= 0 && m.end <= 0.3 && m.start <= m.end)
        }
    }

    @Test func movingAHandleWithoutAUsableDurationChangesNothing() {
        let r = TrimRange(start: 0, end: 0)
        #expect(movedHandle(.end, to: 5, in: r, duration: .nan) == r)
        #expect(movedHandle(.start, to: 5, in: r, duration: 0) == r)
    }

    @Test func aFullFileSelectionNormalisesToNil() {
        #expect(normalizedTrim(start: 0, end: 12, duration: 12) == Trim(start: nil, end: nil))
        // Electron's 0.05 s tolerance (isTrimmed).
        #expect(normalizedTrim(start: 0.04, end: 11.96, duration: 12) == Trim(start: nil, end: nil))
        #expect(normalizedTrim(start: nil, end: nil, duration: 12) == Trim(start: nil, end: nil))
        #expect(normalizedTrim(start: 0.06, end: 12, duration: 12) == Trim(start: 0.06, end: nil))
        #expect(normalizedTrim(start: 0, end: 6, duration: 12) == Trim(start: nil, end: 6))
        #expect(normalizedTrim(start: 6, end: 9, duration: 12) == Trim(start: 6, end: 9))
    }

    @Test func normalisingClampsIntoTheFileAndKeepsTheGap() {
        #expect(normalizedTrim(start: -5, end: 99, duration: 12) == Trim(start: nil, end: nil))
        #expect(normalizedTrim(start: 6, end: 6.2, duration: 12) == Trim(start: 6, end: 6.5))
        #expect(normalizedTrim(start: 11.9, end: nil, duration: 12) == Trim(start: 11.5, end: nil))
    }

    @Test func normalisingWithoutAUsableDurationDropsTheTrim() {
        #expect(normalizedTrim(start: 1, end: 2, duration: nil) == Trim(start: nil, end: nil))
        #expect(normalizedTrim(start: 1, end: 2, duration: .infinity) == Trim(start: nil, end: nil))
        #expect(normalizedTrim(start: 1, end: 2, duration: 0) == Trim(start: nil, end: nil))
    }

    @Test func pixelsAndTimesConvertBothWays() {
        #expect(trimTime(atX: 200, width: 800, duration: 12) == 3)
        #expect(trimTime(atX: -50, width: 800, duration: 12) == 0)
        #expect(trimTime(atX: 900, width: 800, duration: 12) == 12)
        #expect(trimX(forTime: 3, width: 800, duration: 12) == 200)
        #expect(trimX(forTime: 99, width: 800, duration: 12) == 800)
        #expect(trimX(forTime: -1, width: 800, duration: 12) == 0)
    }

    @Test func pixelConversionNeverDividesByZero() {
        #expect(trimTime(atX: 100, width: 0, duration: 12) == 0)
        #expect(trimTime(atX: 100, width: 800, duration: .nan) == 0)
        #expect(trimX(forTime: 3, width: 800, duration: 0) == 0)
        #expect(trimX(forTime: 3, width: 800, duration: .infinity) == 0)
        #expect(trimX(forTime: .nan, width: 800, duration: 12) == 0)
    }

    @Test func sweepSitsAtTheLastSegmentEndPlusTheTrimStart() {
        let segs = [Segment(start: 0, end: 1.5, text: "a"), Segment(start: 1.5, end: 2.5, text: "b")]
        #expect(sweepTime(segments: segs, start: nil, end: nil, duration: 12) == 2.5)
        #expect(sweepTime(segments: segs, start: 4, end: nil, duration: 12) == 6.5)
        // Clamped to the selection's end.
        #expect(sweepTime(segments: segs, start: 4, end: 5, duration: 12) == 5)
        #expect(sweepTime(segments: [Segment(start: 0, end: 30, text: "x")], start: nil, end: nil, duration: 12) == 12)
    }

    @Test func noSweepWithoutSegmentsOrDuration() {
        let segs = [Segment(start: 0, end: 1, text: "a")]
        #expect(sweepTime(segments: [], start: nil, end: nil, duration: 12) == nil)
        #expect(sweepTime(segments: segs, start: nil, end: nil, duration: nil) == nil)
        #expect(sweepTime(segments: segs, start: nil, end: nil, duration: .nan) == nil)
    }

    @Test func labelHintsUntilTrimmedThenShowsTheSelection() {
        #expect(trimLabel(start: nil, end: nil, duration: 12) == .hint)
        #expect(trimLabel(start: 2, end: nil, duration: 75) == .selected("1:13 selected"))
        #expect(trimLabel(start: 2, end: 8.4, duration: 75) == .selected("0:06 selected"))
        #expect(trimLabel(start: 2, end: 8, duration: nil) == .hint)
    }

    @Test func clockMatchesElectronFormatTime() {
        #expect(trimClock(0) == "0:00")
        #expect(trimClock(9.6) == "0:10")
        #expect(trimClock(75) == "1:15")
        #expect(trimClock(3725) == "62:05")
        #expect(trimClock(-3) == "0:00")
        #expect(trimClock(.nan) == "0:00")
        #expect(trimClock(.infinity) == "0:00")
    }

    @Test func snippetIsSixTenthsFromTheHandle() {
        let r = TrimRange(start: 2, end: 8)
        #expect(snippetWindow(for: .start, in: r, duration: 12) == 2...2.6)
        #expect(snippetWindow(for: .end, in: r, duration: 12) == 8...8.6)
    }

    @Test func snippetIsClampedToTheSelectionOrTheFile() {
        // The start handle plays inside the selection; near its end, the window slides back.
        #expect(snippetWindow(for: .start, in: TrimRange(start: 2, end: 2.5), duration: 12) == 2...2.5)
        // The end handle plays the file; at the file's end it plays the last 0.6 s.
        let atEnd = snippetWindow(for: .end, in: TrimRange(start: 2, end: 12), duration: 12)
        #expect(atEnd.map { abs($0.lowerBound - 11.4) < 1e-9 && $0.upperBound == 12 } == true)
        #expect(snippetWindow(for: .end, in: TrimRange(start: 0, end: 0.3), duration: 0.3) == 0...0.3)
    }

    @Test func noSnippetWithoutAUsableDuration() {
        #expect(snippetWindow(for: .start, in: TrimRange(start: 0, end: 0), duration: 0) == nil)
        #expect(snippetWindow(for: .end, in: TrimRange(start: 0, end: 1), duration: .nan) == nil)
    }

    @Test func playbackResumesInsideTheSelectionElseRestartsAtItsStart() {
        let r = TrimRange(start: 2, end: 8)
        #expect(playbackStart(current: 5, in: r, resumable: true) == 5)
        #expect(playbackStart(current: 1, in: r, resumable: true) == 2)
        #expect(playbackStart(current: 8, in: r, resumable: true) == 2)
        #expect(playbackStart(current: 7.97, in: r, resumable: true) == 2) // stopped at the end (within 0.05 s)
        #expect(playbackStart(current: .nan, in: r, resumable: true) == 2)
    }

    @Test func aPositionASnippetLeftIsNotAResumePoint() {
        // The start handle's snippet stops at start + 0.6; Play must still start at the start.
        let r = TrimRange(start: 2, end: 8)
        #expect(playbackStart(current: 2.6, in: r, resumable: false) == 2)
        #expect(playbackStart(current: 5, in: r, resumable: false) == 2)
    }

    @Test func aHandleMovesByTheDragTranslationFromWhereItWasGrabbed() {
        // 800 pt for 12 s: 200 pt is 3 s.
        #expect(handleDragTarget(grabbedAt: 4, translationX: 200, width: 800, duration: 12) == 7)
        #expect(handleDragTarget(grabbedAt: 4, translationX: -200, width: 800, duration: 12) == 1)
    }

    @Test func aPressWithoutMovementDoesNotMoveTheHandle() {
        // Grabbing the tab off-centre is a press with no translation: nothing moves or plays.
        #expect(handleDragTarget(grabbedAt: 4, translationX: 0, width: 800, duration: 12) == nil)
        #expect(handleDragTarget(grabbedAt: 4, translationX: 50, width: 0, duration: 12) == nil)
        #expect(handleDragTarget(grabbedAt: 4, translationX: 50, width: 800, duration: .nan) == nil)
    }

    @Test func aFileShorterThanTheGapCannotBeTrimmed() {
        #expect(normalizedTrim(start: 0.1, end: 0.2, duration: 0.3) == Trim(start: nil, end: nil))
        #expect(normalizedTrim(start: 0.25, end: nil, duration: 0.3) == Trim(start: nil, end: nil))
        #expect(normalizedTrim(start: nil, end: 0.1, duration: 0.3) == Trim(start: nil, end: nil))
        #expect(trimLabel(start: 0.1, end: 0.2, duration: 0.3) == .hint)
    }
}
