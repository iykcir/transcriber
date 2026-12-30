import AppKit
import Testing
@testable import TranscriberCore

@MainActor
@Suite struct FileDropTextFieldTests {
    private func focusedField() -> (NSWindow, FileDropTextField) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let field = FileDropTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        field.isEditable = true
        window.contentView?.addSubview(field)
        _ = window.makeFirstResponder(field)
        return (window, field)
    }

    @Test func focusedFieldUsesTheFileDropEditor() {
        let (window, field) = focusedField()
        _ = window
        #expect(field.currentEditor() is FileDropTextView)
    }

    @Test func aFileDroppedOnTheFocusedFieldLoadsAndInsertsNothing() throws {
        let (_, field) = focusedField()
        var dropped: [URL] = []
        field.onFileDrop = { dropped.append($0) }
        let editor = try #require(field.currentEditor() as? FileDropTextView)
        let file = URL(fileURLWithPath: "/tmp/a.mp3")
        let pb = NSPasteboard(name: NSPasteboard.Name("field-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([file as NSURL])
        let drag = FakeFieldDrag(pb)
        #expect(editor.draggingEntered(drag) == .copy)
        #expect(editor.performDragOperation(drag))
        #expect(dropped == [file])
        #expect(editor.string == "")
    }

    @Test func focusIsReported() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let field = FileDropTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        window.contentView?.addSubview(field)
        var events: [Bool] = []
        field.onFocusChange = { events.append($0) }
        _ = window.makeFirstResponder(field)
        #expect(events == [true])
        _ = window.makeFirstResponder(nil)
        #expect(events == [true, false])
    }
}

private final class FakeFieldDrag: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    init(_ pasteboard: NSPasteboard) { self.pasteboard = pasteboard }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .every }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}
