import Foundation

// Recording from the microphone or system audio (src/renderer.js:142-245). The recorder
// writes to tmp; a finished recording loads like a dropped file and, as in Electron, stays
// in tmp afterwards. Every other ending (cancel, failure, a result that arrives after the
// window closed) deletes the file.

extension AppModel {
    public func startRecording(_ source: RecordingSource) async {
        guard canLoadMedia(state) else { return toastBusy() }
        guard let makeRecorder else { return }
        let recorder = makeRecorder(source, recordingFileURL(in: recordingDirectory))
        beginRecording()
        guard state == .recording else { return }
        recordingSource = source
        recordingElapsed = 0
        recordingStopping = false
        activeRecorder = recorder
        recorder.onInterrupted = { [weak self, weak recorder] error in
            guard let self, let recorder else { return }
            Task { await self.recordingFailed(recorder, error) }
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
        let source = recordingSource ?? .microphone
        recordingStopping = true
        stopRecordingTicker()
        let generation = mediaGeneration
        let result: Result<URL?, Error>
        do { result = .success(try await recorder.end()) } catch { result = .failure(error) }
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
        case .failure(let error):
            removeRecording(recorder.fileURL)
            await finishRecording(nil)
            errorMessage = recordingErrorMessage(error, source: source)
        }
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
        recordingSource = nil
        recordingElapsed = 0
        state = .empty
        refreshRecents()
    }

    // MARK: Helpers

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
                self?.tickRecording()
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
    }

    private func removeRecording(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
