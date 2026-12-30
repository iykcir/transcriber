import SwiftUI
import TranscriberCore

/// Model, Language, the Translate toggle, Spelling hints and Transcribe.
struct ControlsBar: View {
    @Bindable var model: AppModel
    @State private var hintsFocused = false

    private var running: Bool { model.state == .transcribing }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Picker("Model", selection: $model.settings.model) {
                    ForEach(WhisperModel.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .labelsHidden().fixedSize()
                .help("Whisper model: bigger is more accurate but slower. Each downloads once, on first use.")
                Picker("Language", selection: $model.settings.language) {
                    ForEach(supportedLanguages, id: \.code) { Text($0.name).tag($0.code) }
                }
                .labelsHidden().fixedSize()
                .help("Spoken language")
                Toggle("Translate to English", isOn: $model.settings.translate)
                    .toggleStyle(.checkbox)
                    .help("Have Whisper translate the speech into English as it transcribes")
                DropTextField(placeholder: "Spelling hints…", text: $model.promptDraft,
                              accessibilityLabel: "Spelling hints", maxLength: 600,
                              onSubmit: { model.flushPrompt() },
                              onFocusChange: { focused in
                                  hintsFocused = focused
                                  if !focused { model.flushPrompt() }
                              },
                              onFileDrop: { url in Task { await model.load(.file(url)) } })
                // The shortcut is in the tooltip and the File menu, as in other Mac apps.
                Button("Transcribe") { Task { await model.transcribe() } }
                .buttonStyle(.borderedProminent)
                .help("Transcribe (⌘↩)")
                .disabled(!model.commands.transcribe)
            }
            .disabled(running)
            if hintsFocused && !model.promptDraft.isEmpty {
                Text(spellingHintsHelp).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
