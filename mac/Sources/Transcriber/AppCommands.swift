import AppKit
import SwiftUI
import TranscriberCore
import UniformTypeIdentifiers

// The menu bar, mirroring src/main.js:86-167. Transcribe, Export and Copy follow
// CommandAvailability; Open Audio… is allowed whenever new media may be loaded. Unlike
// Electron's modal Settings overlay, the Settings window doesn't disable them.

extension Notification.Name {
    /// Posted by File → Export… (⌘S); the transcript toolbar opens its export menu.
    static let showExportMenu = Notification.Name("TranscriberShowExportMenu")
}

struct AppCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Transcriber") { AboutPanel.show() }
        }
        CommandGroup(replacing: .newItem) {
            Button("Open Audio…") { OpenAudioPanel.present(model) }
                .keyboardShortcut("o")
                .disabled(!canLoadMedia(model.state))
            Divider()
            Button("Transcribe") { Task { await model.transcribe() } }
                .keyboardShortcut(.return)
                .disabled(!model.commands.transcribe)
            Button("Export…") { NotificationCenter.default.post(name: .showExportMenu, object: nil) }
                .keyboardShortcut("s")
                .disabled(!model.commands.export)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Transcript") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(model.transcript, forType: .string)
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!model.commands.copy)
        }
        CommandGroup(replacing: .help) {
            Button("About Transcriber") { AboutPanel.show() }
            Button("whisper.cpp on GitHub") {
                NSWorkspace.shared.open(URL(string: "https://github.com/ggerganov/whisper.cpp")!)
            }
        }
    }
}

/// The Open Audio File dialog (File → Open Audio…, and the drop zone in Task 18).
@MainActor
enum OpenAudioPanel {
    /// The extensions in src/main.js:116.
    static let extensions = ["mp3", "mp4", "m4a", "wav", "ogg", "webm", "flac", "mov", "mkv",
                             "avi", "m4v", "wmv", "3gp", "ts"]

    static func present(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.title = "Open Audio File"
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await model.load(.file(url)) }
        }
    }
}
