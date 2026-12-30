import Foundation

// AppModel's summary actions: Overview / Notes, one run at a time, dropped when the
// media changes (`mediaGeneration`) or the run is superseded (`summaryRun`).
// Port of runSummary / cancelSummary / clearSummary / chooseKind in src/renderer.js.

extension AppModel {
    public func summarize(_ kind: SummaryKind) async {
        guard hasAPIKey, summaryRunning == nil, !translating else { return }
        summaryShown = kind // show the run, without changing the remembered choice
        summaryErrors[kind] = nil
        guard let key = keyStore.get() else {
            summaryErrors[kind] = "Add your Anthropic API key in Settings."
            return
        }
        summaryRun += 1
        let run = summaryRun
        let generation = mediaGeneration
        let historyID = currentHistoryID
        summaryRunning = kind
        let text = transcript
        let summarizer = self.summarizer
        let task = Task { try await summarizer.summarize(text, apiKey: key, kind: kind) }
        summaryTask = task
        let result = await task.result
        guard run == summaryRun, generation == mediaGeneration else { return }
        summaryTask = nil
        summaryRunning = nil
        switch result {
        case .success(let summary):
            summaries[kind] = summary
            if let historyID, historyID == currentHistoryID,
               !history.updateSummary(historyID, kind: kind, summary: summary) {
                errorMessage = "Couldn't save the summary to your recent transcripts."
            }
        case .failure(let error):
            if !(error is CancellationError) {
                summaryErrors[kind] = describe(error, fallback: "Summarizing failed.")
            }
        }
    }

    public func cancelSummary() {
        summaryRun += 1
        summaryTask?.cancel()
        summaryTask = nil
        summaryRunning = nil
    }

    /// A pick on the Overview / Notes switch. Never starts a request.
    public func chooseSummaryKind(_ k: SummaryKind) {
        summaryShown = k
        lastChosenKind = k
        defaults.set(k.rawValue, forKey: summaryKindKey)
    }

    public func toggleSummaryCollapsed() {
        summaryCollapsed.toggle()
        defaults.set(summaryCollapsed, forKey: summaryCollapsedKey)
    }

    /// Returns an error message for Settings, or nil when the key was saved.
    public func saveAPIKey(_ key: String) -> String? {
        do {
            try keyStore.save(key)
            hasAPIKey = true
            return nil
        } catch {
            return describe(error, fallback: APIKeyError.unavailable.errorDescription ?? "")
        }
    }

    /// Also stops a summary in flight. Saved summaries stay; `autoSummarize` is left as it was.
    public func removeAPIKey() {
        if summaryRunning != nil { cancelSummary() }
        do {
            try keyStore.remove()
        } catch {
            errorMessage = describe(error, fallback: APIKeyError.unavailable.errorDescription ?? "")
        }
        hasAPIKey = keyStore.get() != nil
    }

    /// Forgets the summaries on screen (new media, closed file) and stops any request.
    func clearSummary() {
        summaryTask?.cancel()
        summaryTask = nil
        summaryRun += 1
        summaries = Summaries()
        summaryRunning = nil
        summaryErrors = [:]
        summaryShown = lastChosenKind
    }
}
