import Foundation

// AppModel's Translate to English: one run at a time, dropped when the media changes
// (`mediaGeneration`) or the run is cancelled (`translateRun`). Port of translateTranscript
// in src/renderer.js; the translator is Apple's on-device one instead of Google.

extension AppModel {
    /// Translates the transcript paragraph by paragraph from its language (`translationSource`:
    /// the run's, else the text's when sure, else left to the translator), then replaces it and
    /// saves it to the history entry. Summaries are kept. Text known to be English is kept as
    /// it is. Ignored while a translation or summary runs.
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
        // Set before the guess, so a second tap is ignored while it runs.
        translating = true
        // Off the main actor: weighing a long transcript's language takes a while. A close,
        // new media or cancel meanwhile bumps `translateRun`, which drops the result.
        let guess = guessTranslationSource
        let language = transcriptLanguage
        let joined = pieces.joined(separator: "\n")
        let source = await Task.detached { await guess(language, joined) }.value
        guard run == translateRun else { return }
        // Already English: Electron's Google call returned it unchanged, and Apple's
        // translator refuses English to English, so there is nothing to run.
        if source == "en" {
            translating = false
            translateOffered = false
            showToast(translationCompleteToast)
            return
        }
        let task = Task { try await translator.translate(pieces, from: source) }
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
            replaceTranscript(translatedText)
            transcriptLanguage = "en"
            translateOffered = false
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
        if translating { translator?.cancel() }
        translateRun += 1
        translateTask?.cancel()
        translateTask = nil
        translating = false
    }
}
