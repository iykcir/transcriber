import Foundation
import Testing
@testable import TranscriberCore

// Runs the real whisper-cli and ffmpeg. Needs TRANSCRIBER_HELPERS and a model already in the
// app's models folder (tiny preferred, else base). Never downloads and never writes there.

private let integrationModel: WhisperModel? = {
    guard ToolPaths.fromEnvironment() != nil else { return nil }
    let fm = FileManager.default
    for m in [WhisperModel.tiny, .base] where fm.fileExists(atPath: AppPaths.standard.models.appendingPathComponent(m.fileName).path) {
        return m
    }
    return nil
}()

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TranscribeEvent] = []
    var values: [TranscribeEvent] { lock.withLock { items } }
    func add(_ e: TranscribeEvent) { lock.withLock { items.append(e) } }
    var segmentCount: Int { values.filter { if case .segment = $0 { true } else { false } }.count }
    var sawProgress5: Bool { values.contains { if case .progress(5) = $0 { true } else { false } } }
}

private struct Env {
    let work: URL
    let temp: URL
    let engine: TranscriptionEngine
    let model: WhisperModel

    init(model: WhisperModel) throws {
        self.model = model
        let fm = FileManager.default
        work = fm.temporaryDirectory.appendingPathComponent("it-\(UUID().uuidString)", isDirectory: true)
        temp = work.appendingPathComponent("temp", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        let tools = ToolPaths.fromEnvironment()!
        engine = TranscriptionEngine(
            tools: tools,
            models: ModelDownloader(modelsDir: AppPaths.standard.models, download: { _, _ in
                Issue.record("integration tests must never download a model")
                throw URLError(.notConnectedToInternet)
            }),
            ytdlp: YtDlpManager(binDir: work.appendingPathComponent("bin"),
                                fetch: { _ in throw URLError(.notConnectedToInternet) },
                                download: { _, _ in throw URLError(.notConnectedToInternet) }),
            tempDir: temp)
    }

    var settings: Settings {
        var s = Settings()
        s.model = model
        s.language = "en"
        return s
    }

    func say() throws -> URL {
        let f = work.appendingPathComponent("Talk – O'Brien é.aiff")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-o", f.path, "Hello world. This is a test."]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return f
    }

    /// Two hours of tone: long enough that conversion and inference outlast a short wait.
    func longSine() throws -> URL {
        let f = work.appendingPathComponent("long.aiff")
        let p = Process()
        p.executableURL = ToolPaths.fromEnvironment()!.ffmpeg
        p.arguments = ["-nostats", "-loglevel", "error", "-f", "lavfi", "-i", "sine=d=7200", "-ar", "44100", f.path]
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return f
    }

    func tempWavs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? []).filter { $0.hasPrefix("whisper-") }
    }

    func cleanup() {
        // Kill anything still using this run's temp dir, then verify nothing is left.
        for _ in 0..<3 { _ = shell("/usr/bin/pkill", ["-9", "-f", temp.path]) }
        try? FileManager.default.removeItem(at: work)
    }
}

