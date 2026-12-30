import AppKit

/// A text view that treats a dropped file as "load this file", not "insert its path"
/// (Electron blocks the insert: src/renderer.js:415-423). Used for the transcript editor and,
/// as the main window's field editor, for the link and Spelling hints fields. Any other drag
/// (text, a web link) is the stock text view's.
///
/// Filtering the registered drag types can't do this: a file URL also matches the URL types,
/// which have to stay for real link drags, so the decision is made on the pasteboard's contents.
public final class FileDropTextView: NSTextView {
    /// Called with the dropped file. The owner loads it (and shows the busy toast if it can't).
    public var onFileDrop: ((URL) -> Void)?

    private func droppedFile(_ info: NSDraggingInfo) -> URL? {
        let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return droppedFileURL(from: urls ?? [])
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        droppedFile(sender) != nil ? .copy : super.draggingEntered(sender)
    }

    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        droppedFile(sender) != nil ? .copy : super.draggingUpdated(sender)
    }

    public override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        droppedFile(sender) != nil ? true : super.prepareForDragOperation(sender)
    }

    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let url = droppedFile(sender) else { return super.performDragOperation(sender) }
        onFileDrop?(url)
        return true
    }
}
