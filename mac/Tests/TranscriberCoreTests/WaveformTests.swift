import Foundation
import Testing
@testable import TranscriberCore

private func makeDir(_ prefix: String) -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private let yt1 = URL(string: "https://www.youtube.com/watch?v=aaaaaaaaaaa")!
private let yt2 = URL(string: "https://www.youtube.com/watch?v=bbbbbbbbbbb")!

/// Fake ffmpeg, yt-dlp and whisper-cli that log every call into `logs`.
private struct Rig {
    let helpers = makeDir("helpers")
    let models = makeDir("models")
    let temp = makeDir("temp")
    let ytDir = makeDir("ytdlp")
    let logs = makeDir("logs")

    var ytdlpCalls: Int { lines("ytdlp.log").count }
    var ffmpegCalls: [String] { lines("ffmpeg.log") }
    func lines(_ name: String) -> [String] {
        ((try? String(contentsOf: logs.appendingPathComponent(name), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }
    /// While `blocked`, a conversion from a cached .wav waits until `release()`.
    func setBlocked(_ on: Bool) {
        let f = logs.appendingPathComponent("block")
        if on { try? Data().write(to: f) } else { try? FileManager.default.removeItem(at: f) }
    }
    func release() { try? Data().write(to: logs.appendingPathComponent("release")) }
    func setYtdlpSeconds(_ s: String) { try? s.write(to: logs.appendingPathComponent("ytsleep"), atomically: true, encoding: .utf8) }
    func waitUntil(_ what: String, _ cond: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !cond(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(cond(), Comment(rawValue: what))
    }
    func previewFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: temp.path)) ?? []).filter { $0.hasPrefix("whisper-") }
    }

    init(ytdlpSeconds: String = "0.4", ffmpegFails: Bool = false) throws {
        func install(_ name: String, in dir: URL, _ body: String) throws {
            let f = dir.appendingPathComponent(name)
            try ("#!/bin/bash\n" + body).write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        }
        let L = logs.path
        // Peak mode (pipe:1) prints 1 s of silence at 8 kHz; otherwise copies the -i file to the last argument.
        try install("ffmpeg", in: helpers, """
        echo "$*" >> \(L)/ffmpeg.log
        \(ffmpegFails ? "exit 1" : "")
        for a in "$@"; do [ "$a" = pipe:1 ] && { head -c 16000 /dev/zero; exit 0; }; done
        prev=""; for a in "$@"; do [ "$prev" = -i ] && in="$a"; prev="$a"; out="$a"; done
        if [ -e \(L)/block ] && [[ "$in" == *.wav ]]; then
          for i in $(seq 1 400); do [ -e \(L)/release ] && break; sleep 0.05; done
        fi
        cp "$in" "$out"
        """)
        try install("yt-dlp", in: ytDir, """
        echo "$*" >> \(L)/ytdlp.log
        sleep $(cat \(L)/ytsleep)
        prev=""; for a in "$@"; do [ "$prev" = -o ] && t="$a"; prev="$a"; done
        echo audio > "$(echo "$t" | sed 's/%(ext)s/m4a/')"
        """)
        try install("whisper-cli", in: helpers, """
        echo "whisper $*" >> \(L)/whisper.log
        echo '[00:00:00.000 --> 00:00:01.000]  Hello.'
        """)
        try ytdlpSeconds.write(to: logs.appendingPathComponent("ytsleep"), atomically: true, encoding: .utf8)
        try Data("m".utf8).write(to: models.appendingPathComponent(WhisperModel.base.fileName))
    }

    func engine() -> TranscriptionEngine {
        TranscriptionEngine(
            tools: ToolPaths(helpersDir: helpers),
            models: ModelDownloader(modelsDir: models, download: { _, _ in throw URLError(.notConnectedToInternet) }),
            ytdlp: YtDlpManager(binDir: makeDir("bin"),
                                fetch: { _ in throw URLError(.notConnectedToInternet) },
                                download: { _, _ in throw URLError(.notConnectedToInternet) },
                                now: { .now }, systemPath: ytDir.path, extraDirs: []),
            tempDir: temp)
    }

    func transcribe(_ engine: TranscriptionEngine, _ url: URL) async throws -> String {
        var s = Settings()
        s.model = .base
        return try await engine.transcribe(
            TranscribeRequest(source: .remote(url), start: 1, end: 3, settings: s), onEvent: { _ in })
    }
}

@Suite(.serialized) struct WaveformTests {
    @Test func localFilePeaksAndPreviewURL() async throws {
        let rig = try Rig()
        let input = rig.temp.deletingLastPathComponent().appendingPathComponent("in-\(UUID().uuidString).wav")
        try Data("x".utf8).write(to: input)
        let (wf, preview) = try await rig.engine().waveform(for: .file(input), buckets: 800)
        #expect(preview == input)
        #expect(wf.duration == 1.0)
        #expect(wf.peaks.count == 800)
        let args = try #require(rig.ffmpegCalls.first)
        #expect(args == "-nostats -loglevel error -vn -i \(input.path) -ar 8000 -ac 1 -f s16le pipe:1")
    }

