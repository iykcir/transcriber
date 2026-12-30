import SwiftUI
import TranscriberCore

/// The main window's content: the drop zone and recents when nothing is loaded; once media is
/// loaded, the slim bar, controls, progress, live preview and the transcript.
struct ContentView: View {
    @Bindable var model: AppModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 12) {
            if let message = model.errorMessage {
                ErrorBanner(message: message) { model.errorMessage = nil }
            }
            switch model.state {
            case .empty, .recording:
                // Task 20: the recording UI replaces the drop zone while recording.
                DropZoneView(model: model, targeted: dropTargeted)
                if !model.recents.isEmpty { RecentsList(model: model) }
                else { Spacer(minLength: 0) }
            case .resolving, .loaded, .transcribing, .transcribed:
                if let media = model.media { LoadedBar(model: model, media: media) }
                // Task 19: the waveform trim view goes here.
                if model.state == .loaded || model.state == .transcribing || model.state == .resolving {
                    ControlsBar(model: model)
                }
                if model.state == .transcribing, let label = model.progressLabel {
                    ProgressStrip(label: label, fraction: model.progressFraction) { model.cancel() }
                    LivePreview(segments: model.liveSegments)
                }
                if model.state == .transcribed {
                    TranscriptToolbar(model: model)
                    // Task 21: the summary card goes here.
                    TranscriptView(model: model)
                }
                if model.state == .loaded || model.state == .resolving { Spacer(minLength: 0) }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dropDestination(for: URL.self, action: { urls, _ in
            guard let url = urls.first(where: \.isFileURL), canLoadMedia(model.state) else { return false }
            Task { await model.load(.file(url)) }
            return true
        }, isTargeted: { dropTargeted = $0 })
    }
}
