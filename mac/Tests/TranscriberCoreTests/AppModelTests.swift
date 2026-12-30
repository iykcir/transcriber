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

/// Writes a few bytes to its file when it begins; each step can be held on a gate or made to fail.
@MainActor
private final class FakeRecorder: AudioRecording {
    let source: RecordingSource
    let fileURL: URL
    var onInterrupted: ((Error) -> Void)?
    var elapsedValue: TimeInterval = 0
    private(set) var elapsedReads = 0
    var elapsed: TimeInterval {
        elapsedReads += 1
        return elapsedValue
    }
    var beginGate: Gate?
    var beginError: Error?
    var endGate: Gate?
    var endError: Error?
    var endReturnsNil = false
    var receivedAudio = true
    private(set) var began = 0, ended = 0, discarded = 0, abandoned = 0

    init(source: RecordingSource, fileURL: URL) {
        self.source = source
        self.fileURL = fileURL
    }

    func begin() async throws {
        began += 1
        try Data([1, 2, 3]).write(to: fileURL)
        if let beginGate { await beginGate.wait() }
        if let beginError { throw beginError }
    }

    func end() async throws -> URL? {
        ended += 1
        if let endGate { await endGate.wait() }
        if let endError { throw endError }
        return endReturnsNil ? nil : fileURL
    }

    func discard() async { discarded += 1 }
    func abandon() { abandoned += 1 }
}

private let appleEpisodeLink = "https://podcasts.apple.com/us/podcast/the-show/id123?i=456"
private let spotifyShowLink = "https://open.spotify.com/show/0123456789abcdefghijkl"

// MARK: Rig

private func httpResponse(_ url: URL, status: Int) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
}

@MainActor
private final class Rig {
    let dir: URL
    let suiteName: String
    let engine = FakeEngine()
    let keys: FakeKeyStore
    let summarizer = FakeSummarizer()
    let resolver = FakeResolver()
    /// Every request the model fetches. The default fails, so no test touches the network.
    let fetchHandler = Locked<Fetch>({ _ in throw URLError(.notConnectedToInternet) })
    let fetched = Locked<[URLRequest]>([])
    let history: HistoryStore
    let settingsStore: SettingsStore
    let defaults: UserDefaults
    let model: AppModel
    var finished: [(JobOutcome, String)] = []
    var recorders: [FakeRecorder] = []
    /// Applied to each recorder the model asks for, before it begins.
    var configureRecorder: ((FakeRecorder) -> Void)?

