import AppKit
import SwiftUI
import TranscriberCore

@main
struct TranscriberApp: App {
    @State private var model = makeModel()
    @State private var shell = AppShell()

    init() {
        // A window that was closed (or an app killed) before quitting is saved as "no windows",
        // and AppKit restored exactly that: the app ran with nothing on screen. The scene API
        // (`.defaultLaunchBehavior(.presented)`, with and without `.restorationBehavior(.disabled)`)
        // did not change this in the smoke check, so restoration is switched off app-wide.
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
            .containerBackground(for: .window) { WindowVibrancy() }
            .background(FieldEditorInstaller(model: model))
            .task { shell.start(model) }
    }
}

/// Gives this window's text fields (the link and Spelling hints fields) a field editor that
/// loads a dropped file instead of inserting its path. Only this window: Settings and the
/// panels keep the stock editor. The window's own delegate (SwiftUI's) stays in place, and
/// every other delegate call is forwarded to it.
private struct FieldEditorInstaller: NSViewRepresentable {
    let model: AppModel

    func makeCoordinator() -> FieldEditorDelegate { FieldEditorDelegate(model: model) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window, window.delegate !== context.coordinator else { return }
            context.coordinator.original = window.delegate
            window.delegate = context.coordinator // weak in AppKit; the coordinator lives with this view
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

@MainActor
private final class FieldEditorDelegate: NSObject, NSWindowDelegate {
    nonisolated(unsafe) weak var original: NSWindowDelegate?
    private let editor: FileDropTextView

    init(model: AppModel) {
        editor = FileDropTextView(frame: .zero)
        editor.isFieldEditor = true
        editor.allowsUndo = true
        super.init()
        editor.onFileDrop = { url in Task { await model.load(.file(url)) } }
    }

    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { editor }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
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
