import Foundation

// The transcription pipeline: model download, ffmpeg/yt-dlp conversion to 16 kHz mono WAV,
// then whisper-cli with live progress and segments. Port of src/transcribe.js.

nonisolated(unsafe) private let youTubeRE: Regex<Substring> =
    /(?:youtube\.com\/(?:watch\?.*v=|shorts\/)|youtu\.be\/)[A-Za-z0-9_-]{11}/
nonisolated(unsafe) private let progressRE: Regex<(Substring, Substring)> = /progress\s*=\s*(\d+)%/

public enum MediaSource: Equatable, Sendable {
    case file(URL)
    case remote(URL)

    public var isYouTube: Bool {
        guard case .remote(let url) = self else { return false }
        return url.absoluteString.firstMatch(of: youTubeRE) != nil
    }

    /// A link rather than a file on disk (including a resolved podcast episode).
    public var isStream: Bool {
        if case .remote = self { return true }
        return false
    }
}

public struct TranscribeRequest: Sendable {
    public var source: MediaSource
    public var start: Double?
    public var end: Double?
    public var settings: Settings

    public init(source: MediaSource, start: Double?, end: Double?, settings: Settings) {
        self.source = source
        self.start = start
        self.end = end
        self.settings = settings
    }
}

public enum TranscribeEvent: Equatable, Sendable {
    case downloadingModel(Int)
    case progress(Int)
    /// Times are relative to the start of the trimmed audio.
    case segment(Segment)
}

public enum TranscribeError: LocalizedError, Equatable {
    case whisperMissing, conversionFailed, urlLoadFailed, youTubeUnavailable
    case whisperFailed(code: Int32, tail: String)

    public var errorDescription: String? {
        switch self {
        case .whisperMissing:
            "The whisper-cli helper is missing from the app. Reinstall Transcriber."
        case .conversionFailed:
            "Audio conversion failed. The file may be corrupted or in an unsupported format."
        case .urlLoadFailed:
            "Could not load URL. Check the link is accessible and points to audio or video."
        case .youTubeUnavailable:
            "Couldn't get the YouTube downloader (yt-dlp). Check your internet connection and try again."
        case .whisperFailed(let code, let tail):
            "Transcription failed: whisper-cli exited with code \(code).\n\(tail)"
        }
    }
}

public protocol TranscriptionServing: Sendable {
    func transcribe(_ r: TranscribeRequest, onEvent: @escaping @Sendable (TranscribeEvent) -> Void) async throws -> String
    func waveform(for s: MediaSource, buckets: Int) async throws -> (Waveform, previewURL: URL)
}

/// Splits a byte stream into whole lines, carrying a partial last line to the next chunk.
/// Works on bytes so a multi-byte character split across chunks is never mangled.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func push(_ chunk: Data) -> [String] {
        lock.withLock {
            pending.append(chunk)
            var lines: [String] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...nl)
            }
            return lines
        }
    }
}

/// Fans one model download's progress out to every caller waiting on it.
private final class ProgressFanout: @unchecked Sendable {
    private let lock = NSLock()
    private var listeners: [UUID: @Sendable (Int) -> Void] = [:]

    func add(_ id: UUID, _ f: @escaping @Sendable (Int) -> Void) { lock.withLock { listeners[id] = f } }
    func remove(_ id: UUID) { lock.withLock { listeners[id] = nil } }
    func send(_ pct: Int) {
        let all = lock.withLock { Array(listeners.values) }
        for f in all { f(pct) }
    }
}

private struct ModelJob {
    let token = UUID()
    let task: Task<URL, Error>
    let fanout: ProgressFanout
}

private struct WaveformNotImplemented: Error, LocalizedError {
    var errorDescription: String? { "Waveform previews are not implemented yet." }
}

