import SwiftUI
import TranscriberCore

/// The Settings window (⌘,). Copy and groups from src/index.html, as amended by
/// "UI changes since the UI spec". Every change saves at once.
struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var keyInput = ""
    @State private var keyError: String?

    var body: some View {
        Form {
            Section("Transcripts") {
                Toggle("Include timestamps", isOn: $model.settings.timestamps)
                Toggle("Remove filler words (uh, um)", isOn: $model.settings.removeFillers)
                Toggle("Keep recent transcripts on this Mac", isOn: $model.settings.keepHistory)
            }

            Section("Summaries") {
                LabeledContent("Anthropic API key") {
                    if model.hasAPIKey {
                        HStack {
                            Text("Key saved").foregroundStyle(.secondary)
                            Button("Remove") { model.removeAPIKey() }
                        }
                    } else {
                        HStack {
                            SecureField("Anthropic API key", text: $keyInput, prompt: Text("sk-ant-…"))
                                .labelsHidden()
                                .frame(width: 200)
                                .onSubmit(saveKey)
                            Button("Save key", action: saveKey)
                        }
                    }
                }
                if let keyError {
                    Text(keyError).font(.callout).foregroundStyle(.red)
                }
                Text("Summaries send the transcript text to Anthropic. Get a key at console.anthropic.com.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("Summarize automatically after transcribing", isOn: autoSummarize)
                    .disabled(!model.hasAPIKey)
                Picker("Make", selection: $model.settings.autoSummarizeKind) {
                    Text("Overview").tag(SummaryKind.overview)
                    Text("Notes").tag(SummaryKind.notes)
                }
                .disabled(!(model.hasAPIKey && model.settings.autoSummarize))
            }

            Section("App") {
                Toggle("Check for updates on launch", isOn: $model.settings.checkUpdates)
            }

            Text("Models are downloaded the first time you use them and kept on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.settingsOpen = true }
        .onDisappear {
            model.settingsOpen = false
            keyInput = ""
            keyError = nil
        }
    }

    /// Shown off without a key, as in Electron; the saved preference is kept.
    private var autoSummarize: Binding<Bool> {
        Binding(
            get: { model.hasAPIKey && model.settings.autoSummarize },
            set: { model.settings.autoSummarize = $0 })
    }

    private func saveKey() {
        keyError = model.saveAPIKey(keyInput)
        if keyError == nil { keyInput = "" }
    }
}
