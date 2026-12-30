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

            HStack(spacing: 8) {
                if showsRecordButtons(model.state) {
                    ChipButton(title: "Record mic") {
                        Image(systemName: "circle.fill").font(.system(size: 8)).foregroundStyle(.red)
                    } action: {
                        Task { await model.startRecording(.microphone) }
                    }
                    ChipButton(title: "System audio") {
                        Image(systemName: "display").font(.system(size: 11))
                    } action: {
                        Task { await model.startRecording(.systemAudio) }
                    }
                }
                DropTextField(placeholder: "Paste a link…", text: $link,
                              accessibilityLabel: "Audio or video link", onSubmit: load,
                              onFileDrop: { url in Task { await model.load(.file(url)) } })
                    .frame(width: 220)
                Button("Load", action: load).disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func load() {
        let text = link
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        link = ""
        Task { await model.loadLink(text) }
    }
}

/// Electron's `.chip`: a 28 pt capsule with a glyph and a label.
private struct ChipButton<Glyph: View>: View {
    let title: String
    @ViewBuilder let glyph: Glyph
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                glyph
                Text(title).fontWeight(.medium)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Color.primary.opacity(hovering ? 0.12 : 0.07), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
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
