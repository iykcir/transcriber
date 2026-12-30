import AppKit
import SwiftUI
import TranscriberCore

/// A rounded single-line text field (the link field and Spelling hints) that loads a dropped
/// file instead of inserting its path. SwiftUI's TextField can't do this: its cell supplies
/// its own field editor, so this wraps `FileDropTextField`, whose cell supplies ours.
struct DropTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var accessibilityLabel: String
    var maxLength: Int?
    var onSubmit: () -> Void = {}
    var onFocusChange: (Bool) -> Void = { _ in }
    let onFileDrop: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FileDropTextField {
        let field = FileDropTextField()
        field.placeholderString = placeholder
        field.isEditable = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.lineBreakMode = .byTruncatingTail
        field.setAccessibilityLabel(accessibilityLabel)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit)
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: FileDropTextField, context: Context) {
        context.coordinator.parent = self
        field.onFileDrop = onFileDrop
        field.onFocusChange = onFocusChange
        if field.stringValue != text { field.stringValue = text }
        // Follow SwiftUI's control size, so the field matches the buttons beside it.
        let size = NSControl.ControlSize(context.environment.controlSize)
        if field.controlSize != size {
            field.controlSize = size
            field.font = .systemFont(ofSize: NSFont.systemFontSize(for: size))
            field.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FileDropTextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 200, height: nsView.intrinsicContentSize.height)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: DropTextField
        init(_ parent: DropTextField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            var value = field.stringValue
            if let max = parent.maxLength, value.count > max {
                value = String(value.prefix(max))
                field.stringValue = value
            }
            parent.text = value
        }

        @objc func submit() { parent.onSubmit() }
    }
}

private extension NSControl.ControlSize {
    init(_ size: SwiftUI.ControlSize) {
        switch size {
        case .mini: self = .mini
        case .small: self = .small
        case .large, .extraLarge: self = .large
        default: self = .regular
        }
    }
}
