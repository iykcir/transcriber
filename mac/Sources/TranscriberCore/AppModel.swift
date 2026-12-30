import Foundation
import Observation

// The single source of truth the SwiftUI views bind to. Port of the state and
// flows in src/renderer.js (load, link, transcribe, recents, summaries).
//
// `mediaGeneration` goes up whenever the media on screen changes (load, close,
// recording). Every async result captures it first and is dropped when it no
// longer matches, so a late waveform, podcast resolve, live segment or summary
// never lands on newer media or its history entry.

private let summaryKindKey = "summaryKind"
private let summaryCollapsedKey = "summaryCollapsed"

@MainActor
@Observable
public final class AppModel {
    // MARK: Media and transcript state

    public private(set) var state: AppState = .empty
    public private(set) var media: LoadedMedia?
    /// The trim selection; nil when it starts at 0 / runs to the end.
    public var start: Double?
    public var end: Double?
    public private(set) var transcript = ""
    public private(set) var liveSegments: [Segment] = []
    public private(set) var progressLabel: String?
    public private(set) var progressFraction: Double = 0
    public var errorMessage: String?
    public private(set) var recents: [HistorySummary] = []
    /// Saved on every change. Turning `keepHistory` off clears history and recents.
    public var settings: Settings {
        didSet { settingsChanged(from: oldValue) }
    }
    public private(set) var currentHistoryID: String?
    /// Set by the Settings window; menu commands are off while it is open.
    public var settingsOpen = false

    // MARK: Summary state

    public private(set) var hasAPIKey: Bool
    public private(set) var summaries = Summaries()
    public private(set) var summaryShown: SummaryKind
    public private(set) var summaryRunning: SummaryKind?
    public private(set) var summaryErrors: [SummaryKind: String] = [:]
    public private(set) var summaryCollapsed: Bool
    /// The kind last picked on the switch; only `chooseSummaryKind` changes it.
    public private(set) var lastChosenKind: SummaryKind

    public var summaryCard: SummaryView {
        summaryView(hasKey: hasAPIKey, summaries: summaries, shown: summaryShown,
                    running: summaryRunning, errors: summaryErrors)
    }

    public var commands: CommandAvailability {
        CommandAvailability(state: state, settingsOpen: settingsOpen)
    }

    /// Called when a transcription ends, with the media's name (Dock progress, notifications).
    @ObservationIgnored public var onJobFinished: ((JobOutcome, String) -> Void)?

    @ObservationIgnored var mediaGeneration = 0

    // MARK: Dependencies and in-flight work

    @ObservationIgnored private let engine: TranscriptionServing
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let settingsStore: SettingsStore
    @ObservationIgnored private let keyStore: APIKeyStoring
    @ObservationIgnored private let summarizer: Summarizing
    @ObservationIgnored private let podcasts: PodcastResolving
    @ObservationIgnored private let defaults: UserDefaults

    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var transcribeTask: Task<String, Error>?
    @ObservationIgnored private var transcribeRun = 0
    @ObservationIgnored private var cancelling = false
    @ObservationIgnored private var summaryTask: Task<Summary, Error>?
    @ObservationIgnored private var summaryRun = 0

    public init(engine: TranscriptionServing, history: HistoryStore, settingsStore: SettingsStore,
                keyStore: APIKeyStoring, summarizer: Summarizing, podcasts: PodcastResolving,
                defaults: UserDefaults = .standard) {
        self.engine = engine
        self.history = history
        self.settingsStore = settingsStore
        self.keyStore = keyStore
        self.summarizer = summarizer
        self.podcasts = podcasts
        self.defaults = defaults
        // Initial values: observers don't run during init, so launching writes nothing.
        settings = settingsStore.load()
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
        guard canLoadMedia(state) else { return }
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
        await task.value
    }

