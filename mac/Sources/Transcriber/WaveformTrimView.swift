import SwiftUI
import TranscriberCore

/// The waveform with its trim handles, play button and time labels (src/renderer.js
/// "Waveform Trim"). The math lives in TrimLogic; this view only draws and forwards drags.
struct WaveformTrimView: View {
    let model: AppModel
    let preview: PreviewPlayer
    /// The handle position the last snippet played from, so a drag that doesn't move it stays quiet.
    @State private var snippetFrom: Double?
    /// The handle's time when the current drag began; the drag's translation moves it from there.
    @State private var grabbedAt: Double?
    /// Drawn on top, so two handles pushed together can always be pulled apart again.
    @State private var lastDragged: TrimHandle = .end
    @Environment(\.colorScheme) private var colorScheme

    private var duration: Double? { usableDuration(model.media?.waveform?.duration) }
    private var range: TrimRange { resolvedTrim(start: model.start, end: model.end, duration: duration ?? 0) }
    private var trimmed: Bool { model.start != nil || model.end != nil }
    private var folded: Bool { model.state == .transcribed }
    private var running: Bool { model.state == .transcribing }
    private var handlesEnabled: Bool { model.state == .loaded && duration != nil }
    /// Electron's --accent-soft: 0.14 in light mode, 0.22 in dark.
    private var accentSoft: Color { .accentColor.opacity(colorScheme == .dark ? 0.22 : 0.14) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                playButton
                waveform.frame(height: folded ? 16 : 56)
            }
            // Hidden at once, as in Electron: fading out, they would overlap the transcript toolbar.
            if !folded { times.transition(.identity) }
        }
        .animation(.easeOut(duration: 0.2), value: folded)
        .onChange(of: model.end) { preview.selectionChanged(range) }
    }

    private var playButton: some View {
        Button { preview.togglePlay(range) } label: {
            Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 9))
                .frame(width: 26, height: 26)
                .background(Color.primary.opacity(0.06), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(preview.player == nil || duration == nil)
        .help("Preview selection")
        .accessibilityLabel("Play/pause preview")
    }

    private var waveform: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let d = duration ?? 0
            let startX = trimX(forTime: range.start, width: width, duration: d)
            let endX = trimX(forTime: range.end, width: width, duration: d)
            let peaks = duration == nil ? [] : model.media?.waveform?.peaks ?? []
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    Color.primary.opacity(0.05)
                    // Tinted only once trimmed: untrimmed, the whole clip is simply "in".
                    if trimmed { band(from: startX, to: endX) }
                    if running, let sweep = sweepTime(segments: model.liveSegments, start: model.start,
                                                      end: model.end, duration: duration) {
                        let sweepX = trimX(forTime: sweep, width: width, duration: d)
                        band(from: startX, to: sweepX)
                            .overlay(alignment: .trailing) { Color.accentColor.frame(width: 2) }
                            .animation(.easeOut(duration: 0.4), value: sweepX)
                    }
                    // The bars are drawn once per size; dragging only moves the accent mask.
                    PeaksCanvas(peaks: peaks, color: .secondary).opacity(0.35)
                    PeaksCanvas(peaks: peaks, color: .accentColor)
                        .mask(alignment: .topLeading) { band(from: startX, to: endX, fill: .black) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                if !folded {
                    Group {
                        handle(.start, x: startX, width: width, height: geo.size.height)
                        handle(.end, x: endX, width: width, height: geo.size.height)
                    }
                    .transition(.identity)
                }
            }
            .coordinateSpace(.named(waveformSpace))
        }
    }

    private func band(from x0: Double, to x1: Double, fill: Color? = nil) -> some View {
        (fill ?? accentSoft).frame(width: max(0, x1 - x0)).offset(x: x0)
    }

    private func handle(_ which: TrimHandle, x: Double, width: Double, height: Double) -> some View {
        let isStart = which == .start
        return TrimHandleView()
            .frame(width: 18, height: height + 6)
            .contentShape(Rectangle())
            .position(x: x, y: height / 2)
            .zIndex(which == lastDragged ? 1 : 0)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(waveformSpace))
                .onChanged { drag(which, translationX: $0.translation.width, width: width) }
                .onEnded { _ in
                    snippetFrom = nil
                    grabbedAt = nil
                })
            .pointerStyle(.columnResize)
            .opacity(running ? 0.5 : 1)
            .allowsHitTesting(handlesEnabled)
            .help(isStart ? "Drag to set where transcription starts" : "Drag to set where transcription ends")
            .accessibilityElement()
            .accessibilityLabel(isStart ? "Trim start" : "Trim end")
            .accessibilityValue(trimClock(isStart ? range.start : range.end))
            .accessibilityAdjustableAction { direction in
                guard handlesEnabled else { return }
                let step = direction == .increment ? nudgeStep : -nudgeStep
                move(which, to: (isStart ? range.start : range.end) + step)
            }
    }

    private var times: some View {
        HStack {
            Text(trimClock(range.start))
            Spacer()
            switch trimLabel(start: model.start, end: model.end, duration: duration) {
            case .hint:
                // The hint is for before the run, not during it.
                Text(trimHint).opacity(running ? 0 : 1)
            case .selected(let label):
                HStack(spacing: 6) {
                    Text(label)
                    if !running {
                        Button("Reset") { model.setTrim(start: nil, end: nil) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
            Spacer()
            Text(trimClock(range.end))
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.leading, 34) // line the times up with the waveform, not the play button
    }

    /// Moves the handle by the drag's translation from where it was grabbed, so a press, or
    /// grabbing the tab off-centre, moves nothing (Electron moves only on mousemove).
    private func drag(_ which: TrimHandle, translationX dx: Double, width: Double) {
        guard handlesEnabled, let d = duration else { return }
        if grabbedAt == nil {
            grabbedAt = which == .start ? range.start : range.end
            lastDragged = which
        }
        guard let grab = grabbedAt,
              let t = handleDragTarget(grabbedAt: grab, translationX: dx, width: width, duration: d) else { return }
        move(which, to: t)
    }

    /// Moves a handle and plays a snippet from where it lands.
    private func move(_ which: TrimHandle, to t: Double) {
        guard let d = duration else { return }
        let moved = movedHandle(which, to: t, in: range, duration: d)
        model.setTrim(start: moved.start, end: moved.end)
        let now = range
        let at = which == .start ? now.start : now.end
        guard at != snippetFrom, let window = snippetWindow(for: which, in: now, duration: d) else { return }
        snippetFrom = at
        preview.playSnippet(window)
    }
}

private let waveformSpace = "waveform"
/// How far the accessibility increment and decrement actions move a handle.
private let nudgeStep = 0.5

/// The peaks as bars, mirrored around the middle (Electron's drawWaveform). Its inputs don't
/// change while a handle is dragged, so SwiftUI keeps the drawn layer.
private struct PeaksCanvas: View, Equatable {
    let peaks: [Double]
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty, size.width > 0 else { return }
            let mid = size.height / 2
            let barWidth = size.width / CGFloat(peaks.count)
            var path = Path()
            for (i, p) in peaks.enumerated() {
                let h = max(1, CGFloat(p.isFinite ? p : 0) * mid)
                path.addRect(CGRect(x: CGFloat(i) * barWidth, y: mid - h, width: max(1, barWidth - 1), height: h * 2))
            }
            context.fill(path, with: .color(color))
        }
        .accessibilityHidden(true)
    }
}

/// A thin edge line plus a grabbable tab with two grip lines.
private struct TrimHandleView: View {
    @State private var hovering = false

    var body: some View {
        ZStack {
            Color.accentColor.frame(width: 2).clipShape(RoundedRectangle(cornerRadius: 1))
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.accentColor)
                .frame(width: 10, height: 26)
                .overlay {
                    HStack(spacing: 2) {
                        Color.white.opacity(0.85).frame(width: 1, height: 12)
                        Color.white.opacity(0.85).frame(width: 1, height: 12)
                    }
                }
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 1)
                .scaleEffect(hovering ? 1.12 : 1)
                .animation(.easeOut(duration: 0.15), value: hovering)
        }
        .onHover { hovering = $0 }
    }
}
