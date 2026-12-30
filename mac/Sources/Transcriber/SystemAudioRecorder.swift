import AVFoundation
import CoreGraphics
import ScreenCaptureKit
import TranscriberCore

/// Captures system audio with ScreenCaptureKit (audio only: a 2×2 video at 1 fps whose frames
/// are ignored) and writes it to AAC `.m4a` with AVAssetWriter.
///
/// Permission: without Screen Recording access (`CGPreflightScreenCaptureAccess()` false) it
/// fails with the denied copy. Like Electron, which lets a not-yet-decided status through to
/// `getDisplayMedia` so macOS can prompt (src/main.js:394-403), it first calls
/// `CGRequestScreenCaptureAccess()`: macOS shows its prompt only while access was never decided,
/// and a new grant applies only after relaunch, as the copy says ("then reopen the app").
/// With Screen Recording allowed but System Audio Recording denied the stream starts and
/// delivers no audio; it also delivers none while nothing plays, so silence is not an error:
/// recording (and the timer) start once the stream does, AppModel hints after 3 silent seconds
/// (`receivedAudio`), and only a Stop with no sample at all shows the denied copy.
///
/// The file starts at the first audio buffer (the writer's session starts at its timestamp),
/// so silence before anything played is not in it, and ScreenCaptureKit's gaps while nothing
/// plays are not padded: the file can be shorter than the timer.
/// A stream that stops by itself (the menu-bar Stop Sharing control, a display going away)
/// or a writer failure is reported through `onInterrupted`; AppModel then calls `end()`,
/// which keeps what was written, or throws the writer's error.
@MainActor
final class SystemAudioRecorder {
    let fileURL: URL
    var onInterrupted: ((Error) -> Void)?
    /// Why the last `stop()` returned nil, when the writer failed.
    private(set) var failure: Error?

