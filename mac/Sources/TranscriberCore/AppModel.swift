import Foundation
import Observation

// The single source of truth the SwiftUI views bind to. Port of the state and
// flows in src/renderer.js (load, link, transcribe, recents, summaries,
// translation).
//
// `mediaGeneration` goes up whenever the media on screen changes (load, close,
// recording). Every async result captures it first and is dropped when it no
// longer matches, so a late waveform, podcast resolve, live segment, summary or
// translation never lands on newer media or its history entry.

let summaryKindKey = "summaryKind"
let summaryCollapsedKey = "summaryCollapsed"

@MainActor
@Observable
public final class AppModel {
    // MARK: Media and transcript state

    public private(set) var state: AppState = .empty
    public private(set) var media: LoadedMedia?
    /// The trim selection; nil when it starts at 0 / runs to the end. Set with `setTrim`.
    public private(set) var start: Double?
    public private(set) var end: Double?
    public private(set) var transcript = ""
    public private(set) var liveSegments: [Segment] = []
    public private(set) var progressLabel: String?
    public private(set) var progressFraction: Double = 0
    public var errorMessage: String?
    /// A transient message ("Copied to clipboard"); clears itself after `toastDuration`.
    public private(set) var toast: String?
    /// The Spelling hints field. Written to `settings.prompt` (trimmed) once typing pauses,
    /// on `flushPrompt()`, and before a transcription starts.
    public var promptDraft: String {
        didSet { if promptDraft != oldValue { schedulePromptSave() } }
    }
    public private(set) var recents: [HistorySummary] = []
    /// Saved on every change. Turning `keepHistory` off clears history and recents.
    public var settings: Settings {
        didSet { settingsChanged(from: oldValue) }
    }
    public private(set) var currentHistoryID: String?

    // MARK: Recording state

    /// What is being recorded; nil unless `state == .recording`.
    public internal(set) var recordingSource: RecordingSource?
    /// Read from the recorder's clock on each tick, so the timer can't drift.
    public internal(set) var recordingElapsed: TimeInterval = 0

    /// `noAudioHint` while a system-audio recording has heard nothing for a few seconds.
    public internal(set) var recordingHint: String?

    public var recordingPanel: RecordingPanel? {
        TranscriberCore.recordingPanel(state: state, source: recordingSource, elapsed: recordingElapsed,
                                       hint: recordingHint)
    }

    /// Makes the recorder for a source, writing to the given file. Set by the app.
    @ObservationIgnored public var makeRecorder: (@MainActor (RecordingSource, URL) -> any AudioRecording)?
    @ObservationIgnored var recordingDirectory = FileManager.default.temporaryDirectory
    @ObservationIgnored var recordingTickInterval: Duration = .milliseconds(200)
    @ObservationIgnored var activeRecorder: (any AudioRecording)?
    /// Set while `stopRecording` waits for the file to finish; Stop and Cancel do nothing then.
    @ObservationIgnored var recordingStopping = false
    @ObservationIgnored var recordingTicker: Task<Void, Never>?

    // MARK: Summary state

    public internal(set) var hasAPIKey: Bool
    public internal(set) var summaries = Summaries()
    public internal(set) var summaryShown: SummaryKind
    public internal(set) var summaryRunning: SummaryKind?
    public internal(set) var summaryErrors: [SummaryKind: String] = [:]
    public internal(set) var summaryCollapsed: Bool
    /// The kind last picked on the switch; only `chooseSummaryKind` changes it.
    public internal(set) var lastChosenKind: SummaryKind

    public var summaryCard: SummaryView {
        summaryView(hasKey: hasAPIKey, summaries: summaries, shown: summaryShown,
                    running: summaryRunning, errors: summaryErrors)
    }

    // MARK: Translation state

    /// Translates the transcript on the device. Set by the app; Translate does nothing without it.
    @ObservationIgnored public var translator: (any ParagraphTranslating)?
    public internal(set) var translating = false
    /// Translate is offered for this transcript: set from the settings a run started with
    /// (src/renderer.js:697), true for a reopened recent (src/renderer.js:960), and false once
    /// translated or when other media is shown.
    public internal(set) var translateOffered = false
    @ObservationIgnored var translateTask: Task<[String], Error>?
    /// The language the transcript is in when known from the run that made it (see
    /// `runLanguage`); nil for a reopened recent. Cleared with the media.
    @ObservationIgnored var transcriptLanguage: String?
    /// Picks the language to translate from (`translationSource`). Run off the main actor:
    /// weighing a long transcript's language takes a while. Replaceable for tests.
    @ObservationIgnored var guessTranslationSource: @Sendable (String?, String) async -> String? = {
        translationSource(runLanguage: $0, text: $1)
    }
    /// What whisper detected in the run in progress.
    @ObservationIgnored private var detectedRunLanguage: String?
    @ObservationIgnored var translateRun = 0

