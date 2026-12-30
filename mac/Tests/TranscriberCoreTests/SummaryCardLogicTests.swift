import Testing
@testable import TranscriberCore

private func sum(_ kind: SummaryKind) -> Summary {
    Summary(kind: kind, overview: "O.", topics: [], createdAt: 0)
}

private func view(
    hasKey: Bool = true, summaries: Summaries = Summaries(), shown: SummaryKind = .overview,
    running: SummaryKind? = nil, errors: [SummaryKind: String] = [:]
) -> SummaryView {
    summaryView(hasKey: hasKey, summaries: summaries, shown: shown, running: running, errors: errors)
}

@Suite struct SummaryCardLogicTests {
    @Test func otherKindSwaps() {
        #expect(otherKind(.overview) == .notes)
        #expect(otherKind(.notes) == .overview)
    }

    @Test func pickKindPrefersRunning() {
        #expect(pickSummaryKind(summaries: Summaries(overview: sum(.overview)), running: .notes, lastChosen: .overview) == .notes)
    }

    @Test func pickKindUsesLastChosenIfPresent() {
        let both = Summaries(overview: sum(.overview), notes: sum(.notes))
        #expect(pickSummaryKind(summaries: both, running: nil, lastChosen: .notes) == .notes)
        #expect(pickSummaryKind(summaries: both, running: nil, lastChosen: .overview) == .overview)
    }

    @Test func pickKindFallsBackToTheKindItHas() {
        #expect(pickSummaryKind(summaries: Summaries(overview: sum(.overview)), running: nil, lastChosen: .notes) == .overview)
        #expect(pickSummaryKind(summaries: Summaries(notes: sum(.notes)), running: nil, lastChosen: .overview) == .notes)
    }

    @Test func pickKindKeepsLastChosenWhenNothingSaved() {
        #expect(pickSummaryKind(summaries: Summaries(), running: nil, lastChosen: .notes) == .notes)
    }

    @Test func nothingYetShowsSummarizeButton() {
        let v = view()
        #expect(v.card == .hidden)
        #expect(v.showSummarizeButton)
        #expect(v.summarizeEnabled)
        #expect(!v.canRegenerate && !v.canMake && !v.showError)
        #expect(v.blockedBy == nil)
        #expect(v.errorText == "")
    }

    @Test func withoutKeyButtonIsDisabled() {
        let v = view(hasKey: false)
        #expect(v.card == .hidden)
        #expect(v.showSummarizeButton)
        #expect(!v.summarizeEnabled)
    }

    @Test func savedSummaryShowsWithoutKeyReadOnly() {
        let v = view(hasKey: false, summaries: Summaries(overview: sum(.overview)))
        #expect(v.card == .summary)
        #expect(!v.showSummarizeButton)
        #expect(!v.canRegenerate)
    }

    @Test func savedSummaryCanRegenerateWithKey() {
        let v = view(summaries: Summaries(overview: sum(.overview)))
        #expect(v.card == .summary)
        #expect(v.canRegenerate)
        #expect(!v.canMake)
    }

    @Test func runningShowsRunningOnShownKind() {
        let v = view(running: .overview)
        #expect(v.card == .running)
        #expect(!v.showSummarizeButton)
        #expect(v.blockedBy == nil)
    }

    @Test func runningIgnoredWithoutKey() {
        #expect(view(hasKey: false, running: .overview).card == .hidden)
    }

    @Test func otherKindRunningBlocksThisView() {
        let v = view(summaries: Summaries(overview: sum(.overview)), shown: .overview, running: .notes)
        #expect(v.card == .summary)
        #expect(v.blockedBy == .notes)
    }

    @Test func otherKindMissingShowsEmptyWithMake() {
        let v = view(summaries: Summaries(overview: sum(.overview)), shown: .notes)
        #expect(v.card == .empty)
        #expect(v.canMake)
        #expect(!v.canRegenerate)
    }

    @Test func emptyCannotMakeWithoutKey() {
        let v = view(hasKey: false, summaries: Summaries(overview: sum(.overview)), shown: .notes)
        #expect(v.card == .empty)
        #expect(!v.canMake)
    }

    @Test func failureWithNothingSavedShowsError() {
        let v = view(errors: [.overview: "Boom"])
        #expect(v.card == .error)
        #expect(!v.showSummarizeButton)
        #expect(v.showError)
        #expect(v.errorText == "Boom")
    }

    @Test func failedRemakeKeepsPreviousSummaryWithErrorLine() {
        let v = view(summaries: Summaries(overview: sum(.overview)), errors: [.overview: "Boom"])
        #expect(v.card == .summary)
        #expect(v.showError)
        #expect(v.errorText == "Boom")
    }

    @Test func errorsAreKeptPerKind() {
        let v = view(summaries: Summaries(overview: sum(.overview)), shown: .overview, running: .notes, errors: [.overview: "Old"])
        #expect(v.showError)
        #expect(v.errorText == "Old")
        let w = view(summaries: Summaries(overview: sum(.overview)), shown: .notes, errors: [.overview: "Old"])
        #expect(w.card == .empty)
        #expect(!w.showError)
        #expect(w.errorText == "")
    }

    @Test func errorIgnoredWithoutKey() {
        let v = view(hasKey: false, errors: [.overview: "Boom"])
        #expect(v.card == .hidden)
        #expect(!v.showError)
    }

    @Test func exportPrefersShownThenOther() {
        let o = sum(.overview), n = sum(.notes)
        #expect(exportSummary(Summaries(overview: o, notes: n), shown: .notes) == n)
        #expect(exportSummary(Summaries(overview: o), shown: .notes) == o)
        #expect(exportSummary(Summaries(notes: n), shown: .overview) == n)
        #expect(exportSummary(Summaries(), shown: .overview) == nil)
    }

    @Test func autoSummarizeRunsWhenAllConditionsHold() {
        #expect(shouldAutoSummarize(autoSummarize: true, hasKey: true, text: "Hello.", sameMedia: true))
    }

    @Test func autoSummarizeSkips() {
        #expect(!shouldAutoSummarize(autoSummarize: true, hasKey: true, text: "", sameMedia: true))
        #expect(!shouldAutoSummarize(autoSummarize: true, hasKey: true, text: "  \n ", sameMedia: true))
        #expect(!shouldAutoSummarize(autoSummarize: true, hasKey: true, text: "[00:00:00.000 --> 00:00:10.000]   [BLANK_AUDIO]", sameMedia: true))
        #expect(!shouldAutoSummarize(autoSummarize: true, hasKey: true, text: "Hello.", sameMedia: false))
        #expect(!shouldAutoSummarize(autoSummarize: false, hasKey: true, text: "Hello.", sameMedia: true))
        #expect(!shouldAutoSummarize(autoSummarize: true, hasKey: false, text: "Hello.", sameMedia: true))
    }
}
