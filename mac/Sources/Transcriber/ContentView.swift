import SwiftUI
import TranscriberCore

/// The main window's content: the drop zone and recents when nothing is loaded; once media is
/// loaded, the slim bar, controls, progress, live preview and the transcript.
struct ContentView: View {
    @Bindable var model: AppModel
    @State private var dropTargeted = false
    @State private var columnHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 12) {
            switch model.state {
            case .empty, .recording:
                DropZoneView(model: model, targeted: dropTargeted)
                banner
                // Recents show in the empty state only, as in Electron.
                if model.state == .empty && !model.recents.isEmpty { RecentsList(model: model) }
                else { Spacer(minLength: 0) }
            case .resolving, .loaded, .transcribing, .transcribed:
                if let media = model.media { LoadedBar(model: model, media: media) }
                if model.media?.waveform != nil { MediaPreview(model: model) }
                if model.state == .loaded || model.state == .transcribing || model.state == .resolving {
                    ControlsBar(model: model)
                }
                banner
                if model.state == .loaded {
                    Text("Press **Transcribe** (⌘↩) and the transcript will appear here as it's written.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: readingWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                if model.state == .transcribing, let label = model.progressLabel {
                    ProgressStrip(label: label, fraction: model.progressFraction) { model.cancel() }
                    LivePreview(segments: model.liveSegments)
                }
                if model.state == .transcribed {
                    TranscriptToolbar(model: model)
                    SummaryCard(model: model, columnHeight: columnHeight)
                    TranscriptView(model: model)
                }
                if model.state == .loaded || model.state == .resolving { Spacer(minLength: 0) }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height - 40 } action: { columnHeight = $0 }
        // The model refuses (with a toast) while recording or transcribing.
        .dropDestination(for: URL.self, action: { urls, _ in
            guard let url = droppedFileURL(from: urls) else { return false }
            Task { await model.load(.file(url)) }
            return true
        }, isTargeted: { dropTargeted = $0 })
        .overlay(alignment: .bottom) { ToastView(message: model.toast) }
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }

    @ViewBuilder private var banner: some View {
        if let message = model.errorMessage {
            ErrorBanner(message: message) { model.errorMessage = nil }
        }
    }
}

/// Electron's #toast: a dark pill 24 pt above the bottom edge, centered, fading in and out.
struct ToastView: View {
    let message: String?

    var body: some View {
        Group {
            if let message {
                Text(message)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(Color(white: 0.16, opacity: 0.95), in: Capsule())
                    .fixedSize()
                    .transition(.opacity.combined(with: .offset(y: 20)))
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .padding(.bottom, 24)
        .allowsHitTesting(false)
    }
}