    public var toolbar: ToolbarButtons {
        // A wordless transcript ([BLANK_AUDIO] only) has nothing to translate.
        toolbarButtons(state: state, summary: summaryCard,
                       translateOffered: translateOffered && !TranslatableText(transcript).paragraphs.isEmpty,
                       translating: translating, summarizing: summaryRunning != nil)
    }

    /// Settings is a separate window here, not Electron's modal overlay, and menu commands go to
    /// the key window, so an open Settings window doesn't disable them.
    public var commands: CommandAvailability {
        CommandAvailability(state: state, settingsOpen: false)
    }

    /// Called when a transcription ends, with the media's name (Dock progress, notifications).
    @ObservationIgnored public var onJobFinished: ((JobOutcome, String) -> Void)?

    @ObservationIgnored var mediaGeneration = 0

    // MARK: Dependencies and in-flight work

    @ObservationIgnored private let engine: TranscriptionServing
    @ObservationIgnored let history: HistoryStore
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored let keyStore: APIKeyStoring
    @ObservationIgnored let summarizer: Summarizing
    @ObservationIgnored private let podcasts: PodcastResolving
    @ObservationIgnored let defaults: UserDefaults

    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var transcribeTask: Task<String, Error>?
    @ObservationIgnored private var transcribeRun = 0
    @ObservationIgnored private var cancelling = false
    @ObservationIgnored private var titleTask: Task<Void, Never>?
    @ObservationIgnored private var linkRequest = 0
    @ObservationIgnored private var historySaveTask: Task<Void, Never>?
    /// How long typing must pause before an edit is written to history (Electron: 600 ms).
    @ObservationIgnored var historySaveDelay: Duration = .milliseconds(600)
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// Electron's showToast default (src/renderer.js:86).
    @ObservationIgnored var toastDuration: Duration = .milliseconds(2500)
    @ObservationIgnored private var promptSaveTask: Task<Void, Never>?
    @ObservationIgnored var promptSaveDelay: Duration = .milliseconds(500)
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored var summaryTask: Task<Summary, Error>?
    @ObservationIgnored var summaryRun = 0

    public init(engine: TranscriptionServing, history: HistoryStore, settingsStore: SettingsStore,
                keyStore: APIKeyStoring, summarizer: Summarizing, podcasts: PodcastResolving,
                defaults: UserDefaults = .standard, fetch: @escaping Fetch = defaultFetch) {
        self.engine = engine
        self.history = history
        self.settingsStore = settingsStore
        self.keyStore = keyStore
        self.summarizer = summarizer
        self.podcasts = podcasts
        self.defaults = defaults
        self.fetch = fetch
        // Initial values: observers don't run during init, so launching writes nothing.
        let loaded = settingsStore.load()
        settings = loaded
        promptDraft = loaded.prompt
        hasAPIKey = keyStore.get() != nil
        let last: SummaryKind = defaults.string(forKey: summaryKindKey) == "notes" ? .notes : .overview
        lastChosenKind = last
        summaryShown = last
        summaryCollapsed = defaults.bool(forKey: summaryCollapsedKey)
        recents = history.list()
    }

    // MARK: Loading

    /// Loads a file or link and builds its waveform preview. Returns once the preview is
    /// ready (or failed). Ignored while recording or transcribing.
    public func load(_ s: MediaSource) async {
        await load(s, episode: nil)
    }

