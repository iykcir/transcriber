import SwiftUI
import TranscriberCore

/// Model, Language, the Translate toggle, Spelling hints and Transcribe.
struct ControlsBar: View {
    @Bindable var model: AppModel
    @FocusState private var hintsFocused: Bool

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
                TextField("Spelling hints…", text: $model.promptDraft)
                    .textFieldStyle(.roundedBorder)
                    .focused($hintsFocused)
                    .onSubmit { model.flushPrompt() }
                    .onChange(of: hintsFocused) { _, focused in if !focused { model.flushPrompt() } }
                    .onChange(of: model.promptDraft) { _, new in
                        if new.count > 600 { model.promptDraft = String(new.prefix(600)) }
                    }
                    .accessibilityLabel("Spelling hints")
                Button { Task { await model.transcribe() } } label: {
                    HStack(spacing: 6) { Text("Transcribe"); Text("⌘↩").font(.caption).opacity(0.7) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.commands.transcribe)
            }
            .disabled(running)
            if hintsFocused && !model.promptDraft.isEmpty {
                Text(spellingHintsHelp).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