    /// `historyBlocked` / `settingsBlocked` put the store's file under a regular file, so writes fail.
    init(key: String? = nil, historyBlocked: Bool = false, settingsBlocked: Bool = false,
         settings: ((inout Settings) -> Void)? = nil, suiteName: String? = nil) {
        dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("appmodel-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let blocker = dir.appendingPathComponent("blocker")
        try! Data().write(to: blocker)
        keys = FakeKeyStore(key)
        history = HistoryStore(fileURL: (historyBlocked ? blocker : dir).appendingPathComponent("history.json"))
        let configURL = (settingsBlocked ? blocker : dir).appendingPathComponent("config.json")
        if let settings {
            var s = Settings()
            settings(&s)
            SettingsStore(fileURL: dir.appendingPathComponent("seed.json")).save(s)
            if !settingsBlocked {
                try! FileManager.default.moveItem(at: dir.appendingPathComponent("seed.json"), to: configURL)
            }
        }
        settingsStore = SettingsStore(fileURL: configURL)
        self.suiteName = suiteName ?? "appmodel-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: self.suiteName)!
        let fetchHandler = self.fetchHandler, fetched = self.fetched
        model = AppModel(engine: engine, history: history, settingsStore: settingsStore,
                         keyStore: keys, summarizer: summarizer, podcasts: resolver, defaults: defaults,
                         fetch: { request in
                             fetched.mutate { $0.append(request) }
                             return try await fetchHandler.get(request)
                         })
        model.onJobFinished = { [unowned self] outcome, name in finished.append((outcome, name)) }
        model.recordingDirectory = dir
        model.recordingTickInterval = .milliseconds(5)
        model.makeRecorder = { [unowned self] source, url in
            let recorder = FakeRecorder(source: source, fileURL: url)
            configureRecorder?(recorder)
            recorders.append(recorder)
            return recorder
        }
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: dir)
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

    /// Quitting mid-run cancels it (killing ffmpeg and whisper, deleting the temp WAV) and
    /// waits for the run to end before the process exits.
    @Test func cancelForQuitStopsTheRunAndWaitsForIt() async throws {
        let rig = Rig()
        let sawCancel = Locked(false)
        rig.engine.transcribeHandler.set({ _, _ in
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            sawCancel.set(true)
            throw CancellationError()
        })
        await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("transcribing") { rig.model.state == .transcribing }
        let stateAfter = await quitting(rig.model)
        #expect(sawCancel.get == true)
        #expect(stateAfter == .loaded)
        await run.value
    }

    /// Calls `cancelForQuit` the way AppKit delivers willTerminate: from a run loop source on
    /// the main thread, not from inside a main-queue job (which a nested run loop can't drain
    /// around). Returns the state right after it returned.
    private func quitting(_ model: AppModel) async -> AppState {
        await withCheckedContinuation { c in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    model.cancelForQuit(timeout: 2)
                    c.resume(returning: model.state)
                }
            }
        }
    }

    @Test func cancelForQuitDoesNothingWhenNotTranscribing() async {
        let rig = Rig()
        await rig.loadTalk()
        rig.model.cancelForQuit(timeout: 2)
        #expect(rig.model.state == .loaded)
        #expect(rig.model.progressLabel == nil)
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
        rig.model.setTrim(start: 1.5, end: 4)
        await rig.model.transcribe()
        let r = try #require(rig.engine.requests.get.first)
        #expect(r.start == 1.5 && r.end == 4)
        #expect(r.settings.language == "de")
    }

    @Test func setTrimNormalisesAndClamps() async {
        let rig = Rig()
        await rig.loadTalk() // duration 12
        rig.model.setTrim(start: 6, end: 9)
        #expect(rig.model.start == 6 && rig.model.end == 9)
        rig.model.setTrim(start: 0, end: 12)
        #expect(rig.model.start == nil && rig.model.end == nil)
        rig.model.setTrim(start: -1, end: 6)
        #expect(rig.model.start == nil && rig.model.end == 6)
        rig.model.setTrim(start: 5, end: 5.1)
        #expect(rig.model.start == 5 && rig.model.end == 5.5)
    }

    @Test func fullFileSelectionPassesNoTrim() async throws {
        let rig = Rig()
        await rig.loadTalk()
        rig.model.setTrim(start: 0.01, end: 11.99)
        await rig.model.transcribe()
        let r = try #require(rig.engine.requests.get.first)
        #expect(r.start == nil && r.end == nil)
    }

    @Test func setTrimIsIgnoredUnlessLoaded() async {
        let rig = Rig()
        rig.model.setTrim(start: 1, end: 2)
        #expect(rig.model.start == nil && rig.model.end == nil) // empty
        await rig.transcribedTalk()
        rig.model.setTrim(start: 1, end: 2)
        #expect(rig.model.start == nil && rig.model.end == nil) // transcribed

        let running = Rig()
        running.engine.transcribeHandler.set({ _, _ in
            try await Task.sleep(for: .seconds(30))
            return "never"
        })
        await running.loadTalk()
        let run = Task { await running.model.transcribe() }
        await until("transcribing") { running.model.state == .transcribing }
        running.model.setTrim(start: 1, end: 2)
        #expect(running.model.start == nil && running.model.end == nil) // transcribing
        running.model.cancel()
        await run.value
    }

    @Test func setTrimInAFileShorterThanTheGapKeepsTheWholeFile() async {
        let rig = Rig()
        rig.engine.waveformHandler.set({ s in
            switch s { case .file(let u), .remote(let u): return (Waveform(peaks: [0.5], duration: 0.3), u) }
        })
        await rig.loadTalk()
        rig.model.setTrim(start: 0.1, end: 0.2)
        #expect(rig.model.start == nil && rig.model.end == nil)
    }

    @Test func setTrimIsIgnoredWithoutAWaveform() async {
        let rig = Rig()
        rig.engine.waveformHandler.set({ _ in throw URLError(.cannotDecodeContentData) })
        await rig.loadTalk()
        #expect(rig.model.state == .loaded && rig.model.media?.waveform == nil)
        rig.model.setTrim(start: 1, end: 2)
        #expect(rig.model.start == nil && rig.model.end == nil)
    }

    @Test func newMediaClearsTheTrim() async {
        let rig = Rig()
        await rig.loadTalk()
        rig.model.setTrim(start: 2, end: 4)
        await rig.model.load(.file(rig.file("other.mp3")))
        #expect(rig.model.start == nil && rig.model.end == nil)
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
        let rig = Rig(historyBlocked: true)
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
        await until("saved") { rig.history.get(id)?.text == "hello there" }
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

    @Test func openRecentWithBothKindsRestoresBothAndSwitchingMakesNoRequest() async throws {
        let rig = Rig(key: "sk-test")
        let id = try #require(rig.history.add(name: "Talk", fileName: "talk", source: "/talk.mp3", text: "saved"))
        let ov = Summary(kind: .overview, overview: "ov", topics: [], createdAt: 1)
        let nt = Summary(kind: .notes, overview: "nt", topics: [SummaryTopic(title: "A", startSec: 65, points: ["p1"])], createdAt: 2)
        rig.history.updateSummary(id, kind: .overview, summary: ov)
        rig.history.updateSummary(id, kind: .notes, summary: nt)
        rig.model.openRecent(id)
        #expect(rig.model.summaries.overview == ov)
        #expect(rig.model.summaries.notes == nt)
        rig.model.chooseSummaryKind(.notes)
        #expect(rig.model.summaryCard.card == .summary)
        // Export Markdown on Notes: the Notes section with nested points.
        let md = exportMarkdown(rig.model.transcript, title: "Talk", date: Date(timeIntervalSince1970: 0),
                                summary: exportSummary(rig.model.summaries, shown: rig.model.summaryShown))
        #expect(md.contains("## Notes\n\nnt\n\n- **1:05** A\n  - p1\n"))
        rig.model.chooseSummaryKind(.overview)
        #expect(rig.model.summaryCard.card == .summary)
        #expect(rig.summarizer.calls.get.isEmpty)
    }

    @Test func removingTheKeyKeepsBothKindsReadOnly() async throws {
        let rig = Rig(key: "sk-test")
        let id = try #require(rig.history.add(name: "Talk", fileName: "talk", source: "/talk.mp3", text: "saved"))
        rig.history.updateSummary(id, kind: .overview, summary: Summary(kind: .overview, overview: "ov", topics: [], createdAt: 1))
        rig.history.updateSummary(id, kind: .notes, summary: Summary(kind: .notes, overview: "nt", topics: [], createdAt: 2))
        rig.model.openRecent(id)
        rig.model.removeAPIKey()
        for kind in [SummaryKind.overview, .notes] {
            rig.model.chooseSummaryKind(kind)
            let card = rig.model.summaryCard
            #expect(card.card == .summary)
            #expect(card.canRegenerate == false)
            #expect(card.canMake == false)
        }
        #expect(rig.model.summaries.overview?.overview == "ov")
        #expect(rig.model.summaries.notes?.overview == "nt")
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
        let rig = Rig()
        #expect(rig.model.summaryCollapsed == false)
        rig.model.toggleSummaryCollapsed()
        rig.model.chooseSummaryKind(.notes)
        #expect(rig.defaults.bool(forKey: "summaryCollapsed"))
        #expect(rig.defaults.string(forKey: "summaryKind") == "notes")

        let again = Rig(suiteName: rig.suiteName)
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

    @Test func startTicksStopLoadsTheRecording() async throws {
        let rig = Rig()
        await rig.model.startRecording(.microphone)
        let recorder = try #require(rig.recorders.first)
        #expect(rig.model.state == .recording)
        #expect(recorder.source == .microphone && recorder.began == 1)
        #expect(recorder.fileURL.deletingLastPathComponent().standardizedFileURL == rig.dir.standardizedFileURL)
        #expect(recorder.fileURL.lastPathComponent.hasPrefix("recording-"))
        #expect(recorder.fileURL.pathExtension == "m4a")
        #expect(rig.model.recordingPanel == RecordingPanel(label: "Recording from microphone…", timer: "0:00"))

        recorder.elapsedValue = 65.4
        await until("timer") { rig.model.recordingPanel?.timer == "1:05" }

        await rig.model.stopRecording()
        #expect(recorder.ended == 1 && recorder.discarded == 0)
        #expect(rig.model.state == .loaded)
        #expect(rig.model.media?.source == .file(recorder.fileURL))
        #expect(rig.model.recordingPanel == nil)
        #expect(rig.model.recordingElapsed == 0)
        // Like Electron, the loaded recording stays in tmp (it's the file being transcribed).
        #expect(FileManager.default.fileExists(atPath: recorder.fileURL.path))

        // The timer stops with the recording.
        let reads = recorder.elapsedReads
        recorder.elapsedValue = 99
        await settle()
        #expect(recorder.elapsedReads == reads)
    }

    @Test func systemAudioShowsItsLabel() async {
        let rig = Rig()
        await rig.model.startRecording(.systemAudio)
        #expect(rig.recorders.first?.source == .systemAudio)
        #expect(rig.model.recordingPanel?.label == "Capturing system audio…")
        await rig.model.cancelRecording()
    }

    @Test func systemAudioRecordsAndTimesBeforeAnySampleAndHintsAfterThreeSeconds() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.receivedAudio = false }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        // Recording, with the timer running from the recorder's clock, before any sample.
        #expect(rig.model.state == .recording)
        recorder.elapsedValue = 2
        await until("timer") { rig.model.recordingPanel?.timer == "0:02" }
        #expect(rig.model.recordingPanel?.hint == nil)
        // Three silent seconds: a hint, not an error, and it keeps recording.
        recorder.elapsedValue = 3.2
        await until("hint") { rig.model.recordingPanel?.hint == noAudioHint }
        #expect(rig.model.state == .recording)
        #expect(rig.model.errorMessage == nil)
        #expect(recorder.ended == 0 && recorder.discarded == 0)
        // Audio arrives: the hint goes away.
        recorder.receivedAudio = true
        await until("hint cleared") { rig.model.recordingPanel?.hint == nil }
        await rig.model.stopRecording()
        #expect(rig.model.state == .loaded)
        #expect(rig.model.errorMessage == nil)
    }

    @Test func stoppingSystemAudioWithNoSamplesShowsTheDeniedCopyAndLoadsNothing() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.receivedAudio = false; $0.endReturnsNil = true }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        recorder.elapsedValue = 5
        await until("hint") { rig.model.recordingPanel?.hint != nil }
        await rig.model.stopRecording()
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
        #expect(rig.model.errorMessage
                == "System audio access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording.")
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
        #expect(rig.model.recordingPanel == nil)
    }

    /// A Stop before the hint could show (the first seconds, or while the stream starts) with
    /// nothing heard is just a Stop: no denied banner.
    @Test func aQuickSilentSystemAudioStopShowsNoError() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.receivedAudio = false; $0.endReturnsNil = true }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        recorder.elapsedValue = 2.9
        await until("timer") { rig.model.recordingElapsed == 2.9 }
        await rig.model.stopRecording()
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage == nil)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
    }

    @Test func aSilentSystemAudioStopAtTheHintDelayShowsTheDeniedCopy() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.receivedAudio = false; $0.endReturnsNil = true }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        recorder.elapsedValue = 3
        await until("hint") { rig.model.recordingPanel?.hint != nil }
        await rig.model.stopRecording()
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage == recordingErrorMessage(RecordingError.noSystemAudio, source: .systemAudio))
    }

    @Test func cancelDeletesTheFileAndReturnsToEmpty() async throws {
        let rig = Rig()
        await rig.loadTalk()
        await rig.model.startRecording(.microphone)
        let recorder = try #require(rig.recorders.first)
        #expect(FileManager.default.fileExists(atPath: recorder.fileURL.path))
        await rig.model.cancelRecording()
        #expect(recorder.discarded == 1 && recorder.ended == 0)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
        #expect(rig.model.recordingPanel == nil)
        #expect(rig.model.errorMessage == nil)
    }

    @Test func aFailedStartShowsTheBannerAndReturnsToEmpty() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.beginError = RecordingError.micDenied }
        await rig.model.startRecording(.microphone)
        let recorder = try #require(rig.recorders.first)
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage
                == "Microphone access denied. Check System Settings → Privacy & Security → Microphone.")
        #expect(recorder.discarded == 1)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
        #expect(rig.model.recordingPanel == nil)

        rig.configureRecorder = { $0.beginError = RecordingError.noSystemAudio }
        await rig.model.startRecording(.systemAudio)
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage
                == "System audio access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording.")
    }

    @Test func startingClearsAnOldBanner() async {
        let rig = Rig()
        rig.model.errorMessage = "old"
        await rig.model.startRecording(.microphone)
        #expect(rig.model.errorMessage == nil)
        await rig.model.cancelRecording()
    }

    @Test func aFailedStopShowsTheBannerAndDeletesTheFile() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.endError = RecordingError.captureFailed("The writer failed") }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        await rig.model.stopRecording()
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage == "Could not capture system audio: The writer failed")
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
    }

    @Test func aStopWithNothingRecordedReturnsToEmpty() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.endReturnsNil = true }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        await rig.model.stopRecording()
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage == nil)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
    }

    @Test func anInterruptionAfterSamplesLoadsWhatWasRecorded() async throws {
        let rig = Rig()
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        recorder.onInterrupted?(RecordingError.captureFailed("The stream stopped"))
        await until("loaded") { rig.model.state == .loaded }
        #expect(recorder.ended == 1 && recorder.discarded == 0)
        #expect(rig.model.media?.source == .file(recorder.fileURL))
        #expect(rig.model.errorMessage == nil)
        #expect(FileManager.default.fileExists(atPath: recorder.fileURL.path))
        // The timer stopped with the stream.
        let reads = recorder.elapsedReads
        await settle()
        #expect(recorder.elapsedReads == reads)
    }

    @Test func anInterruptionWithNothingRecordedShowsTheErrorAndCleansUp() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.endReturnsNil = true }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        recorder.onInterrupted?(RecordingError.captureFailed("The stream stopped"))
        await until("empty") { rig.model.state == .empty }
        #expect(recorder.ended == 1)
        #expect(rig.model.errorMessage == "Could not capture system audio: The stream stopped")
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
        #expect(rig.model.recordingPanel == nil)
    }

    @Test func aWriterFailureInterruptionShowsTheWritersError() async throws {
        let rig = Rig()
        rig.configureRecorder = { $0.endError = RecordingError.captureFailed("The writer failed") }
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        recorder.onInterrupted?(RecordingError.captureFailed("The writer failed"))
        await until("empty") { rig.model.state == .empty }
        #expect(rig.model.errorMessage == "Could not capture system audio: The writer failed")
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
    }

    @Test func anInterruptionWhileStoppingIsIgnored() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.configureRecorder = { $0.endGate = gate }
        await rig.model.startRecording(.microphone)
        let recorder = try #require(rig.recorders.first)
        let stop = Task { await rig.model.stopRecording() }
        await until("ending") { recorder.ended == 1 }
        recorder.onInterrupted?(RecordingError.micFailed("encode"))
        await settle()
        #expect(recorder.ended == 1)
        await gate.open()
        await stop.value
        #expect(rig.model.state == .loaded)
        #expect(rig.model.errorMessage == nil)
    }

    @Test func aStaleStartFailureAfterCancelAndNewMediaIsIgnored() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.configureRecorder = { $0.beginGate = gate; $0.beginError = RecordingError.noSystemAudio }
        let start = Task { await rig.model.startRecording(.systemAudio) }
        await until("began") { rig.recorders.first?.began == 1 }
        await rig.model.cancelRecording()
        let url = await rig.loadTalk()
        await gate.open()
        await start.value
        #expect(rig.model.state == .loaded)
        #expect(rig.model.media?.source == .file(url))
        #expect(rig.model.errorMessage == nil)
    }

    @Test func aStartThatSucceedsAfterCancelIsDiscarded() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.configureRecorder = { $0.beginGate = gate }
        let start = Task { await rig.model.startRecording(.microphone) }
        await until("began") { rig.recorders.first?.began == 1 }
        await rig.model.cancelRecording()
        await gate.open()
        await start.value
        let recorder = try #require(rig.recorders.first)
        #expect(recorder.discarded == 2)
        #expect(rig.model.state == .empty)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
    }

    /// Stop while the first microphone prompt is up: the recorder has nothing (its `end()`
    /// returns nil), so it's back to empty with no error, and the later grant loads nothing.
    @Test func stopDuringThePermissionPromptLoadsNothing() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.configureRecorder = { $0.beginGate = gate; $0.endReturnsNil = true }
        let start = Task { await rig.model.startRecording(.microphone) }
        await until("began") { rig.recorders.first?.began == 1 }
        let recorder = try #require(rig.recorders.first)
        await rig.model.stopRecording()
        #expect(recorder.ended == 1)
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage == nil)
        #expect(rig.model.media == nil)
        await gate.open() // the prompt is answered
        await start.value
        #expect(rig.model.state == .empty)
        #expect(rig.model.errorMessage == nil)
        #expect(rig.model.media == nil)
        #expect(recorder.discarded == 1)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
    }

    @Test func aStaleStopAfterTheWindowClosedIsIgnored() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.configureRecorder = { $0.endGate = gate }
        await rig.model.startRecording(.microphone)
        let recorder = try #require(rig.recorders.first)
        let stop = Task { await rig.model.stopRecording() }
        await until("ending") { recorder.ended == 1 }
        rig.model.abandonRecording()
        #expect(recorder.abandoned == 1)
        #expect(rig.model.state == .empty)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
        let url = await rig.loadTalk()
        await gate.open()
        await stop.value
        #expect(rig.model.media?.source == .file(url))
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
    }

    @Test func abandonStopsAndDeletesARunningRecording() async throws {
        let rig = Rig()
        await rig.model.startRecording(.systemAudio)
        let recorder = try #require(rig.recorders.first)
        rig.model.abandonRecording()
        #expect(recorder.abandoned == 1)
        #expect(rig.model.state == .empty)
        #expect(rig.model.recordingPanel == nil)
        #expect(!FileManager.default.fileExists(atPath: recorder.fileURL.path))
        let reads = recorder.elapsedReads
        await settle()
        #expect(recorder.elapsedReads == reads)
        // Nothing to do when not recording.
        rig.model.abandonRecording()
        #expect(recorder.abandoned == 1)
    }

    @Test func stopAndCancelAreIgnoredWhileStopping() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.configureRecorder = { $0.endGate = gate }
        await rig.model.startRecording(.microphone)
        let recorder = try #require(rig.recorders.first)
        let stop = Task { await rig.model.stopRecording() }
        await until("ending") { recorder.ended == 1 }
        await rig.model.cancelRecording()
        let again = Task { await rig.model.stopRecording() }
        await again.value
        #expect(recorder.discarded == 0 && recorder.ended == 1)
        await gate.open()
        await stop.value
        #expect(rig.model.state == .loaded)
    }

    @Test func startingWhileRecordingToasts() async {
        let rig = Rig()
        await rig.model.startRecording(.microphone)
        await rig.model.startRecording(.systemAudio)
        #expect(rig.recorders.count == 1)
        #expect(rig.model.toast == "Stop the recording first")
        await rig.model.cancelRecording()
    }

    @Test func commandsFollowState() async {
        let rig = Rig()
        #expect(rig.model.commands == CommandAvailability(state: .empty, settingsOpen: false))
        await rig.loadTalk()
        #expect(rig.model.commands.transcribe)
        #expect(!rig.model.commands.export)
        await rig.model.transcribe()
        #expect(rig.model.commands.export && rig.model.commands.copy)
        #expect(!rig.model.commands.transcribe)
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

    // MARK: Fix round 1

    @Test func settingsSaveFailureIsReported() {
        let rig = Rig(settingsBlocked: true)
        rig.model.settings.timestamps = true
        #expect(rig.model.errorMessage == "Couldn't save your settings.")
        #expect(rig.model.settings.timestamps)
    }

    /// A waveform that only ends when its task is cancelled, recording that it started and was cancelled.
    private func hangingPreview(_ rig: Rig) -> (started: Locked<Int>, cancelled: Locked<Int>) {
        let started = Locked(0), cancelled = Locked(0)
        rig.engine.waveformHandler.set({ _ in
            started.mutate { $0 += 1 }
            do { try await Task.sleep(for: .seconds(30)) } catch { cancelled.mutate { $0 += 1 } }
            throw CancellationError()
        })
        return (started, cancelled)
    }

    @Test func closeCancelsInFlightPreview() async {
        let rig = Rig()
        let (started, cancelled) = hangingPreview(rig)
        let first = Task { _ = await rig.loadTalk() }
        await until("preview started") { started.get == 1 }
        #expect(cancelled.get == 0)
        rig.model.close()
        await until("preview cancelled") { cancelled.get == 1 }
        await first.value
    }

    @Test func loadCancelsInFlightPreview() async {
        let rig = Rig()
        let (started, cancelled) = hangingPreview(rig)
        let first = Task { await rig.model.load(.file(rig.file("a.mp3"))) }
        await until("preview started") { started.get == 1 }
        #expect(cancelled.get == 0)
        rig.engine.waveformHandler.set({ _ in (sampleWaveform, URL(fileURLWithPath: "/b")) })
        await rig.model.load(.file(rig.file("b.mp3")))
        await until("preview cancelled") { cancelled.get == 1 }
        await first.value
        #expect(rig.model.media?.name == "b.mp3")
    }

    private static let youTube = "https://www.youtube.com/watch?v=abcdefghijk"

    @Test func youTubeTitleComesFromOEmbed() async throws {
        let rig = Rig()
        rig.fetchHandler.set({ req in
            (Data(#"{"title":"My Video","author_name":"Chan"}"#.utf8), httpResponse(req.url!, status: 200))
        })
        await rig.model.loadLink(Self.youTube)
        let req = try #require(rig.fetched.get.first)
        #expect(req.url?.absoluteString ==
            "https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3Dabcdefghijk&format=json")
        let media = try #require(rig.model.media)
        #expect(media.name == "My Video")
        #expect(media.fileName == "My Video")
        #expect(media.subtitle == "YouTube · Chan")
        await rig.model.transcribe()
        #expect(rig.history.list().first?.name == "My Video")
    }

    @Test func titleArrivingDuringTheRunNamesTheHistoryEntry() async throws {
        let rig = Rig()
        let titleGate = Gate()
        let runGate = Gate()
        rig.fetchHandler.set({ req in
            await titleGate.wait()
            return (Data(#"{"title":"My Video","author_name":"Chan"}"#.utf8), httpResponse(req.url!, status: 200))
        })
        rig.engine.transcribeHandler.set({ _, _ in
            await runGate.wait()
            return "hello world"
        })
        let load = Task { await rig.model.loadLink(Self.youTube) }
        await until("loaded") { rig.model.state == .loaded }
        let run = Task { await rig.model.transcribe() }
        await until("transcribing") { rig.model.state == .transcribing }
        await titleGate.open()
        await until("title") { rig.model.media?.name == "My Video" }
        await runGate.open()
        await run.value
        await load.value
        #expect(rig.history.list().first?.name == "My Video")
        #expect(rig.history.list().first?.fileName == "My Video")
        #expect(rig.finished.first?.1 == "My Video")
    }

    @Test func youTubeTitleFailureKeepsLink() async throws {
        let rig = Rig()
        rig.fetchHandler.set({ req in (Data("nope".utf8), httpResponse(req.url!, status: 404)) })
        await rig.model.loadLink(Self.youTube)
        #expect(rig.model.media?.name == Self.youTube)
        #expect(rig.model.media?.subtitle == "www.youtube.com")

        rig.fetchHandler.set({ _ in throw URLError(.timedOut) })
        await rig.model.loadLink(Self.youTube)
        #expect(rig.model.media?.name == Self.youTube)
        #expect(rig.fetched.get.count == 2)
    }

    @Test func otherLinksDontFetchATitle() async {
        let rig = Rig()
        await rig.model.loadLink("https://example.com/a.mp3")
        #expect(rig.fetched.get.isEmpty)
    }

    @Test func lateYouTubeTitleAfterAnotherLoadIsDropped() async {
        let rig = Rig()
        let gate = Gate()
        rig.fetchHandler.set({ req in
            await gate.wait()
            return (Data(#"{"title":"Late","author_name":"X"}"#.utf8), httpResponse(req.url!, status: 200))
        })
        let first = Task { await rig.model.loadLink(Self.youTube) }
        await until("fetching") { rig.fetched.get.count == 1 }
        await rig.loadTalk()
        await gate.open()
        await first.value
        await settle()
        #expect(rig.model.media?.name == "talk.mp3")
        #expect(rig.model.media?.subtitle == "MP3 · 0.0 MB")
    }

    @Test func editsAreDebounced() async throws {
        let rig = Rig()
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        rig.model.editTranscript("h")
        rig.model.editTranscript("he")
        rig.model.editTranscript("hey")
        #expect(rig.model.transcript == "hey")
        #expect(rig.history.get(id)?.text == "hello world") // nothing written per keystroke
        try await Task.sleep(for: .milliseconds(300))
        #expect(rig.history.get(id)?.text == "hello world")
        await until("debounced write") { rig.history.get(id)?.text == "hey" }
    }

    // MARK: Toast

    @Test func toastShowsThenClears() async {
        let rig = Rig()
        rig.model.toastDuration = .milliseconds(80)
        rig.model.showToast("Copied to clipboard")
        #expect(rig.model.toast == "Copied to clipboard")
        await until("toast cleared") { rig.model.toast == nil }
    }

    @Test func newerToastReplacesAndRestartsTheTimer() async throws {
        let rig = Rig()
        rig.model.toastDuration = .milliseconds(150)
        rig.model.showToast("one")
        try await Task.sleep(for: .milliseconds(100))
        rig.model.showToast("two")
        try await Task.sleep(for: .milliseconds(100)) // "one" would have expired by now
        #expect(rig.model.toast == "two")
        await until("cleared") { rig.model.toast == nil }
    }

    @Test func defaultToastDurationIsElectrons() {
        #expect(Rig().model.toastDuration == .milliseconds(2500))
    }

    @Test func busyActionsWhileTranscribingToast() async {
        let rig = Rig()
        let gate = Gate()
        rig.engine.transcribeHandler.set({ _, _ in await gate.wait(); return "x" })
        let url = await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("transcribing") { rig.model.state == .transcribing }
        let message = "Cancel the current transcription first"
        #expect(rig.model.toast == nil)
        await rig.model.load(.file(url))
        #expect(rig.model.toast == message)
        rig.model.dismissToastForTesting()
        await rig.model.loadLink("https://example.com/a.mp3")
        #expect(rig.model.toast == message)
        rig.model.dismissToastForTesting()
        rig.model.close()
        #expect(rig.model.toast == message)
        rig.model.dismissToastForTesting()
        rig.model.openRecent("nope")
        #expect(rig.model.toast == message)
        await gate.open()
        await run.value
    }

    @Test func loadingWhileRecordingToasts() async {
        let rig = Rig()
        rig.model.beginRecording()
        await rig.model.load(.file(rig.file("a.mp3")))
        #expect(rig.model.toast == "Stop the recording first")
    }

    @Test func emptyLinkWhileBusyDoesNotToast() async {
        let rig = Rig()
        rig.model.beginRecording()
        await rig.model.loadLink("  ")
        #expect(rig.model.toast == nil)
    }

    @Test func shortLinkExpandedWhileTranscribingToasts() async {
        let rig = Rig()
        let expand = Gate()
        let run = Gate()
        rig.resolver.expandHandler.set({ _ in await expand.wait(); return appleEpisodeLink })
        rig.engine.transcribeHandler.set({ _, _ in await run.wait(); return "x" })
        await rig.loadTalk()
        let link = Task { await rig.model.loadLink("https://spotify.link/slow") }
        await settle()
        let transcribing = Task { await rig.model.transcribe() } // keeps the media generation
        await until("transcribing") { rig.model.state == .transcribing }
        await expand.open()
        await link.value
        #expect(rig.model.toast == "Cancel the current transcription first")
        #expect(rig.resolver.resolved.get.isEmpty)
        await run.open()
        await transcribing.value
    }

    @Test func spellingHintsAreSavedOnceTypingPauses() async throws {
        let rig = Rig()
        rig.model.promptSaveDelay = .milliseconds(100)
        rig.model.promptDraft = "O"
        rig.model.promptDraft = "Okonkwo, "
        #expect(rig.settingsStore.load().prompt == "") // nothing written per keystroke
        await until("debounced settings write") { rig.settingsStore.load().prompt == "Okonkwo," }
        #expect(rig.model.settings.prompt == "Okonkwo,")
    }

    @Test func transcribeUsesHintsStillPending() async throws {
        let rig = Rig()
        rig.model.promptDraft = "Kubernetes"
        await rig.loadTalk()
        await rig.model.transcribe()
        #expect(rig.engine.requests.get.first?.settings.prompt == "Kubernetes")
        #expect(rig.settingsStore.load().prompt == "Kubernetes")
    }

    @Test func pendingEditIsFlushedWhenLeaving() async throws {
        let rig = Rig()
        let other = try #require(rig.history.add(name: "B", fileName: "b", source: "/b.mp3", text: "bee"))
        func edited(_ leave: () async -> Void) async throws {
            await rig.transcribedTalk()
            let id = try #require(rig.model.currentHistoryID)
            rig.model.editTranscript("edited")
            await leave()
            #expect(rig.history.get(id)?.text == "edited")
        }
        try await edited { rig.model.close() }
        try await edited { await rig.loadTalk() }
        try await edited { rig.model.openRecent(other) }
        try await edited { rig.model.beginRecording(); await rig.model.finishRecording(nil) }
        try await edited { rig.model.flushTranscriptEdit() }
        // The flushed edit isn't written again later onto another entry.
        try await Task.sleep(for: .milliseconds(700))
        #expect(rig.history.get(other)?.text == "bee")
    }

    @Test func slowShortLinkThenAnotherLinkDoesNotLoad() async {
        let rig = Rig()
        let gate = Gate()
        rig.resolver.expandHandler.set({ _ in await gate.wait(); return appleEpisodeLink })
        let first = Task { await rig.model.loadLink("https://spotify.link/slow") }
        await settle()
        await rig.model.loadLink(spotifyShowLink) // refused: changes no media
        #expect(rig.model.errorMessage == PodcastError.showLink.errorDescription)
        await gate.open()
        await first.value
        #expect(rig.resolver.resolved.get.isEmpty)
        #expect(rig.model.state == .empty)
        #expect(rig.model.media == nil)
        #expect(rig.model.errorMessage == PodcastError.showLink.errorDescription)
    }

    @Test func staleRunDoesNotLeaveTranscribing() async {
        let rig = Rig()
        let gate = Gate()
        rig.engine.transcribeHandler.set({ _, _ in await gate.wait(); return "text" })
        await rig.loadTalk()
        let run = Task { await rig.model.transcribe() }
        await until("transcribing") { rig.model.state == .transcribing }
        rig.model.mediaGeneration += 1 // as if the media changed underneath the run
        await gate.open()
        await run.value
        #expect(rig.model.state == .loaded)
        #expect(rig.model.progressLabel == nil)
        #expect(rig.model.transcript == "")
        #expect(rig.history.list().isEmpty)
    }
}

// MARK: Translation

private let frenchText = "Bonjour tout le monde, merci d'être venus aujourd'hui.\n\nNous allons parler du budget de l'année prochaine."
private let englishText = "Hello everyone, thank you for coming today.\n\nWe will talk about the budget for next year."

/// Records each request; the handler can hold on a gate or fail. Like `Gate`, it ignores
/// cancellation, so a late result really arrives after the model moved on.
@MainActor
private final class FakeTranslator: ParagraphTranslating {
    var handler: ([String]) async throws -> [String] = { $0.map { $0.uppercased() } }
    private(set) var calls: [[String]] = []
    private(set) var sources: [String?] = []
    private(set) var cancels = 0

    func translate(_ paragraphs: [String], from source: String?) async throws -> [String] {
        calls.append(paragraphs)
        sources.append(source)
        return try await handler(paragraphs)
    }

    func cancel() { cancels += 1 }
}

extension AppModelTests {
    /// A French setup with a translator attached; whisper returns French text.
    private func frenchRig(key: String? = nil, text: String = frenchText) -> (Rig, FakeTranslator) {
        let rig = Rig(key: key, settings: { $0.language = "fr" })
        rig.engine.transcribeHandler.set({ _, _ in text })
        let translator = FakeTranslator()
        rig.model.translator = translator
        return (rig, translator)
    }

    @Test func translateReplacesTheTranscriptSavesItAndKeepsSummaries() async throws {
        let (rig, translator) = frenchRig(key: "sk-test")
        await rig.transcribedTalk()
        await rig.model.summarize(.overview)
        let id = try #require(rig.model.currentHistoryID)
        let summary = try #require(rig.model.summaries.overview)
        rig.model.errorMessage = "an old error"
        #expect(rig.model.toolbar.showTranslate)

        await rig.model.translateTranscript()

        #expect(translator.calls == [["Bonjour tout le monde, merci d'être venus aujourd'hui.",
                                      "Nous allons parler du budget de l'année prochaine."]])
        #expect(translator.sources == ["fr"])
        #expect(rig.model.transcript == frenchText.uppercased())
        #expect(rig.history.get(id)?.text == frenchText.uppercased())
        #expect(rig.model.summaries.overview == summary)
        #expect(rig.history.get(id)?.summaries.overview == summary)
        #expect(rig.model.toast == "Translation complete")
        #expect(rig.model.errorMessage == nil)
        #expect(!rig.model.translating)
        #expect(!rig.model.translateOffered)
        #expect(!rig.model.toolbar.showTranslate)
        #expect(rig.model.state == .transcribed)
    }

    /// An auto run (whisper detected nothing) of text that is confidently English.
    @Test func englishTextIsKeptWithoutATranslator() async throws {
        let (rig, translator) = frenchRig(text: englishText)
        rig.model.settings.language = "auto"
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        rig.model.errorMessage = "an old error"
        #expect(rig.model.toolbar.showTranslate) // auto/French run: offered
        await rig.model.translateTranscript()
        #expect(translator.calls.isEmpty)
        #expect(rig.model.transcript == englishText)
        #expect(rig.history.get(id)?.text == englishText)
        #expect(rig.model.toast == "Translation complete")
        #expect(rig.model.errorMessage == nil)
        #expect(!rig.model.translating)
        #expect(!rig.model.toolbar.showTranslate)
    }

    @Test func whispersLanguageIsTheSourceEvenForShortText() async {
        let (rig, translator) = frenchRig(text: "OK")
        rig.model.settings.language = "auto"
        rig.engine.transcribeHandler.set({ _, onEvent in onEvent(.language("fr")); return "OK" })
        await rig.transcribedTalk()
        await rig.model.translateTranscript()
        #expect(translator.sources == ["fr"])
    }

    @Test func whisperHearingEnglishKeepsTheText() async {
        let (rig, translator) = frenchRig(text: frenchText)
        rig.model.settings.language = "auto"
        rig.engine.transcribeHandler.set({ _, onEvent in onEvent(.language("en")); return frenchText })
        await rig.transcribedTalk()
        await rig.model.translateTranscript()
        #expect(translator.calls.isEmpty)
        #expect(rig.model.transcript == frenchText)
        #expect(rig.model.toast == "Translation complete")
    }

    @Test func theLanguageChosenAtTheStartOfTheRunIsTheSource() async {
        let (rig, translator) = frenchRig(text: "OK")
        await rig.transcribedTalk()
        rig.model.settings.language = "de" // changed after the run
        await rig.model.translateTranscript()
        #expect(translator.sources == ["fr"])
    }

    @Test func unsureTextLetsTheTranslatorDetectAndIsNotStoppedAsEnglish() async throws {
        let mixed = "Thanks everyone for joining the call this morning. Let's go through the agenda for today. First, the budget numbers came in yesterday and they look good.\n\nAlors, comme je disais la semaine dernière, nous avons beaucoup de travail à faire avant la fin du mois.\n\nGreat, thank you, let's move on to the next item on the list."
        let (rig, translator) = frenchRig(text: mixed)
        rig.model.settings.language = "auto"
        await rig.transcribedTalk()
        await rig.model.translateTranscript()
        #expect(translator.calls.count == 1)
        #expect(translator.sources == [nil])
    }

    @Test func aReopenedRecentGuessesOnlyWhenSure() async throws {
        let (rig, translator) = frenchRig()
        rig.model.settings.language = "auto"
        rig.engine.transcribeHandler.set({ _, onEvent in onEvent(.language("fr")); return frenchText })
        await rig.transcribedTalk()
        // The run's language is forgotten with the media: the recent's text decides.
        let short = try #require(rig.history.add(name: "S", fileName: "s", source: "/s.mp3", text: "OK"))
        rig.model.openRecent(short)
        await rig.model.translateTranscript()
        #expect(translator.sources == [nil])
        let english = try #require(rig.history.add(name: "E", fileName: "e", source: "/e.mp3", text: englishText))
        rig.model.openRecent(english)
        await rig.model.translateTranscript()
        #expect(translator.sources == [nil]) // kept as English, no second call
        #expect(rig.model.toast == "Translation complete")
    }

    /// The text's language is guessed off the main actor (it takes a while for a long
    /// transcript); Translate stays blocked meanwhile, and a close during it drops it.
    @Test func theGuessRunsOffTheMainActorAndACloseDropsIt() async throws {
        let (rig, translator) = frenchRig()
        rig.model.settings.language = "auto"
        await rig.transcribedTalk()
        let gate = Gate()
        let onMain = Locked<Bool?>(nil)
        rig.model.guessTranslationSource = { language, text in
            onMain.set(pthread_main_np() != 0)
            await gate.wait()
            return translationSource(runLanguage: language, text: text)
        }
        let first = Task { await rig.model.translateTranscript() }
        await until("guessing") { onMain.get != nil }
        #expect(onMain.get == false)
        #expect(rig.model.translating)
        await rig.model.translateTranscript() // a double tap is ignored
        rig.model.close()
        await gate.open()
        await first.value
        #expect(translator.calls.isEmpty)
        #expect(rig.model.toast == nil)
        #expect(!rig.model.translating)
        #expect(rig.model.state == .empty)
    }

    @Test func aGuessOfEnglishEndsTheTranslatingState() async throws {
        let (rig, translator) = frenchRig(text: englishText)
        rig.model.settings.language = "auto"
        await rig.transcribedTalk()
        await rig.model.translateTranscript()
        #expect(translator.calls.isEmpty)
        #expect(!rig.model.translating)
        #expect(rig.model.toast == "Translation complete")
    }

    @Test func offerFollowsTheSettingsTheRunStartedWith() async {
        let (rig, _) = frenchRig()
        await rig.transcribedTalk()
        rig.model.settings.language = "en" // changed after the run
        #expect(rig.model.toolbar.showTranslate)

        let english = Rig(settings: { $0.language = "en" })
        await english.transcribedTalk()
        english.model.settings.language = "fr"
        #expect(!english.model.toolbar.showTranslate)

        let whisperTranslated = Rig(settings: { $0.translate = true })
        await whisperTranslated.transcribedTalk()
        whisperTranslated.model.settings.translate = false
        #expect(!whisperTranslated.model.toolbar.showTranslate)
    }

    @Test func aReopenedRecentIsOfferedWhateverTheSettings() async throws {
        let rig = Rig(settings: { $0.language = "en"; $0.translate = true })
        let id = try #require(rig.history.add(name: "Talk", fileName: "talk", source: "/t.mp3", text: frenchText))
        rig.model.openRecent(id)
        #expect(rig.model.translateOffered)
        #expect(rig.model.toolbar.showTranslate)
    }

    @Test func aWordlessTranscriptIsNotOffered() async throws {
        let (rig, translator) = frenchRig(text: "[BLANK_AUDIO]")
        await rig.transcribedTalk()
        #expect(rig.model.translateOffered)
        #expect(!rig.model.toolbar.showTranslate)
        await rig.model.translateTranscript()
        #expect(translator.calls.isEmpty)
        #expect(rig.model.transcript == "[BLANK_AUDIO]")
        #expect(rig.model.toast == nil)
    }

    @Test func translatingIsShownWhileItRuns() async {
        let (rig, translator) = frenchRig()
        let gate = Gate()
        translator.handler = { await gate.wait(); return $0 }
        await rig.transcribedTalk()
        let run = Task { await rig.model.translateTranscript() }
        await until("translating") { rig.model.translating }
        #expect(rig.model.toolbar.translateLabel == "Translating…")
        await gate.open()
        await run.value
        #expect(!rig.model.translating)
    }

    @Test func reopeningTheRecentShowsTheTranslation() async throws {
        let (rig, _) = frenchRig()
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        await rig.model.translateTranscript()
        rig.model.close()
        rig.model.openRecent(id)
        #expect(rig.model.transcript == frenchText.uppercased())
        #expect(rig.model.translateOffered) // offered again, as Electron does for a reopened recent
    }

    @Test func aFailureShowsElectronsCopyAndKeepsTheText() async throws {
        let (rig, translator) = frenchRig()
        translator.handler = { _ in throw TranslationFailure.unsupportedLanguage }
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        await rig.model.translateTranscript()
        #expect(rig.model.errorMessage == translationErrorMessage(TranslationFailure.unsupportedLanguage))
        #expect(rig.model.transcript == frenchText)
        #expect(rig.history.get(id)?.text == frenchText)
        #expect(!rig.model.translating)
        #expect(rig.model.translateOffered)
        #expect(rig.model.toast == nil)
    }

    @Test func aShortAnswerIsAnErrorNotAPartialTranscript() async {
        let (rig, translator) = frenchRig()
        translator.handler = { _ in ["one"] }
        await rig.transcribedTalk()
        await rig.model.translateTranscript()
        #expect(rig.model.errorMessage == translationErrorMessage(TranslationFailure.incomplete))
        #expect(rig.model.transcript == frenchText)
    }

    @Test func aCancelledTranslationShowsNoError() async {
        let (rig, translator) = frenchRig()
        translator.handler = { _ in throw CancellationError() }
        await rig.transcribedTalk()
        await rig.model.translateTranscript()
        #expect(rig.model.errorMessage == nil)
        #expect(rig.model.transcript == frenchText)
        #expect(!rig.model.translating)
    }

    @Test func aPendingEditIsSavedAndTranslated() async throws {
        let (rig, translator) = frenchRig()
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        rig.model.historySaveDelay = .milliseconds(10)
        let edit = "Bonjour à tous, nous commençons la réunion maintenant."
        rig.model.editTranscript(edit)
        await rig.model.translateTranscript()
        #expect(translator.calls == [[edit]])
        #expect(rig.history.get(id)?.text == edit.uppercased())
        // Past the debounce: the old write can't land later and undo the translation.
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.history.get(id)?.text == edit.uppercased())
        #expect(rig.model.transcript == edit.uppercased())
    }

    @Test func nothingToTranslateDoesNothing() async {
        let (rig, translator) = frenchRig(text: "  \n\n ")
        await rig.transcribedTalk()
        await rig.model.translateTranscript()
        #expect(translator.calls.isEmpty)
        #expect(!rig.model.translating)
    }

    @Test func translateIsIgnoredUnlessTranscribedOrWithoutATranslator() async {
        let (rig, translator) = frenchRig()
        await rig.loadTalk()
        await rig.model.translateTranscript()
        #expect(translator.calls.isEmpty)
        rig.model.translator = nil
        await rig.model.transcribe()
        await rig.model.translateTranscript()
        #expect(rig.model.transcript == frenchText)
    }

    @Test func oneTranslationAtATime() async {
        let (rig, translator) = frenchRig()
        let gate = Gate()
        translator.handler = { await gate.wait(); return $0 }
        await rig.transcribedTalk()
        let run = Task { await rig.model.translateTranscript() }
        await until("translating") { translator.calls.count == 1 }
        #expect(rig.model.translating)
        await rig.model.translateTranscript()
        await settle()
        #expect(translator.calls.count == 1)
        await gate.open()
        await run.value
    }

    @Test func noTranslationWhileSummarizingAndNoSummaryWhileTranslating() async {
        let (rig, translator) = frenchRig(key: "sk-test")
        let summaryGate = Gate()
        rig.summarizer.handler.set({ _, kind in
            await summaryGate.wait()
            return Summary(kind: kind, overview: "o", topics: [], createdAt: 1)
        })
        await rig.transcribedTalk()
        let summarizing = Task { await rig.model.summarize(.overview) }
        await until("summarizing") { rig.model.summaryRunning == .overview }
        await rig.model.translateTranscript()
        #expect(translator.calls.isEmpty)
        await summaryGate.open()
        await summarizing.value

        let gate = Gate()
        translator.handler = { await gate.wait(); return $0 }
        let translating = Task { await rig.model.translateTranscript() }
        await until("translating") { rig.model.translating }
        await rig.model.summarize(.notes)
        #expect(rig.summarizer.calls.get.count == 1)
        await gate.open()
        await translating.value
    }

    /// Starts a translation held on a gate, does `change`, then lets it finish.
    private func lateTranslation(_ change: (Rig) async throws -> Void) async throws -> (Rig, FakeTranslator, String) {
        let (rig, translator) = frenchRig()
        let gate = Gate()
        translator.handler = { p in await gate.wait(); return p.map { "late \($0)" } }
        await rig.transcribedTalk()
        let id = try #require(rig.model.currentHistoryID)
        let run = Task { await rig.model.translateTranscript() }
        await until("translating") { rig.model.translating }
        try await change(rig)
        #expect(!rig.model.translating)
        #expect(translator.cancels == 1)
        await gate.open()
        await run.value
        #expect(!rig.model.transcript.contains("late"))
        #expect(rig.history.get(id)?.text == frenchText)
        #expect(rig.model.errorMessage == nil)
        #expect(rig.model.toast == nil)
        #expect(!rig.model.translating)
        return (rig, translator, id)
    }

    @Test func lateTranslationAfterCloseIsDropped() async throws {
        let (rig, _, _) = try await lateTranslation { $0.model.close() }
        #expect(rig.model.state == .empty)
        #expect(rig.model.transcript == "")
    }

    @Test func lateTranslationAfterAnotherLoadIsDropped() async throws {
        let (rig, _, _) = try await lateTranslation { rig in await rig.model.load(.file(rig.file("b.mp3"))) }
        #expect(rig.model.media?.name == "b.mp3")
        #expect(rig.model.transcript == "")
    }

    @Test func lateTranslationAfterOpeningARecentIsDropped() async throws {
        var other = ""
        let (rig, _, _) = try await lateTranslation { rig in
            other = try #require(rig.history.add(name: "Other", fileName: "other", source: "/o.mp3", text: "autre"))
            rig.model.openRecent(other)
        }
        #expect(rig.model.transcript == "autre")
        #expect(rig.history.get(other)?.text == "autre")
    }

    @Test func cancelTranslationAtQuitDropsTheResult() async throws {
        let (rig, _, _) = try await lateTranslation { $0.model.cancelTranslation() }
        #expect(rig.model.transcript == frenchText)
        #expect(rig.model.state == .transcribed)
    }

    @Test func cancellingWithNothingRunningLeavesTheTranslatorAlone() async {
        let (rig, translator) = frenchRig()
        await rig.transcribedTalk()
        rig.model.cancelTranslation()
        rig.model.close()
        #expect(translator.cancels == 0)
    }

    @Test func aTranslationCanRunAgainAfterACancel() async throws {
        let (rig, translator) = frenchRig()
        let gate = Gate()
        translator.handler = { p in await gate.wait(); return p }
        await rig.transcribedTalk()
        let first = Task { await rig.model.translateTranscript() }
        await until("translating") { rig.model.translating }
        rig.model.cancelTranslation()
        translator.handler = { $0.map { $0.uppercased() } }
        await rig.model.translateTranscript()
        #expect(rig.model.transcript == frenchText.uppercased())
        await gate.open()
        await first.value
        #expect(rig.model.transcript == frenchText.uppercased())
        #expect(!rig.model.translateOffered)
    }
}
