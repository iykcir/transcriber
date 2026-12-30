import AppKit
import SwiftUI
import TranscriberCore

/// The Export button. It pops up a native menu (arrow keys, Return, Esc and type-select
/// come with NSMenu); File → Export… (⌘S) pops up the same menu from the same spot.
struct ExportMenu: View {
    let model: AppModel
    @State private var anchor = MenuAnchor()

    var body: some View {
        // A Label, like the toolbar's other buttons, so the button gets the same height and
        // text size; the chevron sits after the title.
        Button { popUp() } label: { Label("Export", systemImage: "chevron.down") }
        .labelStyle(TrailingIconLabelStyle())
        .buttonStyle(.borderedProminent)
        .help("Export (⌘S)")
        .background(MenuAnchorView(anchor: anchor))
        .onReceive(NotificationCenter.default.publisher(for: .showExportMenu)) { _ in
            if model.commands.export { popUp() }
        }
    }

    private func popUp() {
        guard let view = anchor.view else { return }
        let target = ExportMenuTarget { ExportPanel.present(model, format: $0) }
        let menu = NSMenu()
        for format in ExportFormat.allCases {
            let item = NSMenuItem(title: format.menuLabel, action: #selector(ExportMenuTarget.pick(_:)), keyEquivalent: "")
            item.target = target
            item.representedObject = format.rawValue
            menu.addItem(item)
        }
        // Blocks until the menu closes, so `target` outlives its use.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.height + 4 : -4), in: view)
        withExtendedLifetime(target) {}
    }
}

/// Title first, then the icon (a menu's chevron).
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon
        }
    }
}

@MainActor
private final class MenuAnchor {
    weak var view: NSView?
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

@MainActor
private final class ExportMenuTarget: NSObject {
    let handler: (ExportFormat) -> Void
    init(handler: @escaping (ExportFormat) -> Void) { self.handler = handler }
    @objc func pick(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let format = ExportFormat(rawValue: raw) { handler(format) }
    }
}

/// The save panel and the write, shared by the menu.
@MainActor
enum ExportPanel {
    static func present(_ model: AppModel, format: ExportFormat) {
        guard model.commands.export else { return }
        let transcript = model.transcript
        let title = model.media?.fileName ?? "transcript"
        let summary = exportSummary(model.summaries, shown: model.summaryShown)
        let panel = NSSavePanel()
        panel.title = format.panelTitle
        panel.nameFieldStringValue = format.defaultFileName(for: title)
        panel.allowedContentTypes = [format.contentType]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            // DOCX shells out to zip; keep the main actor free.
            Task {
                do {
                    try await Task.detached {
                        try writeExport(format, transcript: transcript, title: title, summary: summary, to: url)
                    }.value
                    model.showToast("Saved as \(format.savedLabel)")
                } catch {
                    model.errorMessage = (error as? LocalizedError)?.errorDescription ?? "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }
}