public actor TranscriptionEngine: TranscriptionServing {
    private let tools: ToolPaths
    private let models: ModelDownloader
    private let ytdlp: YtDlpManager
    private let tempDir: URL
    private var modelJobs: [WhisperModel: ModelJob] = [:]

    public init(tools: ToolPaths, models: ModelDownloader, ytdlp: YtDlpManager,
                tempDir: URL = FileManager.default.temporaryDirectory) {
        self.tools = tools
        self.models = models
        self.ytdlp = ytdlp
        self.tempDir = tempDir
    }

    // MARK: Argument building

    /// -ss/-t go after -i for accurate (decode-based) seeking, since users trim a precise selection.
    static func ffmpegWavArgs(input: String, output: String, start: Double?, end: Double?) -> [String] {
        var args = ["-nostats", "-loglevel", "error", "-y", "-i", input]
        if let start { args += ["-ss", seconds(start)] }
        if let end { args += ["-t", seconds(end - (start ?? 0))] }
        args += ["-ar", "16000", "-ac", "1", "-c:a", "pcm_s16le", output]
        return args
    }

    /// Plain decimal (never an exponent), millisecond precision, at least one fraction digit.
    private static func seconds(_ x: Double) -> String {
        var s = String(format: "%.3f", x)
        while s.hasSuffix("0"), !s.hasSuffix(".0") { s.removeLast() }
        return s
    }

    // MARK: Transcription

    public func transcribe(
        _ r: TranscribeRequest, onEvent: @escaping @Sendable (TranscribeEvent) -> Void
    ) async throws -> String {
        guard FileManager.default.isExecutableFile(atPath: tools.whisperCLI.path) else { throw TranscribeError.whisperMissing }
        if case .remote(let url) = r.source, !["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            throw TranscribeError.urlLoadFailed
        }

        // A model download in progress isn't interrupted by cancel (it finishes and is cached);
        // the job just stops before any audio work starts.
        let modelPath = try await ensureModel(r.settings.model, onEvent: onEvent)
        try Task.checkCancellation()

        onEvent(.progress(0))
        let stamp = "whisper-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
        let wavURL = tempDir.appendingPathComponent("\(stamp).wav")
        var createdWav = false
        defer { if createdWav { try? FileManager.default.removeItem(at: wavURL) } }

        let wavPath: URL
        let hasTrim = r.start != nil || r.end != nil
        if case .file(let url) = r.source, url.pathExtension.lowercased() == "wav", !hasTrim {
            wavPath = url
        } else {
            onEvent(.progress(2))
            createdWav = true
            try await convertToWav(r, stamp: stamp, output: wavURL)
            wavPath = wavURL
        }
        onEvent(.progress(5))
        try Task.checkCancellation()

        let text = try await runWhisper(wav: wavPath, model: modelPath, settings: r.settings, onEvent: onEvent)
        onEvent(.progress(100))
        return text
    }

    public func waveform(for s: MediaSource, buckets: Int) async throws -> (Waveform, previewURL: URL) {
        throw WaveformNotImplemented()
    }

    // MARK: Model

    /// Concurrent callers for one model share a single download (`await` reenters the actor).
    private func ensureModel(_ model: WhisperModel, onEvent: @escaping @Sendable (TranscribeEvent) -> Void) async throws -> URL {
        if !models.isDownloaded(model) { onEvent(.downloadingModel(0)) }
        let job: ModelJob
        if let existing = modelJobs[model] {
            job = existing
        } else {
            let fanout = ProgressFanout()
            let models = self.models
            let task = Task.detached { try await models.ensure(model) { fanout.send($0) } }
            job = ModelJob(task: task, fanout: fanout)
            modelJobs[model] = job
        }
        let id = UUID()
        job.fanout.add(id) { onEvent(.downloadingModel($0)) }
        let result = await job.task.result  // not cancel-aware on purpose
        job.fanout.remove(id)
        if modelJobs[model]?.token == job.token { modelJobs[model] = nil }
        return try result.get()
    }

    // MARK: Conversion

    private func convertToWav(_ r: TranscribeRequest, stamp: String, output: URL) async throws {
        switch r.source {
        case .file(let url):
            try await ffmpegToWav(input: url.path, output: output, start: r.start, end: r.end, remote: false)
        case .remote(let url) where !r.source.isYouTube:
            try await ffmpegToWav(input: url.absoluteString, output: output, start: r.start, end: r.end, remote: true)
        case .remote(let url):
            try await downloadYouTube(url, stamp: stamp, output: output, start: r.start, end: r.end)
        }
    }

    private func ffmpegToWav(input: String, output: URL, start: Double?, end: Double?, remote: Bool) async throws {
        let failure: TranscribeError = remote ? .urlLoadFailed : .conversionFailed
        do {
            let args = Self.ffmpegWavArgs(input: input, output: output.path, start: start, end: end)
            let result = try await runProcess(tools.ffmpeg, args, collectStdout: false)
            if result.status != 0 { throw failure }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw failure
        }
    }

    private func downloadYouTube(_ url: URL, stamp: String, output: URL, start: Double?, end: Double?) async throws {
        guard let ytdlpPath = await ytdlp.ensure() else { throw TranscribeError.youTubeUnavailable }
        try Task.checkCancellation()
        let rawPrefix = "\(stamp)-raw"
        // The download, its extension and any .part siblings are all named from rawPrefix.
        defer {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
            for name in names where name.hasPrefix(rawPrefix) {
                try? FileManager.default.removeItem(at: tempDir.appendingPathComponent(name))
            }
        }
        let template = tempDir.appendingPathComponent("\(rawPrefix).%(ext)s").path
        do {
            let result = try await runProcess(
                ytdlpPath,
                // yt-dlp finds no ffmpeg in a Finder-launched app's PATH, so download the best audio as-is
                // and let the engine convert it with its own ffmpeg.
                ["-f", "bestaudio/best", "--ffmpeg-location", tools.ffmpeg.path,
                 "-o", template, "--no-playlist", "--", url.absoluteString],
                collectStdout: false)
            if result.status != 0 { throw TranscribeError.urlLoadFailed }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscribeError.urlLoadFailed
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path)) ?? []
        guard let found = names.sorted().first(where: { $0.hasPrefix(rawPrefix) && !$0.hasSuffix(".part") }) else {
            throw TranscribeError.urlLoadFailed
        }
        try await ffmpegToWav(input: tempDir.appendingPathComponent(found).path, output: output,
                              start: start, end: end, remote: false)
    }

    // MARK: whisper-cli

    private func runWhisper(
        wav: URL, model: URL, settings s: Settings, onEvent: @escaping @Sendable (TranscribeEvent) -> Void
    ) async throws -> String {
        let args = buildWhisperArgs(WhisperOptions(
            modelPath: model.path, wavPath: wav.path, language: s.language,
            includeTimestamps: s.timestamps, translate: s.translate, prompt: s.prompt))
        let stdoutLines = LineSplitter(), stderrLines = LineSplitter()
        let result: ProcessResult
        do {
            result = try await runProcess(
                tools.whisperCLI, args,
                onStdout: { chunk in
                    // Segments can be split across chunks; only whole lines are parsed.
                    for line in stdoutLines.push(chunk) {
                        if let seg = parseSegment(line), !seg.text.isEmpty { onEvent(.segment(seg)) }
                    }
                },
                onStderr: { chunk in
                    for line in stderrLines.push(chunk) {
                        for m in line.matches(of: progressRE) {
                            if let pct = Int(m.1) { onEvent(.progress(5 + Int((Double(pct) * 0.94).rounded()))) }
                        }
                    }
                })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscribeError.whisperFailed(code: -1, tail: error.localizedDescription)
        }
        let stderr = String(decoding: result.stderr, as: UTF8.self)
        guard result.status == 0 else {
            throw TranscribeError.whisperFailed(code: result.status, tail: String(stderr.suffix(300)))
        }

        var raw = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // Filler removal is English-only ("um" is a real word in German), so in auto mode
        // it depends on the language whisper detected.
        let spoken = (s.language.isEmpty || s.language == "auto") ? detectedLanguage(stderr) : s.language
        if s.removeFillers, s.translate || spoken == "en" { raw = removeFillersFromRaw(raw) }
        if raw.isEmpty { return "(no speech detected)" }
        if s.timestamps { return raw }
        let flowed = reflowSegments(raw)
        return flowed.isEmpty ? raw : flowed
    }
}
