import AVFoundation
import AVKit
import SwiftUI
import TranscriberCore

/// The video (video files only) above the trim waveform. Audio plays through a hidden player.
/// Shown once the waveform has arrived, as Electron shows #waveform-section.
struct MediaPreview: View {
    let model: AppModel
    @State private var preview = PreviewPlayer()

    private var url: URL? { model.media?.previewURL }

    var body: some View {
        VStack(spacing: 6) {
            if model.media?.isVideo == true, model.state != .transcribed, let player = preview.player {
                PlayerVideoView(player: player)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .transition(.identity)
            }
            WaveformTrimView(model: model, preview: preview)
        }
        .onAppear { preview.load(url) }
        .onChange(of: url) { _, url in preview.load(url) }
        .onDisappear { preview.unload() }
    }
}

/// Plays the preview URL (a local file, the YouTube preview WAV, or a remote stream): either
/// the trim selection, stopping at its end, or a short snippet at a dragged handle.
///
/// One AVPlayer per URL. A new URL, or `unload`, stops playback, removes the observers and
/// releases the player; `generation` drops callbacks that belong to a released player.
@MainActor
@Observable
final class PreviewPlayer {
    private(set) var player: AVPlayer?
    private(set) var isPlaying = false

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    /// The boundary observer that pauses at the selection's or snippet's end.
    @ObservationIgnored private var stopObserver: Any?
    @ObservationIgnored private var playingSelection = false

    func load(_ url: URL?) {
        guard url != self.url else { return }
        unload()
        guard let url else { return }
        self.url = url
        let player = AVPlayer(url: url)
        player.actionAtItemEnd = .pause
        let generation = self.generation
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let playing = player.timeControlStatus != .paused
            Task { @MainActor in
                guard let self, self.generation == generation else { return }
                self.isPlaying = playing
            }
        }
        self.player = player
    }

    func unload() {
        generation += 1
        statusObservation?.invalidate()
        statusObservation = nil
        removeStopObserver()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        url = nil
        isPlaying = false
        playingSelection = false
    }

    /// Plays the selection from where it paused (or its start), or pauses.
    func togglePlay(_ selection: TrimRange) {
        guard let player, player.currentItem != nil else { return }
        if player.timeControlStatus != .paused {
            player.pause()
            return
        }
        var range = selection
        // The player's own duration can be a little shorter than ffmpeg's.
        if let itemEnd = seconds(player.currentItem?.duration) {
            range.end = max(range.start, min(range.end, itemEnd))
        }
        play(from: playbackStart(current: player.currentTime().seconds, in: range), until: selection.end)
        playingSelection = true
    }

    /// Plays `window` once, as a handle is dragged.
    func playSnippet(_ window: ClosedRange<Double>) {
        guard player?.currentItem != nil else { return }
        play(from: window.lowerBound, until: window.upperBound)
        playingSelection = false
    }

    /// Moves the stop point when the selection changes during selection playback.
    func selectionChanged(_ selection: TrimRange) {
        guard playingSelection, let player, player.timeControlStatus != .paused else { return }
        if player.currentTime().seconds >= selection.end {
            player.pause()
        } else {
            setStop(at: selection.end)
        }
    }

    private func play(from start: Double, until stop: Double) {
        guard let player else { return }
        setStop(at: stop)
        let tolerance = CMTime(seconds: 0.02, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
        player.play()
    }

    private func setStop(at time: Double) {
        guard let player else { return }
        removeStopObserver()
        let generation = self.generation
        let at = NSValue(time: CMTime(seconds: time, preferredTimescale: 600))
        stopObserver = player.addBoundaryTimeObserver(forTimes: [at], queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.player?.pause()
            }
        }
    }

    private func removeStopObserver() {
        if let stopObserver { player?.removeTimeObserver(stopObserver) }
        stopObserver = nil
    }
}

private func seconds(_ time: CMTime?) -> Double? {
    guard let s = time?.seconds, s.isFinite, s > 0 else { return nil }
    return s
}

/// The video picture, without controls (Electron's <video> has none).
private struct PlayerVideoView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}
