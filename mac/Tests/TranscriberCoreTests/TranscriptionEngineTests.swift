import Foundation
import Testing
@testable import TranscriberCore

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TranscribeEvent] = []
    var values: [TranscribeEvent] { lock.withLock { items } }
    func add(_ e: TranscribeEvent) { lock.withLock { items.append(e) } }
}

private func makeDir(_ prefix: String) -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private struct Rig {
    let helpers = makeDir("helpers")
    let models = makeDir("models")
    let temp = makeDir("temp")
    let ytDir = makeDir("ytdlp")
    let wav: URL

    init(whisperScript: String, withModel: Bool = true, ffmpegScript: String? = nil, ytdlpScript: String? = nil) throws {
        func install(_ name: String, in dir: URL, _ body: String) throws {
            let f = dir.appendingPathComponent(name)
            try ("#!/bin/bash\n" + body).write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        }
        if let ffmpegScript { try install("ffmpeg", in: helpers, ffmpegScript) }
        if let ytdlpScript { try install("yt-dlp", in: ytDir, ytdlpScript) }
        let script = helpers.appendingPathComponent("whisper-cli")
        try ("#!/bin/bash\n" + whisperScript).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        if withModel { try Data("m".utf8).write(to: models.appendingPathComponent(WhisperModel.base.fileName)) }
        wav = temp.deletingLastPathComponent().appendingPathComponent("in-\(UUID().uuidString).wav")
        try Data("not really audio".utf8).write(to: wav)
    }

    func engine(download: @escaping Download = { _, _ in
        Issue.record("the test must not download anything")
        throw URLError(.notConnectedToInternet)
    }) -> TranscriptionEngine {
        TranscriptionEngine(
            tools: ToolPaths(helpersDir: helpers),
            models: ModelDownloader(modelsDir: models, download: download),
            ytdlp: YtDlpManager(binDir: makeDir("bin"),
                                fetch: { _ in throw URLError(.notConnectedToInternet) },
                                download: { _, _ in throw URLError(.notConnectedToInternet) },
                                now: { .now }, systemPath: ytDir.path, extraDirs: []),
            tempDir: temp)
    }

    func run(_ engine: TranscriptionEngine, language: String = "auto", removeFillers: Bool = true,
             timestamps: Bool = false, events: Events) async throws -> String {
        var s = Settings()
        s.language = language
        s.removeFillers = removeFillers
        s.timestamps = timestamps
        s.model = .base
        return try await engine.transcribe(
            TranscribeRequest(source: .file(wav), start: nil, end: nil, settings: s),
            onEvent: { events.add($0) })
    }
}

// Two segment lines (the second split across two writes), then whisper's progress on stderr.
private let fakeWhisper = """
printf '[00:00:00.000 --> 00:00:02.000]  Hello um world.\\n'
printf '[00:00:02.000 --> 00:00:04.000]  Second'
sleep 0.3
printf ' line here.\\n'
sleep 0.3
echo 'whisper_print_progress_callback: progress = 50%' >&2
echo 'auto-detected language: en (p = 0.97)' >&2
"""

@Suite struct TranscriptionEngineTests {
    @Test func ffmpegArgsTrim() {
        let a = TranscriptionEngine.ffmpegWavArgs(input: "IN", output: "OUT", start: 5, end: 12)
        #expect(Array(a[0...5]) == ["-nostats", "-loglevel", "error", "-y", "-i", "IN"])
        #expect(a[6] == "-ss")
        #expect(Double(a[7]) == 5)
        #expect(a[8] == "-t")
        #expect(Double(a[9]) == 7)
        #expect(Array(a[10...]) == ["-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", "OUT"])
    }