private func shell(_ exe: String, _ args: [String]) -> (status: Int32, out: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    try? p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

private func processes(matching s: String) -> String {
    shell("/usr/bin/pgrep", ["-f", s]).out.trimmingCharacters(in: .whitespacesAndNewlines)
}


// MARK: AppModel end to end (Task 19: trim, then transcribe)

/// Forwards to the real engine and records every live segment.
private final class RecordingEngine: TranscriptionServing, @unchecked Sendable {
    let engine: TranscriptionEngine
    private let lock = NSLock()
    private var segs: [Segment] = []
    var segments: [Segment] { lock.withLock { segs } }
    init(_ engine: TranscriptionEngine) { self.engine = engine }

    func transcribe(_ r: TranscribeRequest, onEvent: @escaping @Sendable (TranscribeEvent) -> Void) async throws -> String {
        try await engine.transcribe(r) { [weak self] event in
            if case .segment(let s) = event { self?.lock.withLock { self?.segs.append(s) } }
            onEvent(event)
        }
    }
    func waveform(for s: MediaSource, buckets: Int) async throws -> (Waveform, previewURL: URL) {
        try await engine.waveform(for: s, buckets: buckets)
    }
    func clearPreviewCache() async { await engine.clearPreviewCache() }
}

private struct NoKey: APIKeyStoring {
    func save(_ key: String) throws {}
    func remove() throws {}
    func get() -> String? { nil }
}

private struct NoSummaries: Summarizing {
    func summarize(_ transcript: String, apiKey: String, kind: SummaryKind) async throws -> Summary {
        throw URLError(.notConnectedToInternet)
    }
}

private struct NoPodcasts: PodcastResolving {
    func resolve(_ url: String) async throws -> ResolvedEpisode { throw URLError(.notConnectedToInternet) }
    func expandShortLink(_ url: String) async throws -> String { throw URLError(.notConnectedToInternet) }
}

/// The middle of the longest quiet run in the waveform's middle 70 %: the pause between sentences.
private func sentenceGap(_ w: Waveform) -> Double? {
    let n = w.peaks.count
    let quiet = (w.peaks.max() ?? 0) * 0.05
    var best: (Int, Int)?, runStart: Int?
    for i in Int(Double(n) * 0.15)..<Int(Double(n) * 0.85) {
        if w.peaks[i] <= quiet {
            if runStart == nil { runStart = i }
            if let r = runStart, (best.map { $0.1 - $0.0 } ?? -1) < i - r { best = (r, i) }
        } else {
            runStart = nil
        }
    }
    guard let best else { return nil }
    return (Double(best.0 + best.1) / 2 + 0.5) / Double(n) * w.duration
}

@Suite(.enabled(if: integrationModel != nil), .serialized) struct TranscriptionIntegrationTests {
    @Test(.timeLimit(.minutes(3))) func transcribesSpeechAndTrims() async throws {
        let env = try Env(model: integrationModel!)
        defer { env.cleanup() }
        let file = try env.say()
        let events = Collector()
        let full = try await env.engine.transcribe(
            TranscribeRequest(source: .file(file), start: nil, end: nil, settings: env.settings),
            onEvent: { events.add($0) })
        #expect(full.lowercased().contains("hello"))
        #expect(full.lowercased().contains("test"))
        #expect(events.segmentCount >= 1)
        #expect(env.tempWavs().isEmpty)

        let trimmed = try await env.engine.transcribe(
            TranscribeRequest(source: .file(file), start: 0, end: 1.0, settings: env.settings),
            onEvent: { _ in })
        #expect(trimmed.count < full.count)
        #expect(env.tempWavs().isEmpty)
    }

    /// The brief's "trim the fixture to its second half, then transcribe" check, through AppModel:
    /// the real waveform, `setTrim` past the pause, and the real engine.
    @MainActor
    @Test(.timeLimit(.minutes(3))) func appModelTranscribesOnlyTheTrimmedHalf() async throws {
        let env = try Env(model: integrationModel!)
        defer { env.cleanup() }
        let file = try env.say()
        SettingsStore(fileURL: env.work.appendingPathComponent("config.json")).save(env.settings)
        let engine = RecordingEngine(env.engine)
        let suite = "it-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let model = AppModel(engine: engine,
                             history: HistoryStore(fileURL: env.work.appendingPathComponent("history.json")),
                             settingsStore: SettingsStore(fileURL: env.work.appendingPathComponent("config.json")),
                             keyStore: NoKey(), summarizer: NoSummaries(), podcasts: NoPodcasts(),
                             defaults: UserDefaults(suiteName: suite)!,
                             fetch: { _ in throw URLError(.notConnectedToInternet) })
        await model.load(.file(file))
        let waveform = try #require(model.media?.waveform)
        #expect(model.media?.previewURL == file)
        let gap = try #require(sentenceGap(waveform))
        model.setTrim(start: gap, end: nil)
        #expect(model.start == gap && model.end == nil)

        await model.transcribe()
        #expect(model.state == .transcribed)
        let text = model.transcript.lowercased()
        #expect(text.contains("test"))
        #expect(!text.contains("hello"))
        // The sweep moved through the trimmed half only.
        let sweeps = engine.segments.indices.compactMap {
            sweepTime(segments: Array(engine.segments[...$0]), start: gap, end: nil, duration: waveform.duration)
        }
        #expect(!sweeps.isEmpty)
        #expect(sweeps.allSatisfy { $0 > gap && $0 <= waveform.duration })
        #expect(env.tempWavs().isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func cancelDuringConversion() async throws {
        let env = try Env(model: integrationModel!)
        defer { env.cleanup() }
        let long = try env.longSine()
        let task = Task {
            try await env.engine.transcribe(
                TranscribeRequest(source: .file(long), start: nil, end: nil, settings: env.settings),
                onEvent: { _ in })
        }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(env.tempWavs().isEmpty)
        #expect(processes(matching: env.temp.path).isEmpty)
    }

    @Test(.timeLimit(.minutes(3))) func cancelDuringInference() async throws {
        let env = try Env(model: integrationModel!)
        defer { env.cleanup() }
        let long = try env.longSine()
        let events = Collector()
        let task = Task {
            try await env.engine.transcribe(
                TranscribeRequest(source: .file(long), start: nil, end: nil, settings: env.settings),
                onEvent: { events.add($0) })
        }
        // progress(5) means conversion is done and whisper-cli is starting.
        let deadline = Date().addingTimeInterval(60)
        while !events.sawProgress5, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        #expect(events.sawProgress5)
        try await Task.sleep(for: .milliseconds(700))
        let wavName = try #require(env.tempWavs().first)
        #expect(!processes(matching: wavName).isEmpty)  // whisper-cli really is running on it
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(env.tempWavs().isEmpty)
        #expect(processes(matching: wavName).isEmpty)
    }
}