    private func load(_ s: MediaSource, episode: ResolvedEpisode?) async {
        guard canLoadMedia(state) else { return toastBusy() }
        let item: LoadedMedia
        if let episode {
            item = .episode(episode)
        } else {
            switch s {
            case .file(let url):
                do {
                    item = try .file(url)
                } catch {
                    errorMessage = "Could not read file: \(error.localizedDescription)"
                    return
                }
            case .remote(let url):
                item = .link(url)
            }
        }
        resetForNewMedia()
        media = item
        state = .loaded

        // Best effort: a format ffmpeg can't decode just has no preview.
        let generation = mediaGeneration
        let engine = self.engine
        let task = Task { [weak self] in
            guard let result = try? await engine.waveform(for: s, buckets: 800) else { return }
            guard let self, generation == self.mediaGeneration,
                  result.0.duration.isFinite, result.0.duration > 0 else { return }
            self.media?.waveform = result.0
            self.media?.previewURL = result.previewURL
        }
        previewTask = task

        // A YouTube link shows its real title once oEmbed answers; on failure it keeps the link.
        var title: Task<Void, Never>?
        if episode == nil, case .remote(let url) = s, isYouTubeLink(url) {
            let fetch = self.fetch
            title = Task { [weak self] in
                guard let info = await youTubeTitle(for: url, fetch: fetch) else { return }
                guard let self, generation == self.mediaGeneration else { return }
                self.media?.name = info.title
                self.media?.fileName = info.title
                self.media?.subtitle = info.author.map { "YouTube · \($0)" } ?? "YouTube"
            }
            titleTask = title
        }
        await task.value
        await title?.value
    }

    /// A pasted link: a podcast episode is resolved first; a show link is refused
    /// without touching the media on screen; anything else loads as a stream.
    public func loadLink(_ text: String) async {
        var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty else { return }
        guard canLoadMedia(state) else { return toastBusy() }
        linkRequest += 1
        let request = linkRequest
        var kind = podcastLinkKind(link)
        // A short link could be an episode or a whole show: find out before changing anything.
        if kind == .spotifyShort {
            let generation = mediaGeneration
            do {
                link = try await podcasts.expandShortLink(link).trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                if request == linkRequest, generation == mediaGeneration {
                    errorMessage = describe(error, fallback: podcastFallback)
                }
                return
            }
            // Another link pasted meanwhile wins, even one that changed nothing (a show link).
            guard request == linkRequest, generation == mediaGeneration else { return }
            guard canLoadMedia(state) else { return toastBusy() }
            kind = podcastLinkKind(link)
            if kind == nil || kind == .spotifyShort {
                errorMessage = PodcastError.spotifyUnreadable.errorDescription
                return
            }
        }
        switch kind {
        case .spotifyShow, .appleShow:
            errorMessage = PodcastError.showLink.errorDescription
        case .spotify:
            await resolveEpisode(link, service: "Spotify")
        case .apple:
            await resolveEpisode(link, service: "Apple Podcasts")
        case .spotifyShort, nil:
            guard let url = URL(string: link), url.scheme != nil, url.host != nil else {
                errorMessage = "Invalid URL."
                return
            }
            await load(.remote(url))
        }
    }

    private func resolveEpisode(_ link: String, service: String) async {
        guard let url = URL(string: link) else {
            errorMessage = "Invalid URL."
            return
        }
        resetForNewMedia()
        media = .resolving(url, service: service)
        state = .resolving
        let generation = mediaGeneration
        let episode: ResolvedEpisode
        do {
            episode = try await podcasts.resolve(link)
        } catch {
            guard generation == mediaGeneration else { return }
            showEmpty()
            errorMessage = describe(error, fallback: podcastFallback)
            return
        }
        guard generation == mediaGeneration else { return }
        await load(.remote(episode.mediaURL), episode: episode)
    }

    /// Back to the empty drop zone.
    public func close() {
        guard canLoadMedia(state) else { return toastBusy() }
        showEmpty()
        // After the preview task is cancelled, so it can't refill the cache.
        let engine = self.engine
        Task { await engine.clearPreviewCache() }
    }

    // MARK: Recording

    public func beginRecording() {
        guard canLoadMedia(state) else { return }
        resetForNewMedia()
        media = nil
        state = .recording
    }

    /// The recorded file, or nil when the recording was cancelled or failed.
    public func finishRecording(_ file: URL?) async {
        guard state == .recording else { return }
        endRecordingState()
        if let file { await load(.file(file)) }
    }

    /// Leaves the recording state for the empty drop zone (finish, cancel, abandon).
    func endRecordingState() {
        guard state == .recording else { return }
        recordingSource = nil
        recordingElapsed = 0
        recordingHint = nil
        state = .empty
        refreshRecents()
    }

    // MARK: Trimming

    /// Sets the trim selection, clamped into the file with the handles' minimum gap. An end
    /// that reaches the file's end is stored as nil, so a full-file selection passes no trim.
    /// Ignored unless loaded with a waveform (the handles are locked while transcribing).
    public func setTrim(start: Double?, end: Double?) {
        guard state == .loaded, let duration = usableDuration(media?.waveform?.duration) else { return }
        let trim = normalizedTrim(start: start, end: end, duration: duration)
        if self.start != trim.start { self.start = trim.start }
        if self.end != trim.end { self.end = trim.end }
    }

