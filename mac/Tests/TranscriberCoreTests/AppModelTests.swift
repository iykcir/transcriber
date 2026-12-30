import Foundation
import Testing
@testable import TranscriberCore

// MARK: Fakes

/// Opens once; waiters are released together. Ignores task cancellation on purpose,
/// so a "late" result really does arrive after the model has moved on.
private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        for w in waiters { w.resume() }
        waiters = []
    }
}

private final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    var get: T { lock.withLock { value } }
    func set(_ v: T) { lock.withLock { value = v } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&value) } }
}

private typealias TranscribeHandler =
    @Sendable (TranscribeRequest, @escaping @Sendable (TranscribeEvent) -> Void) async throws -> String
private typealias WaveformHandler = @Sendable (MediaSource) async throws -> (Waveform, previewURL: URL)

private let sampleWaveform = Waveform(peaks: [0.1, 0.5, 0.2], duration: 12)

private final class FakeEngine: TranscriptionServing, @unchecked Sendable {
    let transcribeHandler = Locked<TranscribeHandler>({ _, _ in "hello world" })
    let waveformHandler = Locked<WaveformHandler>({ s in
        switch s {
        case .file(let u), .remote(let u): return (sampleWaveform, u)
        }
    })
    let requests = Locked<[TranscribeRequest]>([])
    let clears = Locked(0)

    func transcribe(_ r: TranscribeRequest, onEvent: @escaping @Sendable (TranscribeEvent) -> Void) async throws -> String {
        requests.mutate { $0.append(r) }
        return try await transcribeHandler.get(r, onEvent)
    }

    func waveform(for s: MediaSource, buckets: Int) async throws -> (Waveform, previewURL: URL) {
        try await waveformHandler.get(s)
    }

    func clearPreviewCache() async { clears.mutate { $0 += 1 } }
}

private final class FakeKeyStore: APIKeyStoring, @unchecked Sendable {
    let key: Locked<String?>
    init(_ key: String? = nil) { self.key = Locked(key) }
    func save(_ k: String) throws {
        let t = k.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw APIKeyError.empty }
        key.set(t)
    }
    func remove() throws { key.set(nil) }
    func get() -> String? { key.get }
}

private final class FakeSummarizer: Summarizing, @unchecked Sendable {
    let handler = Locked<@Sendable (String, SummaryKind) async throws -> Summary>({ _, kind in
        Summary(kind: kind, overview: "An overview.", topics: [], createdAt: 1)
    })
    let calls = Locked<[(String, String, SummaryKind)]>([])

    func summarize(_ transcript: String, apiKey: String, kind: SummaryKind) async throws -> Summary {
        calls.mutate { $0.append((transcript, apiKey, kind)) }
        return try await handler.get(transcript, kind)
    }
}

private let episode = ResolvedEpisode(
    mediaURL: URL(string: "https://cdn.example.com/ep42.mp3")!,
    title: "Episode 42", show: "The Show", service: "Apple Podcasts")

private final class FakeResolver: PodcastResolving, @unchecked Sendable {
    let resolveHandler = Locked<@Sendable (String) async throws -> ResolvedEpisode>({ _ in episode })
    let expandHandler = Locked<@Sendable (String) async throws -> String>({ $0 })
    let resolved = Locked<[String]>([])

    func resolve(_ url: String) async throws -> ResolvedEpisode {
        resolved.mutate { $0.append(url) }
        return try await resolveHandler.get(url)
    }

    func expandShortLink(_ url: String) async throws -> String {
        try await expandHandler.get(url)
    }
}

private let appleEpisodeLink = "https://podcasts.apple.com/us/podcast/the-show/id123?i=456"
private let spotifyShowLink = "https://open.spotify.com/show/0123456789abcdefghijkl"

// MARK: Rig

@MainActor
private final class Rig {
    let dir: URL
    let engine = FakeEngine()
    let keys: FakeKeyStore
    let summarizer = FakeSummarizer()
    let resolver = FakeResolver()
    let history: HistoryStore
    let settingsStore: SettingsStore
    let defaults: UserDefaults
    let model: AppModel
    var finished: [(JobOutcome, String)] = []

