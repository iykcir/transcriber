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
    /// The language whisper detected ("fr"), once it has finished; only in auto mode.
    case language(String)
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
    /// Drops the cached YouTube preview (the user closed the media).
    func clearPreviewCache() async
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

public enum WaveformError: LocalizedError, Equatable {
    case unreadable
    case ffmpeg(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable: "Could not read audio for waveform preview."
        case .ffmpeg(let message): "ffmpeg error: \(message)"
        }
    }
}

/// Collects the PCM that streams out of ffmpeg. Chunks arrive serially, but the lock keeps the value type honest.
private final class PeakBox: @unchecked Sendable {
    private let lock = NSLock()
    private var acc = PeakAccumulator(sampleRate: 8000)
    func push(_ chunk: Data) { lock.withLock { acc.push(chunk) } }
    func finish(_ buckets: Int) -> Waveform { lock.withLock { acc.finish(bucketCount: buckets) } }
}

private struct YtCache {
    let url: URL
    let wav: URL
}

/// One YouTube download shared by every caller that needs the same URL. Each waiter can leave on
/// cancellation; the download is cancelled (killing yt-dlp and ffmpeg) only when the last one has.
private final class YtJob: @unchecked Sendable {
    private struct Waiter {
        var cont: CheckedContinuation<Void, Error>?
        var cancelled = false
    }

    let token = UUID()
    /// Where the download will be written.
    let wav: URL
    private let lock = NSLock()
    private var waiters: [UUID: Waiter] = [:]
    private var outcome: Result<Void, Error>?
    private var task: Task<Void, Never>?
    private var taskCancelled = false
    private var discarded = false

    init(wav: URL) { self.wav = wav }

    /// A job being cancelled, or whose result is no longer to be kept, must not take on new waiters.
    var isJoinable: Bool { lock.withLock { !taskCancelled && !discarded } }
    var isDiscarded: Bool { lock.withLock { discarded } }
    var hasLiveWaiters: Bool { lock.withLock { waiters.values.contains { !$0.cancelled } } }
    func discard() { lock.withLock { discarded = true } }

    /// Called on the engine actor before the first suspension, so a waiter is counted from the start.
    func register(_ id: UUID) { lock.withLock { waiters[id] = Waiter() } }
    func start(_ t: Task<Void, Never>) { lock.withLock { task = t } }

    func abort() {
        let t: Task<Void, Never>? = lock.withLock { taskCancelled = true; return task }
        t?.cancel()
    }

    /// Returns when the download ends. Throws `CancellationError` if this waiter was cancelled.
    func wait(_ id: UUID) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let immediate: Result<Void, Error>? = lock.withLock {
                    let cancelled = waiters[id]?.cancelled ?? false
                    if let outcome {
                        waiters[id] = nil
                        return cancelled ? .failure(CancellationError()) : outcome
                    }
                    // Others still want the download: this waiter leaves now. Otherwise it waits for the
                    // download's cleanup, so nothing is left behind when it returns.
                    if cancelled, !taskCancelled {
                        waiters[id] = nil
                        return .failure(CancellationError())
                    }
                    waiters[id]?.cont = cont
                    return nil
                }
                if let immediate { cont.resume(with: immediate) }
            }
        } onCancel: {
            let (cont, last, task): (CheckedContinuation<Void, Error>?, Bool, Task<Void, Never>?) = lock.withLock {
                guard outcome == nil, waiters[id] != nil else { return (nil, false, nil) }
                waiters[id]?.cancelled = true
                let last = !waiters.values.contains { !$0.cancelled }
                if last { taskCancelled = true }
                var cont: CheckedContinuation<Void, Error>?
                if !last, let c = waiters[id]?.cont {
                    cont = c
                    waiters[id] = nil
                }
                return (cont, last, task)
            }
            cont?.resume(throwing: CancellationError())
            if last { task?.cancel() }
        }
    }

    /// Resumes every waiter; returns how many will receive the result (not cancelled).
    @discardableResult
    func finish(_ result: Result<Void, Error>) -> Int {
        let (pending, live): ([(CheckedContinuation<Void, Error>, Bool)], Int) = lock.withLock {
            outcome = result
            var out: [(CheckedContinuation<Void, Error>, Bool)] = []
            for (id, w) in waiters { if let c = w.cont { out.append((c, w.cancelled)); waiters[id] = nil } }
            return (out, waiters.values.filter { !$0.cancelled }.count + out.filter { !$0.1 }.count)
        }
        for (cont, cancelled) in pending { cont.resume(with: cancelled ? .failure(CancellationError()) : result) }
        return live
    }
}

