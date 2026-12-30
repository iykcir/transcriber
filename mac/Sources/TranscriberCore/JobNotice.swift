import Foundation

// What (if anything) to tell the user when a transcription ends. Only when
// they've switched away. Port of src/notify.js.

public enum JobOutcome: Sendable { case done, failed, cancelled }

public struct JobNotice: Equatable {
    public let title: String
    public let body: String
}

public func jobNotice(outcome: JobOutcome, name: String?, focused: Bool) -> JobNotice? {
    if focused || outcome == .cancelled { return nil }
    let body = (name?.isEmpty == false ? name : nil) ?? "Your transcript is ready."
    return JobNotice(title: outcome == .done ? "Transcription complete" : "Transcription failed", body: body)
}