    init(key: String? = nil, history: HistoryStore? = nil, settings: ((inout Settings) -> Void)? = nil,
         defaults: UserDefaults? = nil) {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appmodel-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        keys = FakeKeyStore(key)
        self.history = history ?? HistoryStore(fileURL: dir.appendingPathComponent("history.json"))
        settingsStore = SettingsStore(fileURL: dir.appendingPathComponent("config.json"))
        if let settings {
            var s = Settings()
            settings(&s)
            settingsStore.save(s)
        }
        self.defaults = defaults ?? UserDefaults(suiteName: "appmodel-\(UUID().uuidString)")!
        model = AppModel(engine: engine, history: self.history, settingsStore: settingsStore,
                         keyStore: keys, summarizer: summarizer, podcasts: resolver, defaults: self.defaults)
        model.onJobFinished = { [unowned self] outcome, name in finished.append((outcome, name)) }
    }

    func file(_ name: String, bytes: Int = 5) -> URL {
        let url = dir.appendingPathComponent(name)
        try! Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    /// Loads talk.mp3 and returns its URL.
    @discardableResult
    func loadTalk() async -> URL {
        let url = file("talk.mp3")
        await model.load(.file(url))
        return url
    }

    /// Loads and transcribes talk.mp3 with the default fake ("hello world").
    func transcribedTalk() async {
        await loadTalk()
        await model.transcribe()
    }
}

/// Polls until `cond` holds (the model applies some results on a later main-actor turn).
@MainActor
private func until(_ what: String = "", _ cond: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(3)
    while !cond() {
        if ContinuousClock.now > deadline {
            Issue.record("timed out waiting \(what)")
            return
        }
        try? await Task.sleep(for: .milliseconds(2))
    }
}

/// Lets any stray main-actor work run.
@MainActor
private func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(30))
}

// MARK: Tests

@MainActor
@Suite struct AppModelTests {
    // MARK: Loading

    @Test func loadSetsLoadedWithWaveform() async throws {
        let rig = Rig()
        let url = await rig.loadTalk()
        let media = try #require(rig.model.media)
        #expect(rig.model.state == .loaded)
        #expect(media.name == "talk.mp3")
        #expect(media.fileName == "talk")
        #expect(media.byteSize == 5)
        #expect(media.subtitle == "MP3 · 0.0 MB")
        #expect(media.source == .file(url))
        #expect(media.waveform == sampleWaveform)
        #expect(media.previewURL == url)
        #expect(media.isVideo == false)
        #expect(rig.model.start == nil && rig.model.end == nil)
    }

    @Test func videoFileIsVideo() async throws {
        let rig = Rig()
        await rig.model.load(.file(rig.file("clip.MOV")))
        #expect(try #require(rig.model.media).isVideo)
    }

    @Test func unreadableFileShowsError() async {
        let rig = Rig()
        await rig.model.load(.file(rig.dir.appendingPathComponent("missing.mp3")))
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
        #expect(rig.model.errorMessage?.hasPrefix("Could not read file: ") == true)
    }

    @Test func nonFiniteWaveformIsIgnored() async throws {
        let rig = Rig()
        rig.engine.waveformHandler.set({ _ in (Waveform(peaks: [0.1], duration: .nan), URL(fileURLWithPath: "/x")) })
        await rig.loadTalk()
        #expect(rig.model.state == .loaded)
        #expect(try #require(rig.model.media).waveform == nil)
    }