public actor TranscriptionEngine: TranscriptionServing {
    private let tools: ToolPaths
    private let models: ModelDownloader
    private let ytdlp: YtDlpManager
    private let tempDir: URL
    private var modelJobs: [WhisperModel: ModelJob] = [:]
    /// The last previewed YouTube download, as a 16 kHz WAV (keyed by URL, like src/transcribe.js `ytCache`).
    private var ytCache: YtCache?
    private var ytJobs: [URL: YtJob] = [:]
    /// Cache files in use by a running conversion or peak scan, and evicted ones waiting for the last user.
    private var cacheLeases: [URL: Int] = [:]
    private var doomed: Set<URL> = []

    public init(tools: ToolPaths, models: ModelDownloader, ytdlp: YtDlpManager,
                tempDir: URL = FileManager.default.temporaryDirectory) {
        self.tools = tools
        self.models = models
        self.ytdlp = ytdlp
        self.tempDir = tempDir
    }

    deinit {
        if let ytCache { try? FileManager.default.removeItem(at: ytCache.wav) }
        for wav in doomed { try? FileManager.default.removeItem(at: wav) }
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

    // MARK: Waveform preview

    /// `previewURL` is what the trim view plays: the file itself, the remote URL (ffmpeg streams it),
    /// or for YouTube the cached WAV, which stays until another URL is previewed.
    public func waveform(for s: MediaSource, buckets: Int = 800) async throws -> (Waveform, previewURL: URL) {
        switch s {
        case .file(let url):
            return (try await computePeaks(input: url.path, buckets: buckets), url)
        case .remote(let url):
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw TranscribeError.urlLoadFailed }
            guard s.isYouTube else {
                return (try await computePeaks(input: url.absoluteString, buckets: buckets), url)
            }
            guard let wav = try await leaseYouTubeCache(url, create: true) else { throw TranscribeError.urlLoadFailed }
            defer { releaseCache(wav) }
            return (try await computePeaks(input: wav.path, buckets: buckets), wav)
        }
    }

    /// Deletes the cached YouTube preview (once nothing is using it) and abandons any download for one.
    public func clearPreviewCache() {
        for job in ytJobs.values {
            // A caller that joined the download still gets its file; it is just not kept afterwards.
            if job.hasLiveWaiters { job.discard() } else { job.abort() }
        }
        if let c = ytCache { evict(c) }
        ytCache = nil
    }

    /// Decodes to 8 kHz mono PCM and feeds the accumulator as chunks arrive, so memory stays small.
    private nonisolated func computePeaks(input: String, buckets: Int) async throws -> Waveform {
        let box = PeakBox()
        let args = ["-nostats", "-loglevel", "error", "-vn", "-i", input,
                    "-ar", "8000", "-ac", "1", "-f", "s16le", "pipe:1"]
        let result: ProcessResult
        do {
            result = try await runProcess(tools.ffmpeg, args, collectStdout: false, onStdout: { box.push($0) })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw WaveformError.ffmpeg(error.localizedDescription)
        }
        guard result.status == 0 else { throw WaveformError.unreadable }
        return box.finish(buckets)
    }

    // MARK: YouTube preview cache

    /// Returns the cached WAV for `url` with a lease on it (balance with `releaseCache`). With `create`,
    /// a missing cache is downloaded; without it, only a cache or an in-flight download is used and nil
    /// means neither exists. Concurrent callers for one URL share a single download.
    private func leaseYouTubeCache(_ url: URL, create: Bool) async throws -> URL? {
        for _ in 0..<3 {
            try Task.checkCancellation()
            if let c = ytCache, c.url == url, FileManager.default.fileExists(atPath: c.wav.path) {
                cacheLeases[c.wav, default: 0] += 1
                return c.wav
            }
            let job: YtJob
            if let existing = ytJobs[url], existing.isJoinable {
                job = existing
            } else if create {
                job = startYouTubeJob(url)
            } else {
                return nil
            }
            let id = UUID()
            job.register(id)
            do {
                try await job.wait(id)
            } catch is CancellationError {
                // Our own cancellation ends the call (checked at the top); a job that was cancelled
                // by someone else's departure is simply retried.
                continue
            }
            if job.isDiscarded {
                // finishYouTubeJob already leased the file for every caller still waiting.
                if Task.isCancelled { releaseCache(job.wav); throw CancellationError() }
                return job.wav
            }
        }
        throw TranscribeError.urlLoadFailed  // evicted again and again by other previews
    }

    private func startYouTubeJob(_ url: URL) -> YtJob {
        if let old = ytCache, old.url != url {
            evict(old)
            ytCache = nil
        }
        let stamp = "whisper-yt-preview-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString)"
        let wav = tempDir.appendingPathComponent("\(stamp).wav")
        let job = YtJob(wav: wav)
        let task = Task.detached { [self] in
            let outcome: Result<Void, Error>
            do {
                try await downloadYouTube(url, stamp: stamp, output: wav, start: nil, end: nil)
                outcome = .success(())
            } catch {
                try? FileManager.default.removeItem(at: wav)  // no partial cache
                outcome = .failure(error)
            }
            await finishYouTubeJob(job, url: url, wav: wav, outcome: outcome)
        }
        job.start(task)
        ytJobs[url] = job
        return job
    }

    private func finishYouTubeJob(_ job: YtJob, url: URL, wav: URL, outcome: Result<Void, Error>) {
        if ytJobs[url]?.token == job.token { ytJobs[url] = nil }
        let live = job.finish(outcome)
        guard case .success = outcome else { return }
        if job.isDiscarded {
            // Not kept as the cache: lease it for the callers still waiting, and delete it after the last.
            if live > 0 {
                cacheLeases[wav, default: 0] += live
                doomed.insert(wav)
            } else {
                try? FileManager.default.removeItem(at: wav)
            }
        } else {
            if let old = ytCache, old.wav != wav { evict(old) }
            ytCache = YtCache(url: url, wav: wav)
        }
    }

    private func releaseCache(_ wav: URL) {
        let n = (cacheLeases[wav] ?? 1) - 1
        if n > 0 {
            cacheLeases[wav] = n
        } else {
            cacheLeases[wav] = nil
            if doomed.remove(wav) != nil { try? FileManager.default.removeItem(at: wav) }
        }
    }

    /// Deletes an outdated cache file now, or when the last conversion using it finishes.
    private func evict(_ c: YtCache) {
        if (cacheLeases[c.wav] ?? 0) > 0 {
            doomed.insert(c.wav)
        } else {
            try? FileManager.default.removeItem(at: c.wav)
        }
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
            // Reuse a preview's download (or join one in progress); otherwise download straight to the trim.
            if let cached = try await leaseYouTubeCache(url, create: false) {
                defer { releaseCache(cached) }
                try await ffmpegToWav(input: cached.path, output: output, start: r.start, end: r.end, remote: false)
            } else {
                try await downloadYouTube(url, stamp: stamp, output: output, start: r.start, end: r.end)
            }
        }
    }

    private nonisolated func ffmpegToWav(input: String, output: URL, start: Double?, end: Double?, remote: Bool) async throws {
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

    private nonisolated func downloadYouTube(_ url: URL, stamp: String, output: URL, start: Double?, end: Double?) async throws {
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
        let auto = s.language.isEmpty || s.language == "auto"
        let detected = auto ? detectedLanguage(stderr) : nil
        if let detected { onEvent(.language(detected)) }
        let spoken = auto ? detected : s.language
        if s.removeFillers, s.translate || spoken == "en" { raw = removeFillersFromRaw(raw) }
        if raw.isEmpty { return "(no speech detected)" }
        if s.timestamps { return raw }
        let flowed = reflowSegments(raw)
        return flowed.isEmpty ? raw : flowed
    }
}
