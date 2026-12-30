import AVFoundation
import TranscriberCore

/// Records the default microphone to AAC `.m4a` with AVAudioRecorder.
///
/// Permission: `begin()` asks first when access was never decided and waits for the answer,
/// as Electron's getUserMedia does; denied or restricted access fails with the denied copy.
/// An encoder error mid-recording keeps what was recorded when the file is readable.
@MainActor
final class MicRecorder: NSObject {
    let fileURL: URL
    var onInterrupted: ((Error) -> Void)?
    private var recorder: AVAudioRecorder?
    private let authorizer: MicAuthorizing
    /// Set by cancel (or a stop before recording began), so a begin still waiting on the
    /// permission prompt gives up.
    private var cancelled = false
    /// The encoder reported an error: the file may be unusable.
    private var encodeFailed = false

    init(fileURL: URL, authorizer: MicAuthorizing = SystemMicAuthorizer()) {
        self.fileURL = fileURL
        self.authorizer = authorizer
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
        cancelled = true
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
            self.encodeFailed = true
            self.onInterrupted?(RecordingError.micFailed(message))
        }
    }
}

extension MicRecorder: AudioRecording {
    var receivedAudio: Bool { true }

    func begin() async throws {
        try await ensureMicAccess(authorizer)
        if cancelled { throw CancellationError() }
        try start()
    }

    /// The file, or nil when an encoder error left nothing readable or recording never began.
    func end() async throws -> URL? {
        // Stopped while `begin()` still waits on the permission prompt: nothing was recorded,
        // and a later grant must not start the microphone.
        guard recorder != nil else {
            cancelled = true
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        let url = stop()
        if Self.accessDenied {
            try? FileManager.default.removeItem(at: url)
            throw RecordingError.micDenied
        }
        if encodeFailed && !Self.hasAudio(url) {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    private static func hasAudio(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else { return false }
        return file.length > 0
    }

    func discard() async { cancel() }
    func abandon() { cancel() }
}

/// The real microphone permission.
@MainActor
final class SystemMicAuthorizer: MicAuthorizing {
    var status: MicAccess {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        default: .notDetermined
        }
    }

    func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}
