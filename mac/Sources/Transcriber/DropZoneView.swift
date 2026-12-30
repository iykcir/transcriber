import SwiftUI
import TranscriberCore

/// The empty state: click to browse, plus the input row (Record mic, System audio, the link
/// field). Dropping works anywhere in the window (see ContentView). While recording, the
/// recording panel replaces the zone's content (src/renderer.js:207-217).
struct DropZoneView: View {
    let model: AppModel
    @State private var link = ""
    let targeted: Bool

    var body: some View {
        Group {
            if let panel = model.recordingPanel {
                RecordingPanelView(panel: panel,
                                   stop: { Task { await model.stopRecording() } },
                                   cancel: { Task { await model.cancelRecording() } })
            } else {
                idleContent
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 190)
        // The whole zone opens the file dialog (not while recording); the input row's
        // controls take their own clicks.
        .background(
            Color.clear.contentShape(Rectangle()).onTapGesture {
                if model.state == .empty { OpenAudioPanel.present(model) }
            })
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.4),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .background(targeted ? Color.accentColor.opacity(0.08) : .clear,
                            in: RoundedRectangle(cornerRadius: 14)))
    }

    private var idleContent: some View {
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

            // One row of large, native controls: the two record buttons, the link field and
            // Load share a height and a shape.
            HStack(spacing: 8) {
                if showsRecordButtons(model.state) {
                    Button { Task { await model.startRecording(.microphone) } } label: {
                        Label { Text("Record mic") } icon: {
                            Image(systemName: "circle.fill").foregroundStyle(.red).imageScale(.small)
                        }
                    }
                    Button { Task { await model.startRecording(.systemAudio) } } label: {
                        Label("System audio", systemImage: "display")
                    }
                }
                DropTextField(placeholder: "Paste a link…", text: $link,
                              accessibilityLabel: "Audio or video link", onSubmit: load,
                              onFileDrop: { url in Task { await model.load(.file(url)) } })
                    .frame(width: 220)
                Button("Load", action: load).disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.large)
        }
    }

    private func load() {
        let text = link
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        link = ""
        Task { await model.loadLink(text) }
    }
}

/// The recording state: a pulsing red dot and the m:ss timer, the label, a hint while system
/// audio has heard nothing, Stop and Cancel.
struct RecordingPanelView: View {
    let panel: RecordingPanel
    let stop: () -> Void
    let cancel: () -> Void
    @State private var pulse = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Circle()
                    .fill(.red)
                    .frame(width: 12, height: 12)
                    .scaleEffect(pulse ? 0.75 : 1)
                    .opacity(pulse ? 0.4 : 1)
                    .animation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                    .accessibilityHidden(true)
                Text(panel.timer)
                    .font(.system(size: 28, weight: .light).monospacedDigit())
                    .accessibilityLabel("Recording time \(panel.timer)")
            }
            Text(panel.label).foregroundStyle(.secondary)
            if let hint = panel.hint {
                Text(hint)
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            HStack(spacing: 8) {
                Button("Stop", action: stop).buttonStyle(.borderedProminent)
                Button("Cancel", action: cancel)
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
    }
}
