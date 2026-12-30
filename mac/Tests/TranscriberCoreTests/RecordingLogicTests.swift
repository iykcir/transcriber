import Foundation
import Testing
@testable import TranscriberCore

@Suite struct RecordingLogicTests {
    // MARK: Timer

    @Test func timerIsMinutesAndPaddedSeconds() {
        #expect(formatRecordingTime(0) == "0:00")
        #expect(formatRecordingTime(0.99) == "0:00")
        #expect(formatRecordingTime(1) == "0:01")
        #expect(formatRecordingTime(59.9) == "0:59")
        #expect(formatRecordingTime(65) == "1:05")
        #expect(formatRecordingTime(600) == "10:00")
        // Electron's timer never rolls over into hours.
        #expect(formatRecordingTime(3725) == "62:05")
    }

    @Test func timerTreatsBadValuesAsZero() {
        #expect(formatRecordingTime(-3) == "0:00")
        #expect(formatRecordingTime(.nan) == "0:00")
        #expect(formatRecordingTime(.infinity) == "0:00")
    }

    // MARK: Error copy (src/renderer.js:142-181)

    @Test func micErrors() {
        #expect(recordingErrorMessage(RecordingError.micDenied, source: .microphone)
                == "Microphone access denied. Check System Settings → Privacy & Security → Microphone.")
        #expect(recordingErrorMessage(RecordingError.micFailed("Requested device not found"), source: .microphone)
                == "Could not access microphone: Requested device not found")
    }

    @Test func systemAudioErrors() {
        #expect(recordingErrorMessage(RecordingError.screenDenied, source: .systemAudio)
                == "Screen recording access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen the app.")
        #expect(recordingErrorMessage(RecordingError.noSystemAudio, source: .systemAudio)
                == "System audio access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording.")
        #expect(recordingErrorMessage(RecordingError.captureFailed("The display went away"), source: .systemAudio)
                == "Could not capture system audio: The display went away")
    }

    @Test func otherErrorsUseTheSourcesFallbackWithTheirMessage() {
        struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
        #expect(recordingErrorMessage(Boom(), source: .microphone) == "Could not access microphone: boom")
        #expect(recordingErrorMessage(Boom(), source: .systemAudio) == "Could not capture system audio: boom")
    }

    // MARK: File naming

    @Test func fileIsNamedAfterTheMillisecondTimestamp() {
        let dir = URL(fileURLWithPath: "/tmp/x", isDirectory: true)
        let url = recordingFileURL(in: dir, now: Date(timeIntervalSince1970: 1_700_000_000.123))
        #expect(url.path == "/tmp/x/recording-1700000000123.m4a")
    }

    // MARK: UI state

    @Test func labels() {
        #expect(recordingLabel(.microphone) == "Recording from microphone…")
        #expect(recordingLabel(.systemAudio) == "Capturing system audio…")
    }

    @Test func panelOnlyWhileRecording() {
        #expect(recordingPanel(state: .recording, source: .microphone, elapsed: 65)
                == RecordingPanel(label: "Recording from microphone…", timer: "1:05"))
        #expect(recordingPanel(state: .recording, source: .systemAudio, elapsed: 0)
                == RecordingPanel(label: "Capturing system audio…", timer: "0:00"))
        #expect(recordingPanel(state: .recording, source: nil, elapsed: 3) == nil)
        for s in [AppState.empty, .resolving, .loaded, .transcribing, .transcribed] {
            #expect(recordingPanel(state: s, source: .microphone, elapsed: 3) == nil)
        }
    }

    @Test func recordButtonsOnlyInTheEmptyState() {
        #expect(showsRecordButtons(.empty))
        for s in [AppState.recording, .resolving, .loaded, .transcribing, .transcribed] {
            #expect(!showsRecordButtons(s))
        }
    }
}

// MARK: Microphone access

