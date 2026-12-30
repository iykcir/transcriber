import AppKit
import Testing
@testable import TranscriberCore

/// A drag as the text view sees it: only the pasteboard matters.
private final class FakeDrag: NSObject, NSDraggingInfo {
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

@MainActor
@Suite struct FileDropTextViewTests {
    private func pasteboard(writing objects: [any NSPasteboardWriting]) -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("test-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects(objects)
        return pb
    }

    private func view() -> (FileDropTextView, () -> [URL]) {
        let tv = FileDropTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        tv.isEditable = true
        var dropped: [URL] = []
        tv.onFileDrop = { dropped.append($0) }
        return (tv, { dropped })
    }

    @Test func fileDropLoadsInsteadOfInserting() {
        let file = URL(fileURLWithPath: "/tmp/a.mp3")
        let drag = FakeDrag(pasteboard(writing: [file as NSURL]))
        let (tv, dropped) = view()
        #expect(tv.draggingEntered(drag) == .copy)
        #expect(tv.draggingUpdated(drag) == .copy)
        #expect(tv.performDragOperation(drag))
        #expect(dropped() == [file])
        #expect(tv.string == "")
    }

    @Test func linkDropStillInsertsText() {
        let link = URL(string: "https://example.com/a.mp3")!
        let drag = FakeDrag(pasteboard(writing: [link as NSURL]))
        let (tv, dropped) = view()
        _ = tv.draggingEntered(drag)
        _ = tv.performDragOperation(drag)
        #expect(dropped().isEmpty)
        #expect(tv.string.contains("https://example.com/a.mp3"))
    }

    @Test func plainTextDropStillInserts() {
        let drag = FakeDrag(pasteboard(writing: ["hello" as NSString]))
        let (tv, dropped) = view()
        _ = tv.performDragOperation(drag)
        #expect(dropped().isEmpty)
        #expect(tv.string == "hello")
    }

    /// The problem this class solves, kept as a check on the premise: a stock text view
    /// inserts a dropped file's URL as text.
    @Test func stockTextViewInsertsTheFileURL() {
        let drag = FakeDrag(pasteboard(writing: [URL(fileURLWithPath: "/tmp/a.mp3") as NSURL]))
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        tv.isEditable = true
        _ = tv.performDragOperation(drag)
        #expect(tv.string.contains("/tmp/a.mp3"))
    }
}