    @Test func failedFfmpegGivesTheWaveformMessage() async throws {
        let rig = try Rig(ffmpegFails: true)
        await #expect(throws: WaveformError.unreadable) {
            try await rig.engine().waveform(for: .file(URL(fileURLWithPath: "/nope.mp3")), buckets: 800)
        }
        #expect(WaveformError.unreadable.errorDescription == "Could not read audio for waveform preview.")
    }

    @Test func remoteURLStreamsAndKeepsTheHttpCheck() async throws {
        let rig = try Rig()
        let url = URL(string: "https://example.com/ep.mp3")!
        let (_, preview) = try await rig.engine().waveform(for: .remote(url), buckets: 100)
        #expect(preview == url)
        #expect(rig.ffmpegCalls.first?.contains("-i https://example.com/ep.mp3 ") == true)
        await #expect(throws: TranscribeError.urlLoadFailed) {
            try await rig.engine().waveform(for: .remote(URL(string: "file:///etc/passwd")!), buckets: 100)
        }
    }

    @Test func secondPreviewOfTheSameURLDoesNotDownloadAgain() async throws {
        let rig = try Rig()
        let engine = rig.engine()
        let (_, first) = try await engine.waveform(for: .remote(yt1), buckets: 50)
        let (wf, second) = try await engine.waveform(for: .remote(yt1), buckets: 50)
        #expect(rig.ytdlpCalls == 1)
        #expect(first == second)
        #expect(first.pathExtension == "wav")
        #expect(wf.peaks.count == 50)
        #expect(FileManager.default.fileExists(atPath: first.path))
        // Only the cache remains: no raw download or partial files.
        #expect(rig.previewFiles() == [first.lastPathComponent])
    }

    @Test func previewingAnotherURLDeletesTheOldCache() async throws {
        let rig = try Rig()
        let engine = rig.engine()
        let (_, a) = try await engine.waveform(for: .remote(yt1), buckets: 50)
        let (_, b) = try await engine.waveform(for: .remote(yt2), buckets: 50)
        #expect(a != b)
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(FileManager.default.fileExists(atPath: b.path))
        #expect(rig.ytdlpCalls == 2)
    }

    @Test func transcribeReusesTheCacheAndNeverDeletesIt() async throws {
        let rig = try Rig()
        let engine = rig.engine()
        let (_, cache) = try await engine.waveform(for: .remote(yt1), buckets: 50)
        let text = try await rig.transcribe(engine, yt1)
        #expect(text.contains("Hello"))
        #expect(rig.ytdlpCalls == 1)
        #expect(FileManager.default.fileExists(atPath: cache.path))
        let convert = try #require(rig.ffmpegCalls.last(where: { !$0.contains("pipe:1") }))
        #expect(convert.contains("-i \(cache.path) -ss 1.0 -t 2.0 "))
        // The converted temp WAV is gone; the cache is the only file left.
        #expect(rig.previewFiles() == [cache.lastPathComponent])
    }

    @Test func overlappingPreviewAndTranscribeShareOneDownload() async throws {
        let rig = try Rig(ytdlpSeconds: "0.8")
        let engine = rig.engine()
        let preview = Task { try await engine.waveform(for: .remote(yt1), buckets: 50) }
        try await Task.sleep(for: .milliseconds(300))
        let text = try await rig.transcribe(engine, yt1)
        let (_, cache) = try await preview.value
        #expect(text.contains("Hello"))
        #expect(rig.ytdlpCalls == 1)
        #expect(FileManager.default.fileExists(atPath: cache.path))
    }

    @Test func cacheSurvivesAnotherPreviewWhileTranscribeUsesIt() async throws {
        let rig = try Rig()
        let engine = rig.engine()
        let (_, a) = try await engine.waveform(for: .remote(yt1), buckets: 50)
        rig.setBlocked(true)
        let job = Task { try await rig.transcribe(engine, yt1) }
        // ffmpeg is now stuck converting from yt1's cache.
        try await rig.waitUntil("transcribe conversion started") { rig.ffmpegCalls.contains { $0.contains("-i \(a.path) -ss") } }
        let (_, b) = try await engine.waveform(for: .remote(yt2), buckets: 50)  // evicts yt1's cache
        #expect(rig.ytdlpCalls == 2)
        #expect(FileManager.default.fileExists(atPath: a.path))  // still in use by the transcribe
        #expect(FileManager.default.fileExists(atPath: b.path))
        rig.release()
        _ = try await job.value
        #expect(!FileManager.default.fileExists(atPath: a.path))  // removed once the transcribe finished
        #expect(FileManager.default.fileExists(atPath: b.path))
    }

    @Test func aCallerJoiningACancelledDownloadStartsItsOwn() async throws {
        let rig = try Rig(ytdlpSeconds: "30")
        let engine = rig.engine()
        let preview = Task { try await engine.waveform(for: .remote(yt1), buckets: 50) }
        try await rig.waitUntil("first yt-dlp started") { rig.ytdlpCalls == 1 }
        rig.setYtdlpSeconds("0.2")
        preview.cancel()  // the only waiter leaves; the dying download is still winding down
        try await Task.sleep(for: .milliseconds(30))
        let text = try await rig.transcribe(engine, yt1)
        #expect(text.contains("Hello"))
        #expect(rig.ytdlpCalls == 2)
        await #expect(throws: CancellationError.self) { try await preview.value }

        // The same for a second preview.
        rig.setYtdlpSeconds("30")
        let again = Task { try await engine.waveform(for: .remote(yt2), buckets: 50) }
        try await rig.waitUntil("yt2 started") { rig.ytdlpCalls == 3 }
        again.cancel()
        rig.setYtdlpSeconds("0.2")
        let (wf, _) = try await engine.waveform(for: .remote(yt2), buckets: 50)
        #expect(wf.peaks.count == 50)
    }

    @Test func clearingTheCacheDoesNotKillADownloadACallerJoined() async throws {
        let rig = try Rig(ytdlpSeconds: "0.8")
        let engine = rig.engine()
        let preview = Task { try await engine.waveform(for: .remote(yt1), buckets: 50) }
        try await rig.waitUntil("yt-dlp started") { rig.ytdlpCalls == 1 }
        let job = Task { try await rig.transcribe(engine, yt1) }
        try await Task.sleep(for: .milliseconds(150))
        await engine.clearPreviewCache()
        let text = try await job.value
        _ = try await preview.value
        #expect(text.contains("Hello"))
        #expect(rig.ytdlpCalls == 1)
        #expect(rig.previewFiles().isEmpty)  // the file was not kept as the cache
    }

    @Test func clearingTheCacheAbortsADownloadNobodyWaitsFor() async throws {
        let rig = try Rig(ytdlpSeconds: "30")
        let engine = rig.engine()
        let preview = Task { try await engine.waveform(for: .remote(yt1), buckets: 50) }
        try await rig.waitUntil("yt-dlp started") { rig.ytdlpCalls == 1 }
        preview.cancel()
        _ = try? await preview.value
        await engine.clearPreviewCache()
        #expect(rig.previewFiles().isEmpty)
    }

    @Test func cancellingAPreviewLeavesNoFiles() async throws {
        let rig = try Rig(ytdlpSeconds: "30")
        let engine = rig.engine()
        let task = Task { try await engine.waveform(for: .remote(yt1), buckets: 50) }
        try await Task.sleep(for: .milliseconds(500))
        let began = Date()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(began) < 10)
        #expect(rig.previewFiles().isEmpty)
        // A later preview starts fresh (nothing half-cached).
        #expect(rig.ytdlpCalls == 1)
    }

    @Test func oneWaiterCancellingDoesNotKillASharedDownload() async throws {
        let rig = try Rig(ytdlpSeconds: "1")
        let engine = rig.engine()
        let preview = Task { try await engine.waveform(for: .remote(yt1), buckets: 50) }
        try await Task.sleep(for: .milliseconds(300))
        let job = Task { try await rig.transcribe(engine, yt1) }
        try await Task.sleep(for: .milliseconds(200))
        preview.cancel()
        await #expect(throws: CancellationError.self) { try await preview.value }
        let text = try await job.value
        #expect(text.contains("Hello"))
        #expect(rig.ytdlpCalls == 1)
    }

    @Test func clearPreviewCacheDeletesTheFile() async throws {
        let rig = try Rig()
        let engine = rig.engine()
        let (_, cache) = try await engine.waveform(for: .remote(yt1), buckets: 50)
        await engine.clearPreviewCache()
        #expect(!FileManager.default.fileExists(atPath: cache.path))
    }
}

