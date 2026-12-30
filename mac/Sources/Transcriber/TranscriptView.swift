import SwiftUI
import TranscriberCore

/// The editable transcript with its stats footer. Edits go to `editTranscript`, which
/// debounces the history write itself.
struct TranscriptView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(spacing: 6) {
            TextEditor(text: Binding(get: { model.transcript }, set: { model.editTranscript($0) }))
                .font(.body)
                .scrollContentBackground(.hidden)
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