    @Test func ffmpegArgsNoTrimAndNoExponent() {
        let a = TranscriptionEngine.ffmpegWavArgs(input: "IN", output: "OUT", start: nil, end: nil)
        #expect(a == ["-nostats", "-loglevel", "error", "-y", "-i", "IN",
                      "-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", "OUT"])
        let b = TranscriptionEngine.ffmpegWavArgs(input: "IN", output: "OUT", start: nil, end: 0.0000001)
        #expect(!b.joined().contains("e-"))
        let c = TranscriptionEngine.ffmpegWavArgs(input: "IN", output: "OUT", start: 1e7, end: 1e7 + 2.5)
        #expect(!c.joined().lowercased().contains("e+") && Double(c[7]) == 1e7 && Double(c[9]) == 2.5)
    }

    @Test func youTubeDetection() {
        #expect(MediaSource.remote(URL(string: "https://youtu.be/dQw4w9WgXcQ")!).isYouTube)
        #expect(MediaSource.remote(URL(string: "https://www.youtube.com/shorts/dQw4w9WgXcQ")!).isYouTube)
        #expect(MediaSource.remote(URL(string: "https://www.youtube.com/watch?feature=x&v=dQw4w9WgXcQ")!).isYouTube)
        #expect(!MediaSource.remote(URL(string: "https://example.com/a.mp3")!).isYouTube)
        #expect(!MediaSource.file(URL(fileURLWithPath: "/tmp/youtu.be/dQw4w9WgXcQ")).isYouTube)
        #expect(MediaSource.remote(URL(string: "https://example.com/a.mp3")!).isStream)
        #expect(!MediaSource.file(URL(fileURLWithPath: "/tmp/a.mp3")).isStream)
    }

    @Test func fakeWhisperFlow() async throws {
        let rig = try Rig(whisperScript: fakeWhisper)
        let events = Events()
        let text = try await rig.run(rig.engine(), events: events)
        #expect(events.values == [
            .progress(0), .progress(5),
            .segment(Segment(start: 0, end: 2, text: "Hello um world.")),
            .segment(Segment(start: 2, end: 4, text: "Second line here.")),
            .progress(52), .language("en"), .progress(100),
        ])
        // Detected language is English, so the filler is removed.
        #expect(text == reflowSegments(removeFillersFromRaw(
            "[00:00:00.000 --> 00:00:02.000]  Hello um world.\n[00:00:02.000 --> 00:00:04.000]  Second line here.")))
        #expect(!text.contains(" um "))
        #expect(text.contains("Second line here."))
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temp.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: rig.wav.path))
    }

    @Test func fillersKeptForGerman() async throws {
        let rig = try Rig(whisperScript: fakeWhisper)
        let events = Events()
        let text = try await rig.run(rig.engine(), language: "de", events: events)
        #expect(text.contains("um"))
        // Only a language whisper detected is reported; a chosen one the model already knows.
        #expect(!events.values.contains { if case .language = $0 { true } else { false } })
    }

    @Test func fillersRemovedForExplicitEnglishAndKeptWhenSettingOff() async throws {
        let rig = try Rig(whisperScript: fakeWhisper)
        let on = try await rig.run(rig.engine(), language: "en", events: Events())
        #expect(!on.contains(" um "))
        let off = try await rig.run(rig.engine(), language: "en", removeFillers: false, events: Events())
        #expect(off.contains(" um "))
    }

    @Test func timestampsKeepRawLines() async throws {
        let rig = try Rig(whisperScript: fakeWhisper)
        let text = try await rig.run(rig.engine(), language: "de", timestamps: true, events: Events())
        #expect(text.hasPrefix("[00:00:00.000 --> 00:00:02.000]"))
    }

    @Test func emptyOutputIsNoSpeech() async throws {
        let rig = try Rig(whisperScript: "exit 0\n")
        let text = try await rig.run(rig.engine(), events: Events())
        #expect(text == "(no speech detected)")
    }

    @Test func whisperFailureCarriesCodeAndTail() async throws {
        let rig = try Rig(whisperScript: "echo boom >&2\nexit 3\n")
        do {
            _ = try await rig.run(rig.engine(), events: Events())
            Issue.record("expected a throw")
        } catch let e as TranscribeError {
            #expect(e == .whisperFailed(code: 3, tail: "boom\n"))
            #expect(e.errorDescription == "Transcription failed: whisper-cli exited with code 3.\nboom\n")
        }
    }

    @Test func missingWhisperBinary() async throws {
        let rig = try Rig(whisperScript: "exit 0\n")
        try FileManager.default.removeItem(at: rig.helpers.appendingPathComponent("whisper-cli"))
        do {
            _ = try await rig.run(rig.engine(), events: Events())
            Issue.record("expected a throw")
        } catch let e as TranscribeError {
            #expect(e == .whisperMissing)
        }
    }

    @Test func errorMessagesAreVerbatim() {
        #expect(TranscribeError.conversionFailed.errorDescription
                == "Audio conversion failed. The file may be corrupted or in an unsupported format.")
        #expect(TranscribeError.urlLoadFailed.errorDescription
                == "Could not load URL. Check the link is accessible and points to audio or video.")
        #expect(TranscribeError.youTubeUnavailable.errorDescription
                == "Couldn't get the YouTube downloader (yt-dlp). Check your internet connection and try again.")
    }

    @Test func rejectsNonHttpRemoteBeforeRunningAnything() async throws {
        let rig = try Rig(whisperScript: "touch \"$0.ran\"\n")
        var s = Settings(); s.model = .base
        for u in ["file:///etc/passwd", "ftp://example.com/a.mp3", "concat:/etc/passwd"] {
            do {
                _ = try await rig.engine().transcribe(
                    TranscribeRequest(source: .remote(URL(string: u)!), start: nil, end: nil, settings: s),
                    onEvent: { _ in })
                Issue.record("expected a throw for \(u)")
            } catch let e as TranscribeError {
                #expect(e == .urlLoadFailed)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: rig.helpers.appendingPathComponent("whisper-cli.ran").path))
    }

    @Test func missingModelDownloadsFirstAndSharesOneDownload() async throws {
        let rig = try Rig(whisperScript: fakeWhisper, withModel: false)
        let count = Counter()
        let engine = rig.engine(download: { _, progress in
            count.bump()
            try await Task.sleep(for: .milliseconds(300))
            progress(40)
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
            try Data("model".utf8).write(to: f)
            return f
        })
        let e1 = Events(), e2 = Events()
        async let a = rig.run(engine, events: e1)
        try await Task.sleep(for: .milliseconds(100))
        async let b = rig.run(engine, events: e2)
        _ = try await (a, b)
        #expect(e1.values.first == .downloadingModel(0))
        #expect(e2.values.first == .downloadingModel(0))
        #expect(e2.values.contains(.downloadingModel(40)))
        #expect(count.value == 1)
    }

    @Test func cancelDuringModelDownloadStopsBeforeAudioWork() async throws {
        let rig = try Rig(whisperScript: "touch \"$0.ran\"\n", withModel: false)
        let engine = rig.engine(download: { _, _ in
            try await Task.sleep(for: .milliseconds(500))
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
            try Data("model".utf8).write(to: f)
            return f
        })
        let events = Events()
        let task = Task { try await rig.run(engine, events: events) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: rig.helpers.appendingPathComponent("whisper-cli.ran").path))
        // The model finished and is cached.
        #expect(FileManager.default.fileExists(atPath: rig.models.appendingPathComponent(WhisperModel.base.fileName).path))
    }
}

