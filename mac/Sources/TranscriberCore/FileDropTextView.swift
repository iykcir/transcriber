import AppKit

/// A text view that treats a dropped file as "load this file", not "insert its path"
/// (Electron blocks the insert: src/renderer.js:415-423). Used for the transcript editor and,
/// as the main window's field editor, for the link and Spelling hints fields. Any other drag
/// (text, a web link) is the stock text view's.
///
/// Filtering the registered drag types can't do this: a file URL also matches the URL types,
/// which have to stay for real link drags, so the decision is made on the pasteboard's contents.
///
/// This lives in TranscriberCore, not the app target, so the unit tests can reach it
/// (the app is an executable target the test target doesn't import).
public final class FileDropTextView: NSTextView {
    /// Called with the dropped file. The owner loads it (and shows the busy toast if it can't).
    public var onFileDrop: ((URL) -> Void)?

    /// Called with the new text after every change to the characters made in the view: typing,
    /// paste, drop, and also undo and redo, which change the storage without `didChangeText`
    /// (so `textDidChange` misses them). Not called for `replaceText`. Setting it makes the
    /// view its text storage's delegate.
    public var onTextEdited: ((String) -> Void)? {
        didSet { textStorage?.delegate = onTextEdited == nil ? nil : self }
    }

    /// True while `replaceText` sets the text, so that change isn't reported as an edit.
    private var replacing = false

    /// Sets the text from outside (a reopened recent, a translation) and forgets the typing
    /// before it. `string =` registers no undo of its own and leaves the old typing undoable,
    /// and replaying it against the new text throws or silently corrupts it.
    public func replaceText(_ text: String) {
        replacing = true
        defer { replacing = false }
        string = text
        breakUndoCoalescing()
        undoManager?.removeAllActions()
    }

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

extension FileDropTextView: @MainActor NSTextStorageDelegate {
    public func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                            range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters), !replacing else { return }
        onTextEdited?(textStorage.string)
    }
}

/// A single-line field for the link and Spelling hints. SwiftUI's own TextField supplies its
/// field editor through its cell, so neither the window delegate nor a subclass of the editor
/// can intervene; this field's cell hands out a `FileDropTextView` instead.
///
/// One editor per field rather than one shared: each field's `onFileDrop` and editing state stay
/// with it, and nothing needs reconfiguring when focus moves.
public final class FileDropTextField: NSTextField {
    public var onFileDrop: ((URL) -> Void)? {
        didSet { (cell as? FileDropFieldCell)?.editor.onFileDrop = onFileDrop }
    }
    /// True when the field becomes first responder, false when editing ends.
    public var onFocusChange: ((Bool) -> Void)?

    public override class var cellClass: AnyClass? {
        get { FileDropFieldCell.self }
        set {}
    }

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    public override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }
}

final class FileDropFieldCell: NSTextFieldCell {
    let editor: FileDropTextView = {
        let view = FileDropTextView(frame: .zero)
        view.isFieldEditor = true
        view.allowsUndo = true
        return view
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? { editor }
}