    // MARK: Transcribing

    public func transcribe() async {
        guard state == .loaded, let media else { return }
        flushPrompt() // ⌘↩ can fire while the hints field still has focus
        errorMessage = nil
        clearSummary()
        liveSegments = []
        detectedRunLanguage = nil
        cancelling = false
        transcribeRun += 1
        let run = transcribeRun
        let generation = mediaGeneration
        let isStream = media.source.isStream
        state = .transcribing
        setProgress(.transcribe, 0, isStream: isStream)

        // whisper's two reader threads may call onEvent at once: funnel the events through
        // one stream so they are applied in order, on the main actor.
        let (events, sink) = AsyncStream.makeStream(of: TranscribeEvent.self)
        let consumer = Task { [weak self] in
            for await event in events {
                self?.apply(event, run: run, generation: generation, isStream: isStream)
            }
        }
        let request = TranscribeRequest(source: media.source, start: start, end: end, settings: settings)
        let engine = self.engine
        let work = Task { try await engine.transcribe(request) { sink.yield($0) } }
        transcribeTask = work
        let result = await work.result
        sink.finish() // events delivered after the run ends are dropped
        await consumer.value
        transcribeTask = nil
        let wasCancelled = cancelling
        cancelling = false
        liveSegments = []
        progressLabel = nil
        progressFraction = 0
        guard run == transcribeRun, generation == mediaGeneration else {
            // The result belongs to other media; just don't stay stuck in a run.
            if state == .transcribing { state = self.media == nil ? .empty : .loaded }
            return
        }
        // The name and file name as they are now: a YouTube title may have arrived mid-run.
        let current = self.media ?? media
        switch result {
        case .success(let text):
            transcriptLanguage = runLanguage(detected: detectedRunLanguage, settings: request.settings)
            await finishTranscription(text, media: current, generation: generation,
                                      offerTranslation: offersTranslation(settings: request.settings))
        case .failure(let error):
            state = .loaded
            // A user cancel isn't an error: just return to the loaded file.
            if wasCancelled || error is CancellationError {
                onJobFinished?(.cancelled, current.name)
            } else {
                errorMessage = describe(error, fallback: "Transcription failed.")
                onJobFinished?(.failed, current.name)
            }
        }
    }

    /// Stops the run; it may take a moment (a model download in progress finishes first).
    public func cancel() {
        guard state == .transcribing, !cancelling else { return }
        cancelling = true
        progressLabel = "Cancelling…"
        transcribeTask?.cancel()
    }

    /// At quit: cancels a run (the process tree kill stops ffmpeg and whisper) and runs the
    /// main run loop for up to `timeout` seconds while it winds down, so the engine deletes its
    /// temp WAV before the process exits. A model download in progress isn't interrupted, so
    /// the wait can run out.
    public func cancelForQuit(timeout: TimeInterval = 3) {
        guard state == .transcribing else { return }
        cancel()
        let deadline = Date(timeIntervalSinceNow: timeout)
        while state == .transcribing, Date() < deadline {
            RunLoop.main.run(mode: .default, before: min(deadline, Date(timeIntervalSinceNow: 0.05)))
        }
    }

    private func apply(_ event: TranscribeEvent, run: Int, generation: Int, isStream: Bool) {
        guard run == transcribeRun, generation == mediaGeneration,
              state == .transcribing, !cancelling else { return }
        switch event {
        case .downloadingModel(let pct): setProgress(.download, pct, isStream: isStream)
        case .progress(let pct): setProgress(.transcribe, pct, isStream: isStream)
        case .segment(let segment): liveSegments.append(segment)
        case .language(let code): detectedRunLanguage = code
        }
    }

    private func setProgress(_ phase: ProgressPhase, _ pct: Int, isStream: Bool) {
        progressLabel = progressText(phase, pct, isStream: isStream)
        progressFraction = Double(min(max(pct, 0), 100)) / 100
    }

    private func finishTranscription(_ text: String, media: LoadedMedia, generation: Int,
                                     offerTranslation: Bool) async {
        transcript = text
        translateOffered = offerTranslation
        state = .transcribed
        if settings.keepHistory {
            if let id = history.add(name: media.name, fileName: media.fileName,
                                    source: media.source.historyString, text: text) {
                currentHistoryID = id
                refreshRecents()
            } else {
                errorMessage = "Couldn't save this transcript to your recent transcripts."
            }
        }
        onJobFinished?(.done, media.name)
        if shouldAutoSummarize(autoSummarize: settings.autoSummarize, hasKey: hasAPIKey, text: text,
                               sameMedia: generation == mediaGeneration) {
            await summarize(settings.autoSummarizeKind)
        }
    }

