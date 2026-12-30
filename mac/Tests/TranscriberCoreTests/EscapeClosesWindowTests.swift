import AppKit
import Testing
@testable import TranscriberCore

/// A focusable view that handles no keys itself, like SwiftUI's hosting view or a toggle.
private final class PlainView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

@MainActor
@Suite struct EscapeClosesWindowTests {
    /// A window whose focus is on a plain view inside it, as in the Settings window.
    private func window() -> (NSWindow, PlainView) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                         styleMask: [.titled, .closable], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        let view = PlainView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        w.contentView?.addSubview(view)
        w.makeFirstResponder(view)
        return (w, view)
    }

    private func closes(_ w: NSWindow, during body: () -> Void) -> Int {
        var count = 0
        let token = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                           object: w, queue: nil) { _ in
            MainActor.assumeIsolated { count += 1 }
        }
        body()
        NotificationCenter.default.removeObserver(token)
        return count
    }

    /// What Esc sends from the focused view: `cancelOperation:` up the responder chain.
    private func cancel(_ w: NSWindow) {
        (w.firstResponder ?? w).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    }

    private func escapeKey(_ w: NSWindow, modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: w.windowNumber, context: nil, characters: "\u{1b}",
                         charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    }

    @Test func escapeClosesTheWindow() {
        let (w, _) = window()
        EscapeClosesWindow.install(on: w)
        #expect(closes(w) { cancel(w) } == 1)
    }

    @Test func anUnhandledEscapeKeyDownClosesTheWindow() {
        let (w, view) = window()
        EscapeClosesWindow.install(on: w)
        #expect(closes(w) { view.keyDown(with: escapeKey(w)) } == 1)
    }

    @Test func otherKeysAndModifiedEscapeLeaveTheWindowOpen() {
        let (w, view) = window()
        EscapeClosesWindow.install(on: w)
        #expect(closes(w) { view.keyDown(with: escapeKey(w, modifiers: .command)) } == 0)
    }

    @Test func installingTwiceStillClosesOnce() {
        let (w, _) = window()
        EscapeClosesWindow.install(on: w)
        EscapeClosesWindow.install(on: w)
        #expect(closes(w) { cancel(w) } == 1)
    }

    @Test func withoutItEscapeLeavesTheWindowOpen() {
        let (w, _) = window()
        #expect(closes(w) { cancel(w) } == 0)
    }

    /// AppKit's own dialog behavior: a text field passes Esc on (a secure field has no
    /// completion to offer), so Esc while typing the API key closes Settings, and the field
    /// itself is left as it was.
    @Test func escapeWhileEditingAFieldClosesAndKeepsTheText() {
        let (w, _) = window()
        let field = NSSecureTextField(frame: NSRect(x: 10, y: 60, width: 200, height: 22))
        field.stringValue = "sk-ant-typed"
        w.contentView?.addSubview(field)
        EscapeClosesWindow.install(on: w)
        #expect(w.makeFirstResponder(field))
        #expect(w.firstResponder is NSTextView) // the field editor
        #expect(closes(w) { cancel(w) } == 1)
        #expect(field.stringValue == "sk-ant-typed")
    }

    @Test func escapeWithASheetOpenLeavesTheWindowOpen() {
        let (w, _) = window()
        EscapeClosesWindow.install(on: w)
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 50),
                             styleMask: [.titled], backing: .buffered, defer: true)
        sheet.isReleasedWhenClosed = false
        w.orderFront(nil)
        defer { w.orderOut(nil) }
        w.beginSheet(sheet, completionHandler: nil)
        defer { w.endSheet(sheet) }
        #expect(w.attachedSheet === sheet)
        #expect(closes(w) { cancel(w) } == 0)
    }
}