    private var stream: SCStream?
    private var sink: AudioSink?
    private var startedAt: ContinuousClock.Instant?
    /// Set by stop and cancel, so a start still in progress gives up.
    private var stopped = false
    private let firstSample = FirstSampleFlag()

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Seconds since the stream started capturing.
    var elapsed: TimeInterval {
        guard let startedAt else { return 0 }
        let d = ContinuousClock.now - startedAt
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    func start() async throws {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw RecordingError.screenDenied
        }
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw Self.mapped(error)
        }
        try checkNotStopped()
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
                ?? content.displays.first else {
            throw RecordingError.captureFailed("No display found")
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let sink = AudioSink(fileURL: fileURL, firstSample: firstSample) { [weak self] error in
            Task { @MainActor in self?.streamFailed(error) }
        }
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []),
                              configuration: config, delegate: sink)
        do {
            try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
            // The frames are dropped; without a screen output SCStream logs each one it can't deliver.
            try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        } catch {
            throw RecordingError.captureFailed(error.localizedDescription)
        }
        self.stream = stream
        self.sink = sink
        do {
            try await stream.startCapture()
        } catch {
            await teardown()
            throw Self.mapped(error)
        }
        try checkNotStopped()
        startedAt = .now
    }

    /// Stops capturing and finishes the file before returning it. Nil when nothing was
    /// written (see `failure` for a writer error).
    func stop() async -> URL? {
        stopped = true
        startedAt = nil
        let stream = self.stream, sink = self.sink
        self.stream = nil
        self.sink = nil
        guard let sink else { return nil }
        try? await stream?.stopCapture()
        switch await sink.finish() {
        case .success(true):
            return fileURL
        case .success(false):
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        case .failure(let error):
            failure = error
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
    }

    /// Stops the stream, cancels the writer and deletes the file.
    func cancel() async {
        stopped = true
        await teardown()
    }

    // MARK: Helpers

    private func teardown() async {
        let stream = self.stream, sink = self.sink
        self.stream = nil
        self.sink = nil
        startedAt = nil
        try? await stream?.stopCapture()
        sink?.cancel()
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// `cancel()` without waiting for the stream to stop (quitting ends it anyway).
    fileprivate func teardownNow() {
        stopped = true
        stream?.stopCapture(completionHandler: nil)
        sink?.cancel()
        stream = nil
        sink = nil
        startedAt = nil
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func streamFailed(_ error: Error) {
        guard stream != nil else { return } // stopped on purpose meanwhile
        onInterrupted?(Self.mapped(error))
    }

    private func checkNotStopped() throws {
        if stopped { throw CancellationError() }
    }

    private static func mapped(_ error: Error) -> Error {
        if let e = error as? RecordingError { return e }
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.userDeclined.rawValue {
            return RecordingError.screenDenied
        }
        return RecordingError.captureFailed(error.localizedDescription)
    }
}

extension SystemAudioRecorder: AudioRecording {
    var receivedAudio: Bool { firstSample.isSet }
    func begin() async throws { try await start() }

    func end() async throws -> URL? {
        if let url = await stop() { return url }
        if let failure {
            throw failure as? RecordingError ?? RecordingError.captureFailed(failure.localizedDescription)
        }
        return nil
    }

    func discard() async { await cancel() }
    func abandon() { teardownNow() }
}

/// Receives the stream's samples on its own queue and writes the audio. Everything except
/// the immutable lets is touched only on `queue`.
private final class AudioSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.transcriber.system-audio")
    private let fileURL: URL
    private let firstSample: FirstSampleFlag
    private let onError: @Sendable (Error) -> Void

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var wroteSamples = false
    private var writeError: Error?
    private var done = false

    init(fileURL: URL, firstSample: FirstSampleFlag, onError: @escaping @Sendable (Error) -> Void) {
        self.fileURL = fileURL
        self.firstSample = firstSample
        self.onError = onError
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, !done, writeError == nil,
              buffer.isValid, buffer.numSamples > 0, buffer.dataReadiness == .ready else { return }
        firstSample.set()
        if writer == nil { setUpWriter(for: buffer) }
        guard let writer, let input, writer.status == .writing else { return }
        guard input.isReadyForMoreMediaData else { return }
        if input.append(buffer) {
            wroteSamples = true
        } else {
            fail(writer.error ?? RecordingError.captureFailed("The audio could not be written."))
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError(error)
    }

    /// The encoder follows what the first buffer reports (rate and channel count).
    private func setUpWriter(for buffer: CMSampleBuffer) {
        guard let format = buffer.formatDescription,
              let asbd = format.audioStreamBasicDescription else {
            return fail(RecordingError.captureFailed("Unsupported audio format."))
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: asbd.mSampleRate,
            AVNumberOfChannelsKey: min(max(Int(asbd.mChannelsPerFrame), 1), 2),
            AVEncoderBitRateKey: 128_000,
        ]
        do {
            try? FileManager.default.removeItem(at: fileURL)
            let w = try AVAssetWriter(outputURL: fileURL, fileType: .m4a)
            let i = AVAssetWriterInput(mediaType: .audio, outputSettings: settings, sourceFormatHint: format)
            i.expectsMediaDataInRealTime = true
            guard w.canAdd(i) else { throw RecordingError.captureFailed("Unsupported audio format.") }
            w.add(i)
            guard w.startWriting() else {
                throw w.error ?? RecordingError.captureFailed("The audio file could not be created.")
            }
            w.startSession(atSourceTime: buffer.presentationTimeStamp)
            writer = w
            input = i
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        guard writeError == nil else { return }
        writeError = error
        writer?.cancelWriting()
        let message = (error as? RecordingError) ?? RecordingError.captureFailed(error.localizedDescription)
        onError(message)
    }

    /// Finishes the file. True when samples were written, false when there were none.
    func finish() async -> Result<Bool, Error> {
        await withCheckedContinuation { (c: CheckedContinuation<Result<Bool, Error>, Never>) in
            queue.async {
                self.done = true
                if let error = self.writeError { return c.resume(returning: .failure(error)) }
                guard let writer = self.writer, let input = self.input,
                      writer.status == .writing, self.wroteSamples else {
                    self.writer?.cancelWriting()
                    return c.resume(returning: .success(false))
                }
                input.markAsFinished()
                nonisolated(unsafe) let w = writer
                writer.finishWriting {
                    if w.status == .completed {
                        c.resume(returning: .success(true))
                    } else {
                        c.resume(returning: .failure(
                            w.error ?? RecordingError.captureFailed("The audio file could not be finished.")))
                    }
                }
            }
        }
    }

    /// Stops writing at once; the caller deletes the file.
    func cancel() {
        queue.sync {
            done = true
            writer?.cancelWriting()
            writer = nil
            input = nil
        }
    }
}