    // MARK: Transcript and recents

    /// The user's edit. Written back to the history entry once typing
    /// pauses, so a keystroke doesn't rewrite history.json.
    public func editTranscript(_ text: String) {
        transcript = text
        guard currentHistoryID != nil else { return }
        historySaveTask?.cancel()
        let delay = historySaveDelay
        historySaveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flushTranscriptEdit()
        }
    }

    /// Writes a pending edit now (before the transcript on screen is replaced, or at quit).
    public func flushTranscriptEdit() {
        guard let task = historySaveTask else { return }
        task.cancel()
        historySaveTask = nil
        guard let id = currentHistoryID else { return }
        if !history.update(id, text: transcript) {
            errorMessage = "Couldn't save your changes to your recent transcripts."
        }
    }

    private func schedulePromptSave() {
        promptSaveTask?.cancel()
        let delay = promptSaveDelay
        promptSaveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flushPrompt()
        }
    }

    /// Saves the hints now (blur, submit, quit, start of a run).
    public func flushPrompt() {
        promptSaveTask?.cancel()
        promptSaveTask = nil
        let value = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if value != settings.prompt { settings.prompt = value }
    }

    private func discardPendingEdit() {
        historySaveTask?.cancel()
        historySaveTask = nil
    }

    /// Replaces the transcript from outside the editor (a translation). The editor then swaps
    /// its text and forgets the typing before it, so undo can't replay it onto the new text.
    func replaceTranscript(_ text: String) {
        transcript = text
    }

    public func openRecent(_ id: String) {
        guard canLoadMedia(state) else { return toastBusy() }
        guard let entry = history.get(id) else {
            refreshRecents()
            return
        }
        resetForNewMedia()
        media = .recent(entry)
        transcript = entry.text
        translateOffered = true
        currentHistoryID = id
        summaries = entry.summaries
        summaryShown = pickSummaryKind(summaries: summaries, running: nil, lastChosen: lastChosenKind)
        state = .transcribed
    }

    public func removeRecent(_ id: String) {
        if !history.remove(id) {
            errorMessage = "Couldn't remove this transcript from your recent transcripts."
        }
        if currentHistoryID == id {
            discardPendingEdit()
            currentHistoryID = nil
        }
        refreshRecents()
    }

    func refreshRecents() {
        recents = history.list()
    }

    private func settingsChanged(from old: Settings) {
        guard settings != old else { return }
        if !settingsStore.save(settings) {
            errorMessage = "Couldn't save your settings."
        }
        // Turning history off also forgets what was kept.
        if old.keepHistory && !settings.keepHistory {
            discardPendingEdit()
            if !history.clear() {
                errorMessage = "Couldn't clear your recent transcripts."
            }
            currentHistoryID = nil
            refreshRecents()
        }
    }

    // MARK: Toast

    public func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        let delay = toastDuration
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func dismissToastForTesting() {
        toastTask?.cancel()
        toast = nil
    }

    /// New media can't replace the input mid-recording or mid-transcription (guardLoadMedia).
    func toastBusy() {
        showToast(state == .recording ? "Stop the recording first" : "Cancel the current transcription first")
    }

    // MARK: Helpers

    /// Clears everything tied to the media on screen and starts a new generation.
    private func resetForNewMedia() {
        errorMessage = nil
        flushTranscriptEdit() // its write error, if any, stays visible
        mediaGeneration += 1
        previewTask?.cancel()
        previewTask = nil
        titleTask?.cancel()
        titleTask = nil
        currentHistoryID = nil
        clearSummary()
        cancelTranslation()
        translateOffered = false
        transcriptLanguage = nil
        transcript = ""
        liveSegments = []
        start = nil
        end = nil
    }

    private func showEmpty() {
        resetForNewMedia()
        media = nil
        state = .empty
        refreshRecents()
    }
}

// MARK: Free helpers

private let podcastFallback = PodcastError.other.errorDescription ?? ""

/// The error's own message when it has one written for people.
func describe(_ error: Error, fallback: String) -> String {
    if let e = error as? LocalizedError, let d = e.errorDescription, !d.isEmpty { return d }
    return fallback
}
