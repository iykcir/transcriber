import Foundation

// Recording from the microphone or system audio (src/renderer.js:142-245). The recorder
// writes to tmp; a finished recording loads like a dropped file and, as in Electron, stays
// in tmp afterwards. A capture that ends by itself (the stream stopped, an encoder error) is
// finished like Stop, as Electron's MediaRecorder onstop saves what it has; only when nothing
// usable was recorded does it show the error. Every other ending (cancel, a failed start, a
// result that arrives after the window closed) deletes the file.

extension AppModel {
    public func startRecording(_ source: RecordingSource) async {
        guard canLoadMedia(state) else { return toastBusy() }
        guard let makeRecorder else { return }
        let recorder = makeRecorder(source, recordingFileURL(in: recordingDirectory))
        beginRecording()
        guard state == .recording else { return }
        recordingSource = source
        recordingElapsed = 0
        recordingHint = nil
        recordingStopping = false
        activeRecorder = recorder
        recorder.onInterrupted = { [weak self, weak recorder] error in
            guard let self, let recorder else { return }
            Task { await self.recordingInterrupted(recorder, error) }
        }
        startRecordingTicker()
        do {
            try await recorder.begin()
        } catch {
            await recordingFailed(recorder, error)
            return
        }
        // Cancelled (or the window closed) while starting: make sure nothing keeps capturing.
        if activeRecorder !== recorder {
            await recorder.discard()
            removeRecording(recorder.fileURL)
        }
    }

    /// Finishes the file and loads it.
    public func stopRecording() async {
        guard state == .recording, let recorder = activeRecorder, !recordingStopping else { return }
        await finish(recorder, interruption: nil)
    }

    /// Back to the empty drop zone, keeping nothing.
    public func cancelRecording() async {
        guard state == .recording, let recorder = activeRecorder, !recordingStopping else { return }
        endRecordingSession()
        await finishRecording(nil)
        await recorder.discard()
        removeRecording(recorder.fileURL)
    }

    /// Cancel for when there is no time to wait: the window closing or the app quitting.
    public func abandonRecording() {
        guard state == .recording else { return }
        let recorder = activeRecorder
        endRecordingSession()
        recorder?.abandon()
        if let recorder { removeRecording(recorder.fileURL) }
        mediaGeneration += 1 // a pending stop's file is dropped
        endRecordingState()
    }

    // MARK: Helpers

    /// Capture ended by itself: keep what was recorded, as Stop would.
    private func recordingInterrupted(_ recorder: any AudioRecording, _ error: Error) async {
        guard state == .recording, activeRecorder === recorder, !recordingStopping else { return }
        await finish(recorder, interruption: error)
    }

    /// Stops the recorder, finishes its file and loads it. With nothing recorded, an
    /// interruption's error shows, or for system audio that heard nothing for at least the hint
    /// delay the denied copy (otherwise a plain Stop just returns to empty); a failure to
    /// finish the file always shows.
    private func finish(_ recorder: any AudioRecording, interruption: Error?) async {
        let source = recordingSource ?? .microphone
        recordingStopping = true
        stopRecordingTicker()
        let generation = mediaGeneration
        // Read before `end()`, which stops the recorder's clock.
        let elapsed = recorder.elapsed
        let result: Result<URL?, Error>
        do { result = .success(try await recorder.end()) } catch { result = .failure(error) }
        // Only once the hint could show: a Stop in the first seconds (or while the stream
        // starts) with nothing heard yet is just a Stop.
        let heardNothing = source == .systemAudio && !recorder.receivedAudio && elapsed >= noAudioHintDelay
        // The window closed (or the app quit) while the file was finishing: nothing loads it.
        guard generation == mediaGeneration, activeRecorder === recorder, state == .recording else {
            removeRecording(recorder.fileURL)
            return
        }
        activeRecorder = nil
        recordingStopping = false
        switch result {
        case .success(let url?):
            await finishRecording(url)
        case .success(nil):
            removeRecording(recorder.fileURL)
            await finishRecording(nil)
            if let error = interruption ?? (heardNothing ? RecordingError.noSystemAudio : nil) {
                errorMessage = recordingErrorMessage(error, source: source)
            }
        case .failure(let error):
            removeRecording(recorder.fileURL)
            await finishRecording(nil)
            errorMessage = recordingErrorMessage(error, source: source)
        }
    }

    /// A start that failed: nothing was recorded.
    private func recordingFailed(_ recorder: any AudioRecording, _ error: Error) async {
        guard activeRecorder === recorder, !recordingStopping else { return }
        let source = recordingSource ?? .microphone
        endRecordingSession()
        await finishRecording(nil)
        errorMessage = recordingErrorMessage(error, source: source)
        await recorder.discard()
        removeRecording(recorder.fileURL)
    }

    private func endRecordingSession() {
        activeRecorder = nil
        recordingStopping = false
        stopRecordingTicker()
    }

    private func startRecordingTicker() {
        recordingTicker?.cancel()
        let interval = recordingTickInterval
        recordingTicker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tickRecording()
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func stopRecordingTicker() {
        recordingTicker?.cancel()
        recordingTicker = nil
    }

    private func tickRecording() {
        guard let recorder = activeRecorder, !recordingStopping else { return }
        let elapsed = recorder.elapsed
        if elapsed != recordingElapsed { recordingElapsed = elapsed }
        let hint = TranscriberCore.recordingHint(source: recordingSource, elapsed: elapsed, receivedAudio: recorder.receivedAudio)
        if hint != recordingHint { recordingHint = hint }
    }

    private func removeRecording(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
