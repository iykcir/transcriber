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
    /// A system-audio recording was stopped without a single audio sample: nothing was playing,
    /// or System Audio Recording is denied.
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
    /// True once any audio arrived. The microphone always delivers; system audio only while
    /// something plays (and never without permission).
    var receivedAudio: Bool { get }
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
    /// Shown under the label while a system-audio recording has heard nothing (`noAudioHint`).
    public let hint: String?

    public init(label: String, timer: String, hint: String? = nil) {
        self.label = label
        self.timer = timer
        self.hint = hint
    }
}

public func recordingPanel(state: AppState, source: RecordingSource?, elapsed: TimeInterval,
                           hint: String? = nil) -> RecordingPanel? {
    guard state == .recording, let source else { return nil }
    return RecordingPanel(label: recordingLabel(source), timer: formatRecordingTime(elapsed), hint: hint)
}

public let noAudioHint = "Nothing heard yet — play some audio. If it's playing, check System Settings › Privacy & Security › Screen & System Audio Recording."

/// How long a system-audio recording may stay silent before the hint shows.
public let noAudioHintDelay: TimeInterval = 3

/// The hint for a system-audio recording that has heard nothing for `noAudioHintDelay`
/// seconds of its own clock. Not an error: it keeps recording, since ScreenCaptureKit only
/// delivers audio while something plays.
public func recordingHint(source: RecordingSource?, elapsed: TimeInterval, receivedAudio: Bool) -> String? {
    guard source == .systemAudio, !receivedAudio, elapsed >= noAudioHintDelay else { return nil }
    return noAudioHint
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
