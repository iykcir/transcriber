import SwiftUI
import TranscriberCore

/// The empty state: click to browse, plus the link field. Dropping works anywhere in
/// the window (see ContentView). Recording buttons (Task 20) go in the row above the link field.
struct DropZoneView: View {
    let model: AppModel
    @State private var link = ""
    let targeted: Bool

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Color.accentColor)
                Text("Drop audio or video, or click to browse").font(.headline)
                Text("MP3, MP4, M4A, WAV, MOV, MKV, FLAC and more")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            // Not hit-testable, so a click on the icon or text reaches the zone's tap handler.
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Drop audio or video, or click to browse")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { OpenAudioPanel.present(model) }

            // Task 20: Record mic / System audio chips go here.
            HStack {
                DropTextField(placeholder: "Paste a link…", text: $link,
                              accessibilityLabel: "Audio or video link", onSubmit: load,
                              onFileDrop: { url in Task { await model.load(.file(url)) } })
                Button("Load", action: load).disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .frame(maxWidth: 420)
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 190)
        // The whole zone opens the file dialog; the link field and buttons take their own clicks.
        .background(
            Color.clear.contentShape(Rectangle()).onTapGesture { OpenAudioPanel.present(model) })
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.4),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .background(targeted ? Color.accentColor.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: 14)))
    }

    private func load() {
        let text = link
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        link = ""
        Task { await model.loadLink(text) }
    }
}
