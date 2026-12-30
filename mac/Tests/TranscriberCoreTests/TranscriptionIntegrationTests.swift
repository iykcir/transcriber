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
