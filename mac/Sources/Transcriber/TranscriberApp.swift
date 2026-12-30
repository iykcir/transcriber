import AppKit
import SwiftUI
import TranscriberCore

@main
struct TranscriberApp: App {
    @State private var model = makeModel()
    @State private var shell = AppShell()
    @State private var translator = Translator()

    init() {
        // A window that was closed (or an app killed) before quitting is saved as "no windows",
        // and AppKit restored exactly that: the app ran with nothing on screen. The scene API
        // (`.defaultLaunchBehavior(.presented)`, with and without `.restorationBehavior(.disabled)`)
        // did not change this in the smoke check, so restoration is switched off app-wide.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        Window("Transcriber", id: "main") {
            MainWindow(model: model, shell: shell, translator: translator)
        }
        .defaultSize(width: 900, height: 700)
        .commands { AppCommands(model: model) }

        Settings {
            SettingsView(model: model)
        }
    }
}

/// The main window's chrome: hidden title, translucent background, the update button.
private struct MainWindow: View {
    let model: AppModel
    let shell: AppShell
    let translator: Translator

    var body: some View {
        ContentView(model: model)
            .frame(minWidth: 700, minHeight: 550)
            .toolbar {
                if let update = shell.update {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Update \(update.version) available") { NSWorkspace.shared.open(update.url) }
                    }
                }
            }
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            .containerBackground(for: .window) { WindowVibrancy() }
            .translator(translator)
            .task {
                model.translator = translator
                shell.start(model)
            }
            // Closing the window mid-recording stops it and deletes the file; a translation
            // in flight is dropped, since its session goes with the window.
            .onDisappear {
                model.abandonRecording()
                model.cancelTranslation()
            }
    }
}

/// App-wide services that live as long as the app: Dock progress, notifications,
/// and the launch update check.
@MainActor
@Observable
final class AppShell {
    private(set) var update: AvailableUpdate?
    @ObservationIgnored private let dock = DockProgress()
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private var started = false

    func start(_ model: AppModel) {
        guard !started else { return }
        started = true
        notifier.activate()
        dock.track(model)
        model.onJobFinished = { [notifier] outcome, name in notifier.notify(outcome, name: name) }
        // A transcript edit still waiting for its debounced save is written before quitting,
        // a recording in progress is stopped and deleted, a translation is dropped, and a
        // transcription is cancelled (its tools killed, its temp WAV deleted).
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                model.flushPrompt()
                model.flushTranscriptEdit()
                model.abandonRecording()
                model.cancelTranslation()
                model.cancelForQuit()
            }
        }
        // Once per launch, unless turned off; deferred so it doesn't compete with startup.
        // Failures are silent.
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard model.settings.checkUpdates else { return }
            update = await checkForUpdate(currentVersion: appVersion)
        }
    }
}

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

/// The real dependencies. `TRANSCRIBER_DATA_DIR` and `TRANSCRIBER_HELPERS` override
/// the data folder and helper tools for development launches.
@MainActor
private func makeModel() -> AppModel {
    let paths = AppPaths.current()
    let tools = ToolPaths.fromEnvironment() ?? .bundled()
    let engine = TranscriptionEngine(
        tools: tools,
        models: ModelDownloader(modelsDir: paths.models),
        ytdlp: YtDlpManager(binDir: paths.bin))
    // The Mac's region first, then the US directory, as the Electron app does.
    let regions = [Locale.current.region?.identifier.lowercased()].compactMap { $0 } + ["us"]
    let model = AppModel(
        engine: engine,
        history: HistoryStore(fileURL: paths.history),
        settingsStore: SettingsStore(fileURL: paths.config),
        keyStore: KeychainAPIKeyStore(),
        summarizer: ClaudeSummarizer(),
        podcasts: PodcastResolver(regions: regions))
    model.makeRecorder = { source, file in
        switch source {
        case .microphone: MicRecorder(fileURL: file)
        case .systemAudio: SystemAudioRecorder(fileURL: file)
        }
    }
    return model
}

/// Electron's `vibrancy: 'under-window'` with `visualEffectState: 'active'`: translucent
/// behind the window, and it stays that way when the window is inactive.
private struct WindowVibrancy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
