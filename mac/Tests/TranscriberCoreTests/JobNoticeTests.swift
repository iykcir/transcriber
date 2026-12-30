import Testing
@testable import TranscriberCore

@Suite struct JobNoticeTests {
    @Test func notifiesOnlyWhenNotFocused() {
        #expect(jobNotice(outcome: .done, name: "a.mp3", focused: true) == nil)
        #expect(jobNotice(outcome: .done, name: "a.mp3", focused: false) == JobNotice(title: "Transcription complete", body: "a.mp3"))
        #expect(jobNotice(outcome: .failed, name: "a.mp3", focused: false) == JobNotice(title: "Transcription failed", body: "a.mp3"))
    }

    @Test func cancelNeverNotifiesAndMissingNameFallsBack() {
        #expect(jobNotice(outcome: .cancelled, name: "a.mp3", focused: false) == nil)
        #expect(jobNotice(outcome: .done, name: "", focused: false)?.body == "Your transcript is ready.")
        #expect(jobNotice(outcome: .failed, name: nil, focused: false)?.body == "Your transcript is ready.")
    }
}
