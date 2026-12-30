import SwiftUI
import TranscriberCore

/// The slim bar a loaded file or link collapses to: name, subtitle, Change and ×.
struct LoadedBar: View {
    let model: AppModel
    let media: LoadedMedia

    private var locked: Bool { !canLoadMedia(model.state) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: media.isVideo ? "film" : "waveform").foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(media.name).font(.headline).lineLimit(1).truncationMode(.middle)
                if let subtitle = media.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Button("Change") { OpenAudioPanel.present(model) }
                .disabled(locked)
            Button { model.close() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .disabled(locked)
                .help("Close")
                .accessibilityLabel("Close file")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .opacity(model.state == .transcribing ? 0.6 : 1)
    }
}