private let helpersAvailable = ToolPaths.fromEnvironment() != nil

@Suite(.enabled(if: helpersAvailable)) struct WaveformIntegrationTests {
    @Test(.timeLimit(.minutes(1))) func sayFixtureAndNonMedia() async throws {
        let work = makeDir("wf-it")
        defer { try? FileManager.default.removeItem(at: work) }
        let engine = TranscriptionEngine(
            tools: ToolPaths.fromEnvironment()!,
            models: ModelDownloader(modelsDir: work, download: { _, _ in throw URLError(.notConnectedToInternet) }),
            ytdlp: YtDlpManager(binDir: work, fetch: { _ in throw URLError(.notConnectedToInternet) },
                                download: { _, _ in throw URLError(.notConnectedToInternet) }),
            tempDir: work)
        let f = work.appendingPathComponent("talk.aiff")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-o", f.path, "Hello world. This is a test."]
        try p.run(); p.waitUntilExit()
        let (wf, preview) = try await engine.waveform(for: .file(f), buckets: 800)
        #expect(wf.peaks.count == min(800, Int(wf.duration * 8000)))
        #expect(wf.duration > 0 && wf.duration < 5)
        #expect(wf.peaks.contains { $0 > 0.01 })
        #expect(preview == f)

        let junk = work.appendingPathComponent("junk.mp3")
        try Data("this is not audio at all".utf8).write(to: junk)
        await #expect(throws: WaveformError.unreadable) { try await engine.waveform(for: .file(junk), buckets: 800) }
    }
}
