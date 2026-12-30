import AppKit
import SwiftUI
import TranscriberCore

/// The editable transcript with its stats footer. Edits go to `editTranscript`, which
/// debounces the history write itself.
struct TranscriptView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            // Read-only while translating, so typing can't be overwritten by the translation.
            TranscriptEditor(text: Binding(get: { model.transcript }, set: { model.editTranscript($0) }),
                             editable: !model.translating,
                             onFileDrop: { url in Task { await model.load(.file(url)) } })
                .padding(8)
                .background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Transcript")
            Text(transcriptStats(model.transcript, duration: model.media?.waveform?.duration,
                            start: model.start, end: model.end))
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: readingWidth)
        .frame(maxWidth: .infinity)
    }
}

/// The editable transcript: a text view that loads a dropped file instead of inserting its path.
private struct TranscriptEditor: NSViewRepresentable {
    @Binding var text: String
    let editable: Bool
    let onFileDrop: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        // Sized to the scroll view's content area (Apple's recipe for a scrolling text view): the
        // width autoresizing keeps any initial difference, so a wider text view laid lines out
        // past the visible edge.
        let contentSize = scroll.contentSize
        let textView = FileDropTextView(frame: NSRect(origin: .zero, size: contentSize))
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .preferredFont(forTextStyle: .body)
        textView.drawsBackground = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.setAccessibilityLabel("Transcript")
        textView.string = text
        // Edits are reported from the text storage, so undo and redo (which skip
        // `textDidChange`) reach the model too; `replaceText` from the model isn't echoed back.
        // Set after the initial text, so that isn't reported as an edit either.
        textView.onTextEdited = { [coordinator = context.coordinator] text in coordinator.parent.text = text }
        scroll.documentView = textView
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? FileDropTextView else { return }
        textView.onFileDrop = onFileDrop
        if textView.isEditable != editable { textView.isEditable = editable }
        // Only when it differs (a reopened recent, a translation): setting it moves the caret.
        if textView.string != text { textView.replaceText(text) }
    }

    @MainActor
    final class Coordinator {
        var parent: TranscriptEditor
        init(_ parent: TranscriptEditor) { self.parent = parent }
    }
}
