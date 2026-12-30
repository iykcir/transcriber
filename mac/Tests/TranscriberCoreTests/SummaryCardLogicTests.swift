import Testing
@testable import TranscriberCore

private let ov = Summary(kind: .overview, overview: "O.", topics: [], createdAt: 0)
private let nt = Summary(kind: .notes, overview: "N.", topics: [], createdAt: 0)

private func v(
    hasKey: Bool = true, summaries: Summaries = Summaries(), shown: SummaryKind = .overview,
    running: SummaryKind? = nil, errors: [SummaryKind: String] = [:]
) -> SummaryView {
    summaryView(hasKey: hasKey, summaries: summaries, shown: shown, running: running, errors: errors)
}

private func auto(
    autoSummarize: Bool = true, hasKey: Bool = true, text: String = "Hello.", sameMedia: Bool = true
) -> Bool {
    shouldAutoSummarize(autoSummarize: autoSummarize, hasKey: hasKey, text: text, sameMedia: sameMedia)
}

@Suite struct SummaryCardLogicTests {
    @Test func otherKindFlipsBetweenTheTwoKinds() {
        #expect(otherKind(.overview) == .notes)
        #expect(otherKind(.notes) == .overview)
    }

    @Test func pickerKeysFlipBetweenTheKindsAndHomeEndPickTheEnds() {
        for key in [SummaryPickerKey.left, .right, .up, .down] {
            #expect(summaryKind(afterKey: key, shown: .overview) == .notes)
            #expect(summaryKind(afterKey: key, shown: .notes) == .overview)
        }
        #expect(summaryKind(afterKey: .home, shown: .notes) == .overview)
        #expect(summaryKind(afterKey: .end, shown: .overview) == .notes)
    }

    @Test func cardCopyNamesTheKind() {
        #expect(summaryRunningText(.overview) == "Summarizing…")
        #expect(summaryRunningText(.notes) == "Making notes…")
        #expect(summaryEmptyText(.overview) == "No overview yet")
        #expect(summaryEmptyText(.notes) == "No notes yet")
        #expect(summaryMakeLabel(.overview) == "Make overview")
        #expect(summaryMakeLabel(.notes) == "Make notes")
        #expect(summaryWaitTitle(blockedBy: .notes) == "Wait for the notes to finish")
        #expect(summaryWaitTitle(blockedBy: .overview) == "Wait for the overview to finish")
        #expect(summaryWaitTitle(blockedBy: nil) == "")
        #expect(summaryRegenTitle(blockedBy: nil) == "Summarize again")
        #expect(summaryRegenTitle(blockedBy: .notes) == "Wait for the notes to finish")
    }

    @Test func pickSummaryKindFollowsTheOpenRules() {
        #expect(pickSummaryKind(summaries: Summaries(overview: ov), running: .notes, lastChosen: .overview) == .notes)
        #expect(pickSummaryKind(summaries: Summaries(overview: ov, notes: nt), running: nil, lastChosen: .notes) == .notes)
        #expect(pickSummaryKind(summaries: Summaries(overview: ov), running: nil, lastChosen: .notes) == .overview)
        #expect(pickSummaryKind(summaries: Summaries(), running: nil, lastChosen: .notes) == .notes)
    }