private let ytURL = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!

extension TranscriptionEngineTests {
    @Test func youTubeDownloadsBestAudioWithOurFfmpegThenConverts() async throws {
        let log = makeDir("log")
        let rig = try Rig(
            whisperScript: fakeWhisper,
            ffmpegScript: "echo \"$@\" > '\(log.path)/ffmpeg'\nfor last; do :; done\necho wav > \"$last\"\n",
            ytdlpScript: """
            echo "$@" > '\(log.path)/ytdlp'
            while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
            echo audio > "${out/\\%(ext)s/m4a}"
            """)
        var s = Settings(); s.model = .base
        let text = try await rig.engine().transcribe(
            TranscribeRequest(source: .remote(ytURL), start: 1, end: 3, settings: s), onEvent: { _ in })
        #expect(text.contains("Second line here."))
        let yt = try String(contentsOfFile: log.path + "/ytdlp", encoding: .utf8)
        #expect(yt.contains("-f bestaudio/best"))
        #expect(yt.contains("--ffmpeg-location \(rig.helpers.path)/ffmpeg"))
        #expect(yt.contains("--no-playlist -- \(ytURL.absoluteString)"))
        #expect(!yt.contains("-x"))
        let ff = try String(contentsOfFile: log.path + "/ffmpeg", encoding: .utf8)
        #expect(ff.contains("-raw.m4a"))  // converts the downloaded file, applying the trim
        #expect(ff.contains("-ss 1.0 -t 2.0"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temp.path).isEmpty)
    }

    @Test func youTubeWithoutDownloaderIsUnavailable() async throws {
        let rig = try Rig(whisperScript: fakeWhisper)
        var s = Settings(); s.model = .base
        do {
            _ = try await rig.engine().transcribe(
                TranscribeRequest(source: .remote(ytURL), start: nil, end: nil, settings: s), onEvent: { _ in })
            Issue.record("expected a throw")
        } catch let e as TranscribeError {
            #expect(e == .youTubeUnavailable)
        }
    }

    @Test(.timeLimit(.minutes(1))) func cancelDuringYouTubeDownloadLeavesNothingBehind() async throws {
        let marker = "31.\(Int.random(in: 100_000...999_999))"
        defer { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pkill"), arguments: ["-9", "-f", "sleep \(marker)"]) }
        let rig = try Rig(
            whisperScript: fakeWhisper,
            ytdlpScript: """
            while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
            echo part > "${out/\\%(ext)s/m4a.part}"
            sleep \(marker) &
            wait
            """)
        var s = Settings(); s.model = .base
        let engine = rig.engine()
        let task = Task {
            try await engine.transcribe(
                TranscribeRequest(source: .remote(ytURL), start: nil, end: nil, settings: s), onEvent: { _ in })
        }
        for _ in 0..<50 where pgrep("sleep \(marker)").isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(!pgrep("sleep \(marker)").isEmpty)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.temp.path).isEmpty)
        for _ in 0..<50 where !pgrep("sleep \(marker)").isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(pgrep("sleep \(marker)").isEmpty)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}
