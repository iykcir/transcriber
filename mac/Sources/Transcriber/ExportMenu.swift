import AppKit
import SwiftUI
import TranscriberCore

/// The Export button and its format list. File → Export… (⌘S) opens the same list.
struct ExportMenu: View {
    let model: AppModel
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) { Text("Export"); Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)) }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .help("Export (⌘S)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Button {
                        open = false
                        ExportPanel.present(model, format: format)
                    } label: {
                        HStack {
                            Text(format.menuTitle)
                            Spacer()
                            Text(".\(format.ext)").foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
            .frame(width: 190).padding(.vertical, 4)
        }
        .onReceive(NotificationCenter.default.publisher(for: .showExportMenu)) { _ in
            if model.commands.export { open = true }
        }
    }
}

/// The save panel and the write, shared by the menu list.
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
                } catch {
                    model.errorMessage = (error as? LocalizedError)?.errorDescription ?? "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }
}
