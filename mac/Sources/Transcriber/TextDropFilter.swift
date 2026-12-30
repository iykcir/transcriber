import AppKit
import ObjectiveC

/// A focused text field or the transcript editor would take a dropped file and insert its
/// path. Electron blocks that (src/renderer.js:415-423): a file dropped anywhere loads.
/// Text views stop registering for file drags, so those drops fall through to the window's
/// drop handler in ContentView. Text and other drags are unaffected.
enum TextDropFilter {
    @MainActor private static var installed = false

    @MainActor static func install() {
        guard !installed else { return }
        installed = true
        let selector = #selector(getter: NSTextView.acceptableDragTypes)
        guard let method = class_getInstanceMethod(NSTextView.self, selector) else { return }
        typealias Getter = @convention(c) (AnyObject, Selector) -> [NSPasteboard.PasteboardType]
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let replacement: @convention(block) (AnyObject) -> [NSPasteboard.PasteboardType] = { view in
            original(view, selector).filter { !isFileType($0) }
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }

    static func isFileType(_ type: NSPasteboard.PasteboardType) -> Bool {
        let raw = type.rawValue
        return raw == NSPasteboard.PasteboardType.fileURL.rawValue
            || raw == "NSFilenamesPboardType"
            || raw.hasPrefix("dyn.") // the legacy file-url UTI
            || raw.lowercased().contains("promise")
    }
}
