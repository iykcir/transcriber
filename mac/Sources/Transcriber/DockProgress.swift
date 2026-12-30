import AppKit
import Observation
import TranscriberCore

/// A progress bar over the Dock icon while a transcription runs
/// (Electron's `setProgressBar`).
@MainActor
final class DockProgress {
    private var bar: DockProgressView?

    /// Follows the model's state and progress for the life of the app.
    func track(_ model: AppModel) {
        withObservationTracking {
            show(model.state == .transcribing ? model.progressFraction : nil)
        } onChange: { [weak self] in
            Task { @MainActor in self?.track(model) }
        }
    }

    /// nil removes the bar.
    func show(_ fraction: Double?) {
        let tile = NSApp.dockTile
        guard let fraction else {
            if bar != nil {
                bar = nil
                tile.contentView = nil
                tile.display()
            }
            return
        }
        let view = bar ?? DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
        if bar == nil {
            bar = view
            tile.contentView = view
        }
        guard view.fraction != fraction else { return }
        view.fraction = fraction
        tile.display()
    }
}

private final class DockProgressView: NSView {
    var fraction: Double = 0

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let inset = bounds.width * 0.1
        let height = bounds.height * 0.1
        let track = NSRect(x: inset, y: bounds.height * 0.08, width: bounds.width - inset * 2, height: height)
        let radius = height / 2
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        let inner = track.insetBy(dx: 2, dy: 2)
        let filled = NSRect(x: inner.minX, y: inner.minY,
                            width: max(inner.height, inner.width * min(max(fraction, 0), 1)), height: inner.height)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }
}
