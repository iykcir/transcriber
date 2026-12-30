import Foundation

// The math behind the trim waveform, kept out of the views so it can be tested.
// Times are seconds into the file; `nil` start/end mean the file's own ends.

/// The handles never get closer than this.
public let minimumTrimGap: Double = 0.5
/// How much plays when a handle is dragged.
public let snippetLength: Double = 0.6
/// The trim label until a trim is set (src/renderer.js updateHandles).
public let trimHint = "Drag the handles to transcribe just part"
/// A handle this close to the file's end counts as at the end (Electron's isTrimmed).
let trimTolerance: Double = 0.05

/// The duration when it can be drawn and divided by: finite and positive.
public func usableDuration(_ duration: Double?) -> Double? {
    guard let duration, duration.isFinite, duration > 0 else { return nil }
    return duration
}

/// A selection with both ends filled in.
public struct TrimRange: Equatable, Sendable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

/// What AppModel stores: nil where the selection reaches the file's end.
public struct Trim: Equatable, Sendable {
    public var start: Double?
    public var end: Double?

    public init(start: Double?, end: Double?) {
        self.start = start
        self.end = end
    }
}

public enum TrimHandle: Sendable {
    case start, end
}

private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
    min(max(v, lo), hi)
}

/// The selection with nil ends filled in, clamped into the file.
public func resolvedTrim(start: Double?, end: Double?, duration: Double) -> TrimRange {
    let d = usableDuration(duration) ?? 0
    return TrimRange(start: clamp(start ?? 0, 0, d), end: clamp(end ?? d, 0, d))
}

/// The selection after dragging one handle to `t`: inside 0…duration, at least
/// `minimumTrimGap` from the other handle. Without a usable duration nothing moves.
public func movedHandle(_ handle: TrimHandle, to t: Double, in r: TrimRange, duration: Double) -> TrimRange {
    guard let d = usableDuration(duration), t.isFinite else { return r }
    switch handle {
    case .start:
        return TrimRange(start: clamp(t, 0, max(0, r.end - minimumTrimGap)), end: r.end)
    case .end:
        return TrimRange(start: r.start, end: clamp(t, min(d, r.start + minimumTrimGap), d))
    }
}

/// Clamps a selection into the file, keeps the gap, and drops ends that reach the file's
/// ends, so a full-file selection is `nil`/`nil` and no trim is passed.
public func normalizedTrim(start: Double?, end: Double?, duration: Double?) -> Trim {
    guard let d = usableDuration(duration) else { return Trim(start: nil, end: nil) }
    let s = clamp(start ?? 0, 0, max(0, d - minimumTrimGap))
    let e = clamp(end ?? d, min(d, s + minimumTrimGap), d)
    return Trim(start: s > trimTolerance ? s : nil, end: e < d - trimTolerance ? e : nil)
}

/// Where a dragged handle goes: the time it was grabbed at, moved by the drag's translation.
/// nil when there's no movement (a press, or grabbing the tab off-centre) or no usable size,
/// so nothing moves, no trim is set and no snippet plays.
public func handleDragTarget(grabbedAt t: Double, translationX dx: Double, width: Double, duration: Double) -> Double? {
    guard dx != 0, dx.isFinite, width > 0, let d = usableDuration(duration) else { return nil }
    return t + dx / width * d
}

/// The time under `x` in a waveform `width` points wide.
public func trimTime(atX x: Double, width: Double, duration: Double) -> Double {
    guard let d = usableDuration(duration), width > 0, x.isFinite else { return 0 }
    return clamp(x / width, 0, 1) * d
}

/// Where time `t` sits in a waveform `width` points wide.
public func trimX(forTime t: Double, width: Double, duration: Double) -> Double {
    guard let d = usableDuration(duration), width > 0, t.isFinite else { return 0 }
    return clamp(t / d, 0, 1) * width
}

/// Where whisper has got while transcribing: segment times are relative to the trimmed
/// audio, so the last segment's end is offset by the trim start, then kept in the selection.
public func sweepTime(segments: [Segment], start: Double?, end: Double?, duration: Double?) -> Double? {
    guard let last = segments.last, let d = usableDuration(duration), last.end.isFinite else { return nil }
    let r = resolvedTrim(start: start, end: end, duration: d)
    return clamp(r.start + last.end, r.start, r.end)
}

public enum TrimLabel: Equatable, Sendable {
    /// `trimHint`, with no Reset.
    case hint
    /// "1:13 selected", with Reset.
    case selected(String)
}

public func trimLabel(start: Double?, end: Double?, duration: Double?) -> TrimLabel {
    guard let d = usableDuration(duration) else { return .hint }
    let trim = normalizedTrim(start: start, end: end, duration: d)
    guard trim.start != nil || trim.end != nil else { return .hint }
    let r = resolvedTrim(start: trim.start, end: trim.end, duration: d)
    return .selected("\(trimClock(r.end - r.start)) selected")
}

/// Electron's formatTime: whole seconds, rounded, as m:ss (minutes are not split into hours).
public func trimClock(_ sec: Double) -> String {
    guard sec.isFinite else { return "0:00" }
    let total = Int(max(0, sec.rounded()))
    let s = total % 60
    return "\(total / 60):\(s < 10 ? "0" : "")\(s)"
}

/// What plays while a handle is dragged: `snippetLength` from the handle. The start handle
/// plays inside the selection, the end handle plays the file; near the bound's end the window
/// slides back so it still plays as much as fits.
public func snippetWindow(for handle: TrimHandle, in r: TrimRange, duration: Double) -> ClosedRange<Double>? {
    guard let d = usableDuration(duration) else { return nil }
    let (t, lo, hi) = switch handle {
    case .start: (r.start, r.start, r.end)
    case .end: (r.end, 0.0, d)
    }
    guard hi > lo else { return nil }
    let from = clamp(min(t, hi - snippetLength), lo, hi)
    return from...min(hi, from + snippetLength)
}

/// Play resumes where selection playback paused (`resumable`) if that is inside the selection;
/// otherwise, after a snippet or once it has stopped at the end, it starts over at the start.
public func playbackStart(current: Double, in r: TrimRange, resumable: Bool) -> Double {
    guard resumable, current.isFinite, current >= r.start, current < r.end - trimTolerance else { return r.start }
    return current
}
