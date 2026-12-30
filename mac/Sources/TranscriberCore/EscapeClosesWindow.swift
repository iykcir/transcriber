import AppKit
import ObjectiveC

/// Esc closes the window, as Esc closed Electron's Settings overlay (src/renderer.js:1287-1299).
///
/// It joins the responder chain just before the window (the window answers `cancelOperation:`
/// itself and never passes it on), so it only sees an Esc nothing nearer took:
/// - a text field passes Esc on, as in any AppKit dialog, so Esc while typing the API key
///   closes Settings and leaves the field as it was;
/// - a sheet (the "Turn off history?" alert) is its own window and gets the Esc; while one is
///   attached this leaves the window alone.
/// Installed on one window only, so other windows are unaffected.
@MainActor
public final class EscapeClosesWindow: NSResponder {
    private weak var window: NSWindow?
    nonisolated(unsafe) private static var key: UInt8 = 0
    private static let escapeKeyCode: UInt16 = 53

    /// Idempotent: a window gets at most one.
    public static func install(on window: NSWindow) {
        guard objc_getAssociatedObject(window, &key) == nil,
              var link: NSResponder = window.contentView else { return }
        // contentView → … (SwiftUI's hosting controller) → window: insert before the window.
        while let next = link.nextResponder, next !== window { link = next }
        let closer = EscapeClosesWindow()
        closer.window = window
        closer.nextResponder = link.nextResponder
        link.nextResponder = closer
        // The chain doesn't retain its members.
        objc_setAssociatedObject(window, &key, closer, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    public override func cancelOperation(_ sender: Any?) {
        guard let window, window.attachedSheet == nil else { return }
        window.performClose(sender)
    }

    /// A view that doesn't interpret keys (a focused toggle) passes Esc up as a plain keyDown.
    public override func keyDown(with event: NSEvent) {
        if event.keyCode == Self.escapeKeyCode, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            cancelOperation(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}