    @Test func loadIgnoredWhileTranscribing() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.engine.transcribeHandler.set({ _, _ in await gate.wait(); return "done" })
        await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("transcribing") { rig.model.state == .transcribing }
        await rig.model.load(.file(rig.file("other.mp3")))
        await rig.model.loadLink("https://example.com/a.mp3")
        rig.model.close()
        #expect(rig.model.media?.name == "talk.mp3")
        #expect(rig.model.state == .transcribing)
        await gate.open()
        await run.value
        #expect(rig.model.state == .transcribed)
    }

    @Test func remoteLinkLoadsAsStream() async throws {
        let rig = Rig()
        await rig.model.loadLink("  https://example.com/audio/show%20one.mp3  ")
        let media = try #require(rig.model.media)
        #expect(rig.model.state == .loaded)
        #expect(media.source == .remote(URL(string: "https://example.com/audio/show%20one.mp3")!))
        #expect(media.name == "show one.mp3")
        #expect(media.fileName == "show one")
        #expect(media.subtitle == "example.com")
    }

    @Test func invalidLinkShowsError() async {
        let rig = Rig()
        await rig.model.loadLink("not a link")
        #expect(rig.model.errorMessage == "Invalid URL.")
        #expect(rig.model.state == .empty)
    }

    @Test func closeCancelsPreviewAndClearsCache() async throws {
        let rig = Rig()
        await rig.transcribedTalk()
        rig.model.close()
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
        #expect(rig.model.transcript == "")
        #expect(rig.model.currentHistoryID == nil)
        await until("cache cleared") { rig.engine.clears.get == 1 }
    }

    // MARK: Transcribing

    @Test func transcribeSucceeds() async throws {
        let rig = Rig()
        let gate = Gate()
        let s1 = Segment(start: 0, end: 2, text: "hello")
        let s2 = Segment(start: 2, end: 4, text: "world")
        rig.engine.transcribeHandler.set({ _, onEvent in
            onEvent(.progress(0))
            onEvent(.segment(s1))
            onEvent(.segment(s2))
            await gate.wait()
            return "hello world"
        })
        let url = await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("live segments") { rig.model.liveSegments == [s1, s2] }
        #expect(rig.model.state == .transcribing)
        await gate.open()
        await run.value

        #expect(rig.model.state == .transcribed)
        #expect(rig.model.transcript == "hello world")
        #expect(rig.model.liveSegments.isEmpty)
        #expect(rig.model.progressLabel == nil)
        let entries = rig.history.list()
        #expect(entries.count == 1)
        let entry = try #require(entries.first)
        #expect(entry.name == "talk.mp3")
        #expect(entry.fileName == "talk")
        #expect(entry.source == url.path)
        #expect(rig.model.currentHistoryID == entry.id)
        #expect(rig.model.recents.map(\.id) == [entry.id])
        #expect(rig.finished.count == 1)
        #expect(rig.finished.first?.0 == .done)
        #expect(rig.finished.first?.1 == "talk.mp3")
    }

    @Test func transcribePassesTrimAndSettings() async throws {
        let rig = Rig(settings: { $0.language = "de" })
        await rig.loadTalk()
        rig.model.start = 1.5
        rig.model.end = 4
        await rig.model.transcribe()
        let r = try #require(rig.engine.requests.get.first)
        #expect(r.start == 1.5 && r.end == 4)
        #expect(r.settings.language == "de")
    }

    @Test func cancelReturnsToLoadedWithoutError() async {
        let rig = Rig()
        rig.engine.transcribeHandler.set({ _, _ in
            try await Task.sleep(for: .seconds(30))
            return "never"
        })
        await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("transcribing") { rig.model.state == .transcribing }
        rig.model.cancel()
        await run.value
        #expect(rig.model.state == .loaded)
        #expect(rig.model.errorMessage == nil)
        #expect(rig.history.list().isEmpty)
        #expect(rig.finished.map(\.0) == [.cancelled])
    }

    @Test func engineErrorReturnsToLoadedWithMessage() async {
        let rig = Rig()
        rig.engine.transcribeHandler.set({ _, _ in throw TranscribeError.conversionFailed })
        await rig.loadTalk()
        await rig.model.transcribe()
        #expect(rig.model.state == .loaded)
        #expect(rig.model.errorMessage == TranscribeError.conversionFailed.errorDescription)
        #expect(rig.finished.map(\.0) == [.failed])
    }

    @Test func progressEventsMapToLabels() async {
        let rig = Rig()
        let gates = [Gate(), Gate(), Gate()]
        rig.engine.transcribeHandler.set({ _, onEvent in
            onEvent(.downloadingModel(40)); await gates[0].wait()
            onEvent(.progress(2)); await gates[1].wait()
            onEvent(.progress(50)); await gates[2].wait()
            return "text"
        })
        await rig.model.loadLink("https://example.com/a.mp3")
        let run = Task { await rig.model.transcribe() }
        await until("download label") { rig.model.progressLabel == "Downloading model… 40%" }
        #expect(rig.model.progressFraction == 0.4)
        await gates[0].open()
        await until("fetching label") { rig.model.progressLabel == "Fetching audio…" }
        await gates[1].open()
        await until("transcribing label") { rig.model.progressLabel == "Transcribing… 50%" }
        #expect(rig.model.progressFraction == 0.5)
        await gates[2].open()
        await run.value
    }

    @Test func fileSourceSaysPreparingAudio() async {
        let rig = Rig()
        let gate = Gate()
        rig.engine.transcribeHandler.set({ _, onEvent in onEvent(.progress(2)); await gate.wait(); return "t" })
        await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("preparing label") { rig.model.progressLabel == "Preparing audio…" }
        await gate.open()
        await run.value
    }

    @Test func historyWriteFailureIsReportedNotFatal() async throws {
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("blocker-\(UUID().uuidString)")
        try Data().write(to: blocker)
        let rig = Rig(history: HistoryStore(fileURL: blocker.appendingPathComponent("history.json")))
        await rig.transcribedTalk()
        #expect(rig.model.state == .transcribed)
        #expect(rig.model.transcript == "hello world")
        #expect(rig.model.currentHistoryID == nil)
        #expect(rig.model.errorMessage != nil)
    }

    // MARK: History

    @Test func keepHistoryOffClearsAndStopsSaving() async throws {
        let rig = Rig()
        await rig.transcribedTalk()
        #expect(rig.model.recents.count == 1)
        rig.model.settings.keepHistory = false
        #expect(rig.model.recents.isEmpty)
        #expect(rig.history.list().isEmpty)
        #expect(rig.settingsStore.load().keepHistory == false)
        await rig.loadTalk()
        await rig.model.transcribe()
        #expect(rig.history.list().isEmpty)
        #expect(rig.model.currentHistoryID == nil)
    }

    @Test func settingsChangesAreSaved() {
        let rig = Rig()
        rig.model.settings.timestamps = true
        #expect(rig.settingsStore.load().timestamps == true)
    }

    @Test func launchDoesNotWriteSettings() {
        let rig = Rig()
        #expect(!FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("config.json").path))
        #expect(rig.model.settings == Settings())
    }

    @Test func launchReadsSavedSettings() {
        let rig = Rig(settings: { $0.model = .small })
        #expect(rig.model.settings.model == .small)
    }

    @Test func editTranscriptSavesToHistory() async throws {
        let rig = Rig()
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        rig.model.editTranscript("hello there")
        #expect(rig.model.transcript == "hello there")
        #expect(rig.history.get(id)!.text == "hello there")
    }

    @Test func openRecentRestoresTranscriptAndSummaries() async throws {
        let rig = Rig()
        let id = try #require(rig.history.add(name: "Talk", fileName: "talk", source: "https://x.com/a.mp3", text: "saved"))
        let s = Summary(kind: .notes, overview: "o", topics: [], createdAt: 1)
        rig.history.updateSummary(id, kind: .notes, summary: s)
        rig.model.openRecent(id)
        #expect(rig.model.state == .transcribed)
        #expect(rig.model.transcript == "saved")
        #expect(rig.model.currentHistoryID == id)
        #expect(rig.model.media?.name == "Talk")
        #expect(rig.model.media?.fileName == "talk")
        #expect(rig.model.media?.source == .remote(URL(string: "https://x.com/a.mp3")!))
        #expect(rig.model.summaries.notes == s)
        #expect(rig.model.summaryShown == .notes)
    }

    @Test func removeRecentRemovesIt() async throws {
        let rig = Rig()
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        rig.model.removeRecent(id)
        #expect(rig.model.recents.isEmpty)
        #expect(rig.history.get(id) == nil)
        #expect(rig.model.currentHistoryID == nil)
    }

    // MARK: Podcast links

    @Test func episodeLinkResolvesThenLoads() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.resolver.resolveHandler.set({ _ in await gate.wait(); return episode })
        let run = Task { await rig.model.loadLink("  \(appleEpisodeLink)\n") }
        await until("resolving") { rig.model.state == .resolving }
        #expect(rig.model.media?.name == "Finding episode…")
        #expect(rig.model.media?.subtitle == "Apple Podcasts")
        await gate.open()
        await run.value

        #expect(rig.resolver.resolved.get == [appleEpisodeLink])
        let media = try #require(rig.model.media)
        #expect(rig.model.state == .loaded)
        #expect(media.name == "Episode 42")
        #expect(media.subtitle == "Apple Podcasts · The Show")
        #expect(media.source == .remote(episode.mediaURL))
        #expect(media.waveform == sampleWaveform)

        await rig.model.transcribe()
        let entry = try #require(rig.history.list().first)
        #expect(entry.source == episode.mediaURL.absoluteString)
        #expect(entry.name == "Episode 42")
        #expect(entry.fileName == "Episode 42")
    }

    @Test func showLinkKeepsCurrentMedia() async throws {
        let rig = Rig()
        await rig.loadTalk()
        await rig.model.loadLink(spotifyShowLink)
        #expect(rig.model.errorMessage == PodcastError.showLink.errorDescription)
        #expect(rig.model.state == .loaded)
        #expect(rig.model.media?.name == "talk.mp3")
        #expect(rig.resolver.resolved.get.isEmpty)
    }

    @Test func shortLinkIsExpandedThenClassified() async throws {
        let rig = Rig()
        rig.resolver.expandHandler.set({ _ in appleEpisodeLink })
        await rig.model.loadLink("https://spotify.link/abc")
        #expect(rig.resolver.resolved.get == [appleEpisodeLink])
        #expect(rig.model.media?.name == "Episode 42")

        rig.resolver.expandHandler.set({ _ in spotifyShowLink })
        await rig.model.loadLink("https://spotify.link/def")
        #expect(rig.model.errorMessage == PodcastError.showLink.errorDescription)
        #expect(rig.model.media?.name == "Episode 42")
    }

    @Test func failedResolveGoesEmptyWithError() async {
        let rig = Rig()
        await rig.loadTalk()
        rig.resolver.resolveHandler.set({ _ in throw PodcastError.episodeNotFound })
        await rig.model.loadLink(appleEpisodeLink)
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
        #expect(rig.model.errorMessage == PodcastError.episodeNotFound.errorDescription)
    }

    // MARK: Summaries

    @Test func autoSummarizeRunsAfterTranscribing() async throws {
        let rig = Rig(key: "sk-test", settings: { $0.autoSummarize = true; $0.autoSummarizeKind = .notes })
        await rig.transcribedTalk()
        let calls = rig.summarizer.calls.get
        #expect(calls.count == 1)
        #expect(calls.first?.0 == "hello world")
        #expect(calls.first?.1 == "sk-test")
        #expect(calls.first?.2 == .notes)
        #expect(rig.model.summaries.notes?.overview == "An overview.")
        let id = try #require(rig.model.currentHistoryID)
        #expect(rig.history.get(id)?.summaries.notes?.overview == "An overview.")
        #expect(rig.model.summaryRunning == nil)
    }

    @Test func autoSummarizeSkipsSilence() async {
        let rig = Rig(key: "sk-test", settings: { $0.autoSummarize = true })
        rig.engine.transcribeHandler.set({ _, _ in "(no speech detected)" })
        await rig.transcribedTalk()
        await settle()
        #expect(rig.summarizer.calls.get.isEmpty)
    }

    @Test func noKeyDisablesSummarizeButSavedSummariesShow() async throws {
        let rig = Rig()
        #expect(rig.model.hasAPIKey == false)
        await rig.transcribedTalk()
        #expect(rig.model.summaryCard.showSummarizeButton)
        #expect(rig.model.summaryCard.summarizeEnabled == false)
        await rig.model.summarize(.overview)
        #expect(rig.summarizer.calls.get.isEmpty)

        let id = try #require(rig.history.add(name: "A", fileName: "a", source: "/a.mp3", text: "words here"))
        rig.history.updateSummary(id, kind: .overview, summary: Summary(kind: .overview, overview: "o", topics: [], createdAt: 1))
        rig.model.openRecent(id)
        #expect(rig.model.summaryCard.card == .summary)
        #expect(rig.model.summaryCard.summarizeEnabled == false)
        #expect(rig.model.summaryCard.canRegenerate == false)
    }

    @Test func runningNotesBlocksOverviewAndKeepsLastChosen() async throws {
        let rig = Rig(key: "sk-test")
        let gate = Gate()
        rig.summarizer.handler.set({ _, kind in
            await gate.wait()
            return Summary(kind: kind, overview: "n", topics: [], createdAt: 1)
        })
        await rig.transcribedTalk()
        #expect(rig.model.lastChosenKind == .overview)
        let run = Task { await rig.model.summarize(.notes) }
        await until("running") { rig.model.summaryRunning == .notes && rig.summarizer.calls.get.count == 1 }
        #expect(rig.model.summaryShown == .notes)
        #expect(rig.model.lastChosenKind == .overview)
        #expect(rig.defaults.string(forKey: "summaryKind") == nil)
        #expect(rig.model.summaryCard.card == .running)

        rig.model.chooseSummaryKind(.overview)
        #expect(rig.model.summaryCard.blockedBy == .notes)
        #expect(rig.model.lastChosenKind == .overview)
        #expect(rig.defaults.string(forKey: "summaryKind") == "overview")

        // Only one kind runs at a time.
        await rig.model.summarize(.overview)
        #expect(rig.summarizer.calls.get.count == 1)

        await gate.open()
        await run.value
        #expect(rig.model.summaries.notes?.overview == "n")
        #expect(rig.model.summaryRunning == nil)
    }

    @Test func summaryErrorIsKeptPerKind() async {
        let rig = Rig(key: "sk-test")
        rig.summarizer.handler.set({ _, _ in throw SummaryFailure(message: "Hit the API rate limit. Wait a minute and try again.") })
        await rig.transcribedTalk()
        await rig.model.summarize(.overview)
        #expect(rig.model.summaryErrors[.overview] == "Hit the API rate limit. Wait a minute and try again.")
        #expect(rig.model.summaryCard.card == .error)
    }

    @Test func cancelSummaryStopsRunWithoutError() async {
        let rig = Rig(key: "sk-test")
        rig.summarizer.handler.set({ _, _ in try await Task.sleep(for: .seconds(30)); throw CancellationError() })
        await rig.transcribedTalk()
        let run = Task { await rig.model.summarize(.overview) }
        await until("running") { rig.model.summaryRunning == .overview }
        rig.model.cancelSummary()
        #expect(rig.model.summaryRunning == nil)
        await run.value
        #expect(rig.model.summaryErrors.isEmpty)
        #expect(rig.model.summaries.isEmpty)
    }

    @Test func removeAPIKeyCancelsRunningSummary() async throws {
        let rig = Rig(key: "sk-test", settings: { $0.autoSummarize = true })
        let gate = Gate()
        rig.engine.transcribeHandler.set({ _, _ in "hello world" })
        rig.summarizer.handler.set({ _, kind in
            await gate.wait()
            return Summary(kind: kind, overview: "late", topics: [], createdAt: 1)
        })
        await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("summary running") { rig.model.summaryRunning == .overview }
        rig.model.removeAPIKey()
        #expect(rig.model.hasAPIKey == false)
        #expect(rig.keys.get() == nil)
        #expect(rig.model.summaryRunning == nil)
        #expect(rig.model.settings.autoSummarize == true)
        await gate.open()
        await run.value
        #expect(rig.model.summaries.isEmpty)
        let id = try #require(rig.model.currentHistoryID)
        #expect(rig.history.get(id)?.summaries.isEmpty == true)
    }

    @Test func saveAPIKeyReportsErrors() {
        let rig = Rig()
        #expect(rig.model.saveAPIKey("   ") == "Enter an API key.")
        #expect(rig.model.hasAPIKey == false)
        #expect(rig.model.saveAPIKey("sk-ant-1") == nil)
        #expect(rig.model.hasAPIKey)
        #expect(rig.keys.get() == "sk-ant-1")
    }

    @Test func collapsedAndLastChosenArePersisted() {
        let defaults = UserDefaults(suiteName: "appmodel-\(UUID().uuidString)")!
        let rig = Rig(defaults: defaults)
        #expect(rig.model.summaryCollapsed == false)
        rig.model.toggleSummaryCollapsed()
        rig.model.chooseSummaryKind(.notes)
        #expect(defaults.bool(forKey: "summaryCollapsed"))
        #expect(defaults.string(forKey: "summaryKind") == "notes")

        let again = Rig(defaults: defaults)
        #expect(again.model.summaryCollapsed)
        #expect(again.model.lastChosenKind == .notes)
        #expect(again.model.summaryShown == .notes)
    }

    // MARK: Recording

    @Test func recordingThenLoad() async throws {
        let rig = Rig()
        await rig.loadTalk()
        let gen = rig.model.mediaGeneration
        rig.model.beginRecording()
        #expect(rig.model.state == .recording)
        #expect(rig.model.media == nil)
        #expect(rig.model.mediaGeneration > gen)
        await rig.model.finishRecording(rig.file("recording-1.m4a"))
        #expect(rig.model.state == .loaded)
        #expect(rig.model.media?.name == "recording-1.m4a")

        rig.model.beginRecording()
        await rig.model.finishRecording(nil)
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
    }

    @Test func commandsFollowState() async {
        let rig = Rig()
        #expect(rig.model.commands == CommandAvailability(state: .empty, settingsOpen: false))
        await rig.loadTalk()
        #expect(rig.model.commands.transcribe)
        rig.model.settingsOpen = true
        #expect(rig.model.commands.transcribe == false)
    }

    // MARK: Late results (Review Focus 4)

    @Test func lateWaveformAfterAnotherLoadIsDropped() async throws {
        let rig = Rig()
        let gate = Gate()
        let a = rig.file("a.mp3"), b = rig.file("b.mp3")
        let stale = Waveform(peaks: [1], duration: 99)
        rig.engine.waveformHandler.set({ s in
            if s == .file(a) { await gate.wait(); return (stale, a) }
            return (sampleWaveform, b)
        })
        let first = Task { await rig.model.load(.file(a)) }
        await until("a loaded") { rig.model.media?.name == "a.mp3" }
        await rig.model.load(.file(b))
        await gate.open()
        await first.value
        await settle()
        #expect(rig.model.media?.name == "b.mp3")
        #expect(rig.model.media?.waveform == sampleWaveform)
        #expect(rig.model.media?.previewURL == b)
    }

    @Test func lateWaveformAfterCloseIsDropped() async {
        let rig = Rig()
        let gate = Gate()
        rig.engine.waveformHandler.set({ s in await gate.wait(); return (sampleWaveform, URL(fileURLWithPath: "/a")) })
        let first = Task { await rig.model.load(.file(rig.file("a.mp3"))) }
        await until("a loaded") { rig.model.state == .loaded }
        rig.model.close()
        await gate.open()
        await first.value
        await settle()
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
    }

    @Test func lateResolveAfterCloseIsDropped() async {
        let rig = Rig()
        let gate = Gate()
        rig.resolver.resolveHandler.set({ _ in await gate.wait(); return episode })
        let run = Task { await rig.model.loadLink(appleEpisodeLink) }
        await until("resolving") { rig.model.state == .resolving }
        rig.model.close()
        await gate.open()
        await run.value
        await settle()
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
        #expect(rig.model.errorMessage == nil)
        #expect(rig.history.list().isEmpty)
    }

    @Test func lateResolveFailureAfterAnotherLoadIsDropped() async {
        let rig = Rig()
        let gate = Gate()
        rig.resolver.resolveHandler.set({ _ in await gate.wait(); throw PodcastError.network })
        let run = Task { await rig.model.loadLink(appleEpisodeLink) }
        await until("resolving") { rig.model.state == .resolving }
        await rig.loadTalk()
        await gate.open()
        await run.value
        #expect(rig.model.state == .loaded)
        #expect(rig.model.media?.name == "talk.mp3")
        #expect(rig.model.errorMessage == nil)
    }

    @Test func lateResolveSuccessAfterAnotherLoadIsDropped() async {
        let rig = Rig()
        let gate = Gate()
        rig.resolver.resolveHandler.set({ _ in await gate.wait(); return episode })
        let run = Task { await rig.model.loadLink(appleEpisodeLink) }
        await until("resolving") { rig.model.state == .resolving }
        await rig.loadTalk()
        await gate.open()
        await run.value
        #expect(rig.model.media?.name == "talk.mp3")
        #expect(rig.model.media?.source != .remote(episode.mediaURL))
    }

    @Test func lateSummaryAfterCloseIsDropped() async throws {
        let rig = Rig(key: "sk-test")
        let gate = Gate()
        rig.summarizer.handler.set({ _, kind in
            await gate.wait()
            return Summary(kind: kind, overview: "late", topics: [], createdAt: 1)
        })
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        let run = Task { await rig.model.summarize(.overview) }
        await until("running") { rig.model.summaryRunning == .overview }
        rig.model.close()
        await gate.open()
        await run.value
        #expect(rig.model.summaries.isEmpty)
        #expect(rig.model.summaryRunning == nil)
        #expect(rig.history.get(id)?.summaries.isEmpty == true)
    }

    @Test func lateSummaryAfterAnotherLoadIsDropped() async throws {
        let rig = Rig(key: "sk-test")
        let gate = Gate()
        rig.summarizer.handler.set({ _, kind in
            await gate.wait()
            return Summary(kind: kind, overview: "late", topics: [], createdAt: 1)
        })
        await rig.transcribedTalk()
        let oldID = try #require(rig.model.currentHistoryID)
        let run = Task { await rig.model.summarize(.overview) }
        await until("running") { rig.model.summaryRunning == .overview }
        await rig.model.load(.file(rig.file("b.mp3")))
        await gate.open()
        await run.value
        #expect(rig.model.media?.name == "b.mp3")
        #expect(rig.model.summaries.isEmpty)
        #expect(rig.model.summaryErrors.isEmpty)
        #expect(rig.history.get(oldID)?.summaries.isEmpty == true)
        #expect(rig.history.list().count == 1)
    }

    @Test func lateLiveSegmentAfterRunIsDropped() async {
        let rig = Rig()
        rig.engine.transcribeHandler.set({ _, onEvent in
            // A reader thread still delivering after the run returned.
            Thread.detachNewThread {
                Thread.sleep(forTimeInterval: 0.05)
                onEvent(.segment(Segment(start: 0, end: 1, text: "stale")))
                onEvent(.progress(99))
            }
            return "done"
        })
        await rig.transcribedTalk()
        try? await Task.sleep(for: .milliseconds(150))
        await settle()
        #expect(rig.model.liveSegments.isEmpty)
        #expect(rig.model.progressLabel == nil)
        #expect(rig.model.state == .transcribed)
    }
}