@MainActor
private final class FakeAuthorizer: MicAuthorizing {
    var status: MicAccess
    let grants: Bool
    private(set) var requests = 0
    init(_ status: MicAccess, grants: Bool = true) {
        self.status = status
        self.grants = grants
    }
    func requestAccess() async -> Bool {
        requests += 1
        status = grants ? .authorized : .denied
        return grants
    }
}

@MainActor
@Suite struct MicAccessTests {
    @Test func authorizedGoesAheadWithoutAsking() async throws {
        let auth = FakeAuthorizer(.authorized)
        try await ensureMicAccess(auth)
        #expect(auth.requests == 0)
    }

    @Test func deniedOrRestrictedFailsWithoutAsking() async {
        for status in [MicAccess.denied, .restricted] {
            let auth = FakeAuthorizer(status)
            await #expect(throws: RecordingError.micDenied) { try await ensureMicAccess(auth) }
            #expect(auth.requests == 0)
        }
    }

    @Test func undecidedAsksAndWaitsForTheAnswer() async throws {
        let yes = FakeAuthorizer(.notDetermined, grants: true)
        try await ensureMicAccess(yes)
        #expect(yes.requests == 1)

        let no = FakeAuthorizer(.notDetermined, grants: false)
        await #expect(throws: RecordingError.micDenied) { try await ensureMicAccess(no) }
        #expect(no.requests == 1)
    }
}

// MARK: Watchdog

/// A sleep that only returns once `fire()` is called (or throws when its task is cancelled).
private final class ManualSleep: Sendable {
    private let state = LockedBox<(fired: Bool, waiters: [CheckedContinuation<Void, Never>], requested: [Duration])>(
        (false, [], []))

    var requested: [Duration] { state.get.requested }

    func sleep(_ d: Duration) async throws {
        await withCheckedContinuation { c in
            let resumeNow = state.mutate { s -> Bool in
                s.requested.append(d)
                if s.fired { return true }
                s.waiters.append(c)
                return false
            }
            if resumeNow { c.resume() }
        }
        try Task.checkCancellation()
    }

    func fire() {
        let waiters = state.mutate { s -> [CheckedContinuation<Void, Never>] in
            s.fired = true
            defer { s.waiters = [] }
            return s.waiters
        }
        for w in waiters { w.resume() }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    var get: T { lock.withLock { value } }
    func mutate<R>(_ f: (inout T) -> R) -> R { lock.withLock { f(&value) } }
}

@Suite struct SampleWatchdogTests {
    @Test func timesOutAfterThreeSecondsWithoutSamples() async {
        let clock = ManualSleep()
        let dog = SampleWatchdog(sleep: clock.sleep)
        async let result = dog.waitForFirstSample()
        while clock.requested.isEmpty { await Task.yield() }
        #expect(clock.requested == [.seconds(3)])
        clock.fire()
        #expect(await result == false)
    }

    @Test func aSampleBeforeWaitingSucceedsAtOnce() async {
        let clock = ManualSleep()
        let dog = SampleWatchdog(sleep: clock.sleep)
        dog.sampleArrived()
        #expect(await dog.waitForFirstSample() == true)
    }

    @Test func aSampleWhileWaitingSucceeds() async {
        let clock = ManualSleep()
        let dog = SampleWatchdog(sleep: clock.sleep)
        async let result = dog.waitForFirstSample()
        while clock.requested.isEmpty { await Task.yield() }
        dog.sampleArrived()
        #expect(await result == true)
        // A late timeout changes nothing.
        clock.fire()
        #expect(await dog.waitForFirstSample() == true)
    }

    @Test func aSampleAfterTheTimeoutDoesNotRevive() async {
        let dog = SampleWatchdog(sleep: { _ in })
        #expect(await dog.waitForFirstSample() == false)
        dog.sampleArrived()
        #expect(await dog.waitForFirstSample() == false)
    }

    @Test func cancelEndsTheWaitWithoutASample() async {
        let clock = ManualSleep()
        let dog = SampleWatchdog(sleep: clock.sleep)
        async let result = dog.waitForFirstSample()
        while clock.requested.isEmpty { await Task.yield() }
        dog.cancel()
        #expect(await result == false)
    }
}