    /// A pasted link: a podcast episode is resolved first; a show link is refused
    /// without touching the media on screen; anything else loads as a stream.
    public func loadLink(_ text: String) async {
        var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty, canLoadMedia(state) else { return }
        var kind = podcastLinkKind(link)
        // A short link could be an episode or a whole show: find out before changing anything.
        if kind == .spotifyShort {
            let generation = mediaGeneration
            do {
                link = try await podcasts.expandShortLink(link).trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                if generation == mediaGeneration { errorMessage = describe(error, fallback: podcastFallback) }
                return
            }
            guard generation == mediaGeneration, canLoadMedia(state) else { return }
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
        guard canLoadMedia(state) else { return }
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
        state = .empty
        refreshRecents()
        if let file { await load(.file(file)) }
    }

    // MARK: Transcribing

    public func transcribe() async {
        guard state == .loaded, let media else { return }
        errorMessage = nil
        clearSummary()
        liveSegments = []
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
        guard run == transcribeRun, generation == mediaGeneration else { return }

        let wasCancelled = cancelling
        cancelling = false
        liveSegments = []
        progressLabel = nil
        progressFraction = 0
        switch result {
        case .success(let text):
            await finishTranscription(text, media: media, generation: generation)
        case .failure(let error):
            state = .loaded
            // A user cancel isn't an error: just return to the loaded file.
            if wasCancelled || error is CancellationError {
                onJobFinished?(.cancelled, media.name)
            } else {
                errorMessage = describe(error, fallback: "Transcription failed.")
                onJobFinished?(.failed, media.name)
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

    private func apply(_ event: TranscribeEvent, run: Int, generation: Int, isStream: Bool) {
        guard run == transcribeRun, generation == mediaGeneration,
              state == .transcribing, !cancelling else { return }
        switch event {
        case .downloadingModel(let pct): setProgress(.download, pct, isStream: isStream)
        case .progress(let pct): setProgress(.transcribe, pct, isStream: isStream)
        case .segment(let segment): liveSegments.append(segment)
        }
    }

    private func setProgress(_ phase: ProgressPhase, _ pct: Int, isStream: Bool) {
        progressLabel = progressText(phase, pct, isStream: isStream)
        progressFraction = Double(min(max(pct, 0), 100)) / 100
    }

    private func finishTranscription(_ text: String, media: LoadedMedia, generation: Int) async {
        transcript = text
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

    /// The user's edit (or a translation); written back to the history entry.
    public func editTranscript(_ text: String) {
        transcript = text
        guard let id = currentHistoryID else { return }
        if !history.update(id, text: text) {
            errorMessage = "Couldn't save your changes to your recent transcripts."
        }
    }

    public func openRecent(_ id: String) {
        guard canLoadMedia(state) else { return }
        guard let entry = history.get(id) else {
            refreshRecents()
            return
        }
        resetForNewMedia()
        media = .recent(entry)
        transcript = entry.text
        currentHistoryID = id
        summaries = entry.summaries
        summaryShown = pickSummaryKind(summaries: summaries, running: nil, lastChosen: lastChosenKind)
        state = .transcribed
    }

    public func removeRecent(_ id: String) {
        if !history.remove(id) {
            errorMessage = "Couldn't remove this transcript from your recent transcripts."
        }
        if currentHistoryID == id { currentHistoryID = nil }
        refreshRecents()
    }

    private func refreshRecents() {
        recents = history.list()
    }

    private func settingsChanged(from old: Settings) {
        guard settings != old else { return }
        if !settingsStore.save(settings) {
            errorMessage = "Couldn't save your settings."
        }
        // Turning history off also forgets what was kept.
        if old.keepHistory && !settings.keepHistory {
            if !history.clear() {
                errorMessage = "Couldn't clear your recent transcripts."
            }
            currentHistoryID = nil
            refreshRecents()
        }
    }

    // MARK: Summaries

    public func summarize(_ kind: SummaryKind) async {
        guard hasAPIKey, summaryRunning == nil else { return }
        summaryShown = kind // show the run, without changing the remembered choice
        summaryErrors[kind] = nil
        guard let key = keyStore.get() else {
            summaryErrors[kind] = "Add your Anthropic API key in Settings."
            return
        }
        summaryRun += 1
        let run = summaryRun
        let generation = mediaGeneration
        let historyID = currentHistoryID
        summaryRunning = kind
        let text = transcript
        let summarizer = self.summarizer
        let task = Task { try await summarizer.summarize(text, apiKey: key, kind: kind) }
        summaryTask = task
        let result = await task.result
        guard run == summaryRun, generation == mediaGeneration else { return }
        summaryTask = nil
        summaryRunning = nil
        switch result {
        case .success(let summary):
            summaries[kind] = summary
            if let historyID, historyID == currentHistoryID,
               !history.updateSummary(historyID, kind: kind, summary: summary) {
                errorMessage = "Couldn't save the summary to your recent transcripts."
            }
        case .failure(let error):
            if !(error is CancellationError) {
                summaryErrors[kind] = describe(error, fallback: "Summarizing failed.")
            }
        }
    }

    public func cancelSummary() {
        summaryRun += 1
        summaryTask?.cancel()
        summaryTask = nil
        summaryRunning = nil
    }

    /// A pick on the Overview / Notes switch. Never starts a request.
    public func chooseSummaryKind(_ k: SummaryKind) {
        summaryShown = k
        lastChosenKind = k
        defaults.set(k.rawValue, forKey: summaryKindKey)
    }

    public func toggleSummaryCollapsed() {
        summaryCollapsed.toggle()
        defaults.set(summaryCollapsed, forKey: summaryCollapsedKey)
    }

    /// Returns an error message for Settings, or nil when the key was saved.
    public func saveAPIKey(_ key: String) -> String? {
        do {
            try keyStore.save(key)
            hasAPIKey = true
            return nil
        } catch {
            return describe(error, fallback: APIKeyError.unavailable.errorDescription ?? "")
        }
    }

    /// Also stops a summary in flight. Saved summaries stay; `autoSummarize` is left as it was.
    public func removeAPIKey() {
        if summaryRunning != nil { cancelSummary() }
        do {
            try keyStore.remove()
        } catch {
            errorMessage = describe(error, fallback: APIKeyError.unavailable.errorDescription ?? "")
        }
        hasAPIKey = keyStore.get() != nil
    }

    /// Forgets the summaries on screen (new media, closed file) and stops any request.
    private func clearSummary() {
        summaryTask?.cancel()
        summaryTask = nil
        summaryRun += 1
        summaries = Summaries()
        summaryRunning = nil
        summaryErrors = [:]
        summaryShown = lastChosenKind
    }

    // MARK: Helpers

    /// Clears everything tied to the media on screen and starts a new generation.
    private func resetForNewMedia() {
        mediaGeneration += 1
        previewTask?.cancel()
        previewTask = nil
        currentHistoryID = nil
        errorMessage = nil
        clearSummary()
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
private func describe(_ error: Error, fallback: String) -> String {
    if let e = error as? LocalizedError, let d = e.errorDescription, !d.isEmpty { return d }
    return fallback
}
