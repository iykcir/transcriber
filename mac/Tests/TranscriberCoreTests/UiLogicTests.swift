import Foundation
import Testing
@testable import TranscriberCore

@Suite struct UiLogicTests {
    @Test func progressTextCases() {
        #expect(progressText(.download, 30, isStream: false) == "Downloading model… 30%")
        #expect(progressText(.transcribe, 2, isStream: false) == "Preparing audio…")
        #expect(progressText(.transcribe, 2, isStream: true) == "Fetching audio…")
        #expect(progressText(.transcribe, 42, isStream: false) == "Transcribing… 42%")
    }

    @Test func canLoadMediaBlockedOnlyWhileRecordingOrTranscribing() {
        for s in [AppState.empty, .resolving, .loaded, .transcribed] { #expect(canLoadMedia(s)) }
        for s in [AppState.recording, .transcribing] { #expect(!canLoadMedia(s)) }
    }

    @Test func relativeTimeIsTimeZoneIndependent() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
            cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        let now = at(2026, 10, 21, 15)
        func rel(_ d: Date) -> String { relativeTime(d, now: now, calendar: cal) }
        #expect(rel(now.addingTimeInterval(-20)) == "Just now")
        #expect(rel(now.addingTimeInterval(-5 * 60)) == "5 min ago")
        #expect(rel(now.addingTimeInterval(-3 * 3600)) == "3 hr ago")
        #expect(rel(at(2026, 10, 20, 9)) == "Yesterday")
        #expect(rel(at(2026, 10, 3, 9)) == "Oct 3")
        #expect(rel(at(2025, 12, 30, 9)) == "Dec 30, 2025")
    }

    @Test func hasSpokenTextIgnoresSilenceMarkers() {
        #expect(!hasSpokenText("[00:00:00.000 --> 00:00:10.000]   [BLANK_AUDIO]"))
        #expect(!hasSpokenText("[BLANK_AUDIO]\n[MUSIC]\n(silence)\n[ Silence ]"))
        #expect(!hasSpokenText("  \n "))
        #expect(hasSpokenText("[00:00:00.000 --> 00:00:02.000]   Hello there."))
        #expect(hasSpokenText("Hello [MUSIC] there."))
    }

    @Test func formatTopicTimeCases() {
        #expect(formatTopicTime(245) == "4:05")
        #expect(formatTopicTime(nil) == "")
        #expect(formatTopicTime(3725.9) == "1:02:05")
    }

    @Test func formatTopicTimeIgnoresTimesThatAreNotUsable() {
        // A summary read from history.json may hold anything; none of these may trap.
        #expect(formatTopicTime(.nan) == "")
        #expect(formatTopicTime(.infinity) == "")
        #expect(formatTopicTime(-.infinity) == "")
        #expect(formatTopicTime(-5) == "")
        #expect(formatTopicTime(1e30) == "")
    }

    @Test func statsLabelCases() {
        #expect(statsLabel(words: 0, durationSec: 30) == "")
        #expect(statsLabel(words: 1) == "1 word")
        #expect(statsLabel(words: 1204, durationSec: 725) == "1,204 words · 12:05")
        #expect(statsLabel(words: 9000, durationSec: 3725) == "9,000 words · 1:02:05")
    }

    @Test func commandAvailability() {
        for s in [AppState.empty, .recording, .resolving, .transcribing, .transcribed] {
            #expect(!CommandAvailability(state: s, settingsOpen: false).transcribe)
        }
        #expect(CommandAvailability(state: .loaded, settingsOpen: false).transcribe)
        for s in [AppState.empty, .recording, .resolving, .loaded, .transcribing] {
            let c = CommandAvailability(state: s, settingsOpen: false)
            #expect(!c.export && !c.copy)
        }
        let done = CommandAvailability(state: .transcribed, settingsOpen: false)
        #expect(done.export && done.copy)
        for s in [AppState.empty, .recording, .resolving, .loaded, .transcribing, .transcribed] {
            #expect(CommandAvailability(state: s, settingsOpen: true) == CommandAvailability(state: .empty, settingsOpen: false))
        }
    }
}
