import AppKit
import SwiftUI
import TranscriberCore

/// Above the transcript: Translate (Task 22 goes first), Summarize, Copy, Export.
struct TranscriptToolbar: View {
    let model: AppModel

    var body: some View {
        let buttons = toolbarButtons(state: model.state, summary: model.summaryCard)
        HStack(spacing: 8) {
            Spacer()
            // Task 22: the Translate button goes here.
            if buttons.showSummarize {
                Button {
                    Task { await model.summarize(model.lastChosenKind) }
                } label: { Label("Summarize", systemImage: "list.bullet") }
                .disabled(!buttons.summarizeEnabled)
                .help(buttons.summarizeHelp)
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.transcript, forType: .string)
            } label: { Label("Copy", systemImage: "doc.on.doc") }
            .disabled(!buttons.copyEnabled)
            .help("Copy (⌘⇧C)")
            ExportMenu(model: model).disabled(!buttons.exportEnabled)
        }
        .controlSize(.small)
        .frame(maxWidth: readingWidth)
        .frame(maxWidth: .infinity)
    }
}
