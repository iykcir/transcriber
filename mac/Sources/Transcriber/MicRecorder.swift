import AVFoundation
import TranscriberCore

/// Records the default microphone to AAC `.m4a` with AVAudioRecorder.
///
/// Permission: denied or restricted access fails at once with the denied copy. When access was
/// never decided, recording starts and macOS shows its own prompt; if the person denies it
/// meanwhile, the file is silence, so `end()` checks again and reports the denial instead.
@MainActor
final class MicRecorder: NSObject {
    let fileURL: URL
    var onInterrupted: ((Error) -> Void)?
    private var recorder: AVAudioRecorder?

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Seconds recorded, from the recorder's own clock.
    var elapsed: TimeInterval {
        guard let recorder, recorder.isRecording else { return 0 }
        return recorder.currentTime
    }

    func start() throws {
        if Self.accessDenied { throw RecordingError.micDenied }
        // Chromium's message for getUserMedia without an input device.
        guard AVCaptureDevice.default(for: .audio) != nil else {
            throw RecordingError.micFailed("Requested device not found")
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        let r: AVAudioRecorder
        do {
            r = try AVAudioRecorder(url: fileURL, settings: settings)
        } catch {
            throw RecordingError.micFailed(error.localizedDescription)
        }
        r.delegate = self
        guard r.record() else { throw RecordingError.micFailed("The recording could not start.") }
        recorder = r
    }

    /// Stops; AVAudioRecorder has finished the file when `stop()` returns.
    func stop() -> URL {
        recorder?.stop()
        recorder = nil
        return fileURL
    }

    /// Stops and deletes the file.
    func cancel() {
        recorder?.stop()
        recorder?.deleteRecording()
        recorder = nil
        try? FileManager.default.removeItem(at: fileURL)
    }

    private static var accessDenied: Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted: true
        default: false
        }
    }
}

extension MicRecorder: AVAudioRecorderDelegate {
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let message = error?.localizedDescription ?? "The recording failed."
        Task { @MainActor in
            guard self.recorder != nil else { return }
            self.onInterrupted?(RecordingError.micFailed(message))
        }
    }
}

extension MicRecorder: AudioRecording {
    func begin() async throws { try start() }

    func end() async throws -> URL? {
        let url = stop()
        if Self.accessDenied {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.micDenied
        }
        return url
    }

    func discard() async { cancel() }
    func abandon() { cancel() }
}
