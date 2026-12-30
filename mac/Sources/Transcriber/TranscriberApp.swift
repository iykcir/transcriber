import AppKit
import SwiftUI
import TranscriberCore

@main
struct TranscriberApp: App {
    @State private var model = makeModel()
    @State private var shell = AppShell()

    init() {
        // Read by AppKit at launch: never restore window state (a window closed before quitting would otherwise stay closed, and the app starts invisible).
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        Window("Transcriber", id: "main") {
            MainWindow(model: model, shell: shell)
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
            .containerBackground(.thickMaterial, for: .window)
            .task { shell.start(model) }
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
        // A transcript edit still waiting for its debounced save is written before quitting.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                model.flushPrompt()
                model.flushTranscriptEdit()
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
    return AppModel(
        engine: engine,
        history: HistoryStore(fileURL: paths.history),
        settingsStore: SettingsStore(fileURL: paths.config),
        keyStore: KeychainAPIKeyStore(),
        summarizer: ClaudeSummarizer(),
        podcasts: PodcastResolver(regions: regions))
}
