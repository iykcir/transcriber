import Foundation

// The pure parts of recording from the microphone or system audio: the timer, the error copy
// (src/renderer.js:142-181), the file name and what the drop zone shows. The capture classes
// live in the app target behind `AudioRecording`.

public enum RecordingSource: Sendable, Equatable { case microphone, systemAudio }

public enum RecordingError: Error, Equatable, Sendable {
    /// Microphone permission is denied or restricted.
    case micDenied
    case micFailed(String)
    /// Screen Recording permission is missing (`CGPreflightScreenCaptureAccess()` is false).
    case screenDenied
    /// The stream started but no audio arrived in time: System Audio Recording is denied.
    case noSystemAudio
    case captureFailed(String)
}

/// One recording, driven by AppModel. The recorder writes to `fileURL`; AppModel deletes that
/// file whenever the recording is not loaded (cancel, failure, a stale result).
@MainActor
public protocol AudioRecording: AnyObject {
    var fileURL: URL { get }
    /// Seconds recorded so far, from the recorder's own clock; 0 before it starts.
    var elapsed: TimeInterval { get }
    /// Set by AppModel: called on the main actor when capture fails mid-recording.
    var onInterrupted: ((Error) -> Void)? { get set }
    /// Starts capturing; throws a `RecordingError` (or another error) when it can't.
    /// A `discard()` or `abandon()` while this is pending must make it stop capturing.
    func begin() async throws
    /// Stops and finishes the file. Nil when nothing was recorded.
    func end() async throws -> URL?
    /// Stops without keeping anything.
    func discard() async
    /// `discard()` for when there is no time to wait (quit): stops what it can synchronously.
    func abandon()
}

/// The recording timer: minutes and seconds, minutes never rolling over into hours (Electron).
public func formatRecordingTime(_ elapsed: TimeInterval) -> String {
    let total = elapsed.isFinite && elapsed > 0 ? Int(elapsed.rounded(.down)) : 0
    let s = total % 60
    return "\(total / 60):\(s < 10 ? "0" : "")\(s)"
}

public func recordingLabel(_ source: RecordingSource) -> String {
    switch source {
    case .microphone: "Recording from microphone…"
    case .systemAudio: "Capturing system audio…"
    }
}

public func recordingErrorMessage(_ error: Error, source: RecordingSource) -> String {
    switch error as? RecordingError {
    case .micDenied:
        return "Microphone access denied. Check System Settings → Privacy & Security → Microphone."
    case .micFailed(let message):
        return "Could not access microphone: \(message)"
    case .screenDenied:
        return "Screen recording access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen the app."
    case .noSystemAudio:
        return "System audio access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording."
    case .captureFailed(let message):
        return "Could not capture system audio: \(message)"
    case nil:
        let message = error.localizedDescription
        switch source {
        case .microphone: return "Could not access microphone: \(message)"
        case .systemAudio: return "Could not capture system audio: \(message)"
        }
    }
}

/// `recording-<ms since 1970>.m4a`, as Electron names its recordings (with .webm).
public func recordingFileURL(in dir: URL, now: Date = .now) -> URL {
    let ms = Int64((now.timeIntervalSince1970 * 1000).rounded(.down))
    return dir.appendingPathComponent("recording-\(ms).m4a")
}

/// What replaces the drop zone's content while recording. Stop and Cancel always show.
public struct RecordingPanel: Equatable, Sendable {
    public let label: String
    public let timer: String
}

public func recordingPanel(state: AppState, source: RecordingSource?, elapsed: TimeInterval) -> RecordingPanel? {
    guard state == .recording, let source else { return nil }
    return RecordingPanel(label: recordingLabel(source), timer: formatRecordingTime(elapsed))
}

/// Record mic and System audio sit in the empty drop zone's input row, hidden while recording.
public func showsRecordButtons(_ state: AppState) -> Bool {
    state == .empty
}

// MARK: Microphone access

public enum MicAccess: Sendable { case notDetermined, denied, restricted, authorized }

/// The microphone permission; the app wraps AVCaptureDevice.
@MainActor
public protocol MicAuthorizing: AnyObject {
    var status: MicAccess { get }
    /// Shows the system prompt and returns the answer.
    func requestAccess() async -> Bool
}

/// Like Electron's getUserMedia: an undecided permission is asked for and the answer awaited
/// before recording; a denial fails with the denied copy.
@MainActor
public func ensureMicAccess(_ auth: MicAuthorizing) async throws {
    switch auth.status {
    case .authorized: return
    case .denied, .restricted: throw RecordingError.micDenied
    case .notDetermined:
        guard await auth.requestAccess() else { throw RecordingError.micDenied }
    }
}
