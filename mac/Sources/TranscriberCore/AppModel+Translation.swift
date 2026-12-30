import Foundation

// AppModel's Translate to English: one run at a time, dropped when the media changes
// (`mediaGeneration`) or the run is cancelled (`translateRun`). Port of translateTranscript
// in src/renderer.js; the translator is Apple's on-device one instead of Google.

extension AppModel {
    /// Translates the transcript paragraph by paragraph, then replaces it and saves it to the
    /// history entry. Summaries are kept. Ignored while a translation or summary runs.
    public func translateTranscript() async {
        guard state == .transcribed, !translating, summaryRunning == nil, let translator else { return }
        // A pending edit is saved first, so it is what gets translated and can't land later.
        flushTranscriptEdit()
        let text = TranslatableText(transcript)
        let pieces = text.paragraphs
        guard !pieces.isEmpty else { return }
        errorMessage = nil
        translateRun += 1
        let run = translateRun
        let generation = mediaGeneration
        let historyID = currentHistoryID
        translating = true
        let task = Task { try await translator.translate(pieces) }
        translateTask = task
        let result = await task.result
        guard run == translateRun else { return } // cancelled, or media changed
        translateTask = nil
        translating = false
        guard generation == mediaGeneration else { return }
        switch result {
        case .success(let translations):
            guard let translatedText = text.filled(with: translations) else {
                errorMessage = translationErrorMessage(TranslationFailure.incomplete)
                return
            }
            // Through the property, as a reopened recent is: the editor replaces its text
            // and forgets the typing before it, so undo can't replay it onto the translation.
            transcript = translatedText
            translated = true
            if let historyID, historyID == currentHistoryID {
                if history.update(historyID, text: translatedText) {
                    refreshRecents()
                } else {
                    errorMessage = "Couldn't save your changes to your recent transcripts."
                }
            }
            showToast(translationCompleteToast)
        case .failure(let error):
            if !(error is CancellationError) { errorMessage = translationErrorMessage(error) }
        }
    }

    /// Stops a translation in flight; its result is dropped (close, new media, quit).
    public func cancelTranslation() {
        translateRun += 1
        translateTask?.cancel()
        translateTask = nil
        translating = false
    }
}