    @Test func summaryViewNothingYetHidesTheCardAndOffersSummarize() {
        #expect(v() == SummaryView(
            card: .hidden, showSummarizeButton: true, summarizeEnabled: true,
            canRegenerate: false, canMake: false, blockedBy: nil, showError: false, errorText: ""))
        #expect(v(hasKey: false).summarizeEnabled == false)
    }

    @Test func summaryViewTheShownKindExists() {
        let r = v(summaries: Summaries(overview: ov))
        #expect(r.card == .summary)
        #expect(r.showSummarizeButton == false)
        #expect(r.canRegenerate == true)
        #expect(v(hasKey: false, summaries: Summaries(overview: ov)).card == .summary)
        #expect(v(hasKey: false, summaries: Summaries(overview: ov)).canRegenerate == false)
    }

    @Test func summaryViewTheShownKindIsMissingOffersMakeOnlyWithAKey() {
        let r = v(summaries: Summaries(overview: ov), shown: .notes)
        #expect(r.card == .empty)
        #expect(r.canMake == true)
        #expect(v(hasKey: false, summaries: Summaries(overview: ov), shown: .notes).canMake == false)
    }

    @Test func summaryViewRunningShowsOnItsOwnViewAndBlocksTheOther() {
        #expect(v(shown: .notes, running: .notes).card == .running)
        let other = v(summaries: Summaries(overview: ov), shown: .overview, running: .notes)
        #expect(other.card == .summary)
        #expect(other.blockedBy == .notes)
        #expect(v(shown: .overview, running: .notes).card == .empty)
        #expect(v(shown: .notes, running: .notes).blockedBy == nil)
    }

    @Test func summaryViewRemovingTheKeyWhileRunningLeavesNothingBlockedOrMakeable() {
        let r = summaryView(hasKey: false, summaries: Summaries(overview: ov), shown: .notes, running: .notes, errors: [:])
        #expect(r.card == .empty)
        #expect(r.blockedBy == nil)
        #expect(r.canMake == false)
    }

    @Test func summaryViewAnErrorShowsOnTheFailedKindOnlyWithItsOwnMessage() {
        let errors: [SummaryKind: String] = [.notes: "Rate limited."]
        #expect(v(shown: .notes, errors: errors).card == .error)
        #expect(v(shown: .notes, errors: errors).showError == true)
        #expect(v(shown: .notes, errors: errors).errorText == "Rate limited.")
        #expect(v(summaries: Summaries(notes: nt), shown: .notes, errors: errors).showError == true)
        #expect(v(summaries: Summaries(overview: ov), shown: .overview, errors: errors).showError == false)
        #expect(v(summaries: Summaries(overview: ov), shown: .overview, errors: errors).errorText == "")
    }

    @Test func summaryViewOneKindFailingKeepsItsMessageWhileTheOtherKindIsMade() {
        let r = v(shown: .overview, running: .notes, errors: [.overview: "Rate limited."])
        #expect(r.card == .error)
        #expect(r.showError == true)
        #expect(r.errorText == "Rate limited.")
        #expect(r.blockedBy == .notes)
    }

    @Test func summaryViewAStaleErrorWithoutAKeyFallsBackToTheSummarizeButton() {
        let r = summaryView(hasKey: false, summaries: Summaries(), shown: .overview, running: nil, errors: [.overview: "Failed."])
        #expect(r.card == .hidden)
        #expect(r.showError == false)
    }

    @Test func exportSummaryPrefersTheShownKindThenTheOtherThenNull() {
        #expect(exportSummary(Summaries(overview: ov, notes: nt), shown: .notes) == nt)
        #expect(exportSummary(Summaries(overview: ov), shown: .notes) == ov)
        #expect(exportSummary(Summaries(), shown: .overview) == nil)
    }

    @Test func shouldAutoSummarizeRunsWhenOnKeyedWithTextOnTheSameMedia() {
        #expect(auto() == true)
    }

    @Test func shouldAutoSummarizeSkipsASilentOrBlankTranscript() {
        #expect(auto(text: "") == false)
        #expect(auto(text: "  \n ") == false)
    }

    @Test func shouldAutoSummarizeSkipsWhenTheMediaChangedMeanwhile() {
        #expect(auto(sameMedia: false) == false)
    }

    @Test func shouldAutoSummarizeSkipsWhenOffOrWithoutAKey() {
        #expect(auto(autoSummarize: false) == false)
        #expect(auto(hasKey: false) == false)
    }

    @Test func shouldAutoSummarizeSkipsATranscriptThatIsOnlySilenceMarkers() {
        #expect(auto(text: "[00:00:00.000 --> 00:00:10.000]   [BLANK_AUDIO]") == false)
    }
}
