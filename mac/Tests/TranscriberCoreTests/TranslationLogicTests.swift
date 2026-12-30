import Foundation
import Testing
@testable import TranscriberCore

@Suite struct TranslationLogicTests {
    /// Stands in for a translator: wraps each piece so the reassembly is visible.
    private func fill(_ t: TranslatableText) -> String? {
        t.filled(with: t.paragraphs.map { "<\($0)>" })
    }

    @Test func offeredOnlyWhenTheOutputMayNotBeEnglish() {
        var s = Settings()
        #expect(offersTranslation(settings: s)) // auto
        s.language = "fr"
        #expect(offersTranslation(settings: s))
        s.translate = true
        #expect(!offersTranslation(settings: s))
        s.translate = false
        s.language = "en"
        #expect(!offersTranslation(settings: s))
    }

    @Test func labelsAndToastAreElectrons() {
        #expect(translateButtonLabel == "Translate to English")
        #expect(translatingButtonLabel == "Translating…")
        #expect(translationCompleteToast == "Translation complete")
    }

    @Test func paragraphsSplitOnBlankLinesAndJoinBack() {
        let t = TranslatableText("Bonjour tout le monde.\n\nÇa va ?")
        #expect(t.paragraphs == ["Bonjour tout le monde.", "Ça va ?"])
        #expect(fill(t) == "<Bonjour tout le monde.>\n\n<Ça va ?>")
    }

    @Test func emptyAndWhitespaceOnlyParagraphsAreKept() {
        let text = "\n\nUn\n\n\n\n   \n\nDeux\n\n"
        let t = TranslatableText(text)
        #expect(t.paragraphs == ["Un", "Deux"])
        #expect(fill(t) == "\n\n<Un>\n\n\n\n   \n\n<Deux>\n\n")
    }

    @Test func surroundingWhitespaceStaysOutOfTheRequest() {
        let t = TranslatableText("  Un\tdeux \n")
        #expect(t.paragraphs == ["Un\tdeux"])
        #expect(fill(t) == "  <Un\tdeux> \n")
    }

    @Test func timestampsAreKeptAndEachLineTranslated() {
        let text = "[00:00:00.000 --> 00:00:02.500]   Bonjour.\n[00:00:02.500 --> 00:00:04.000]  Salut\n\n[00:00:09.000 --> 00:00:10.000]  [Musique]"
        let t = TranslatableText(text)
        #expect(t.paragraphs == ["Bonjour.", "Salut"])
        #expect(fill(t) == "[00:00:00.000 --> 00:00:02.500]   <Bonjour.>\n[00:00:02.500 --> 00:00:04.000]  <Salut>\n\n[00:00:09.000 --> 00:00:10.000]  [Musique]")
    }

    @Test func piecesWithoutWordsAreNotSent() {
        let t = TranslatableText("[BLANK_AUDIO]\n\n…\n\nOui")
        #expect(t.paragraphs == ["Oui"])
        #expect(fill(t) == "[BLANK_AUDIO]\n\n…\n\n<Oui>")
    }

    @Test func untouchedWhenTranslatedAsIs() {
        let text = "\n  Un  \n\n[00:00:00.000 --> 00:00:01.000]  Deux\n\n\n"
        let t = TranslatableText(text)
        #expect(t.filled(with: t.paragraphs) == text)
    }

    @Test func aMissingOrExtraTranslationIsRefused() {
        let t = TranslatableText("Un\n\nDeux")
        #expect(t.filled(with: ["One"]) == nil)
        #expect(t.filled(with: ["One", "Two", "Three"]) == nil)
    }

    // MARK: Source language

    private let frenchParagraph = "Bonjour tout le monde, merci d'être venus aujourd'hui. Nous allons parler du budget de l'année prochaine."
    private let englishParagraph = "Hello everyone, thank you for coming today. We will talk about the budget for next year."
    /// Mostly English, with one French passage: no language reaches 0.8 of the text.
    private let mixedText = "Thanks everyone for joining the call this morning. Let's go through the agenda for today. First, the budget numbers came in yesterday and they look good.\n\nAlors, comme je disais la semaine dernière, nous avons beaucoup de travail à faire avant la fin du mois.\n\nGreat, thank you, let's move on to the next item on the list."

    @Test func shortTextHasNoConfidentLanguage() {
        #expect(confidentLanguage(of: "OK") == nil) // NLLanguageRecognizer says "pl"
        #expect(confidentLanguage(of: "OK. Yes. Right. Sure.") == nil)
        #expect(confidentLanguage(of: "") == nil)
        #expect(confidentLanguage(of: "1234 …") == nil)
    }

    @Test func longTextHasItsLanguage() {
        #expect(confidentLanguage(of: frenchParagraph) == "fr")
        #expect(confidentLanguage(of: englishParagraph) == "en")
        #expect(confidentLanguage(of: "大家好，欢迎今天来参加会议。我们将讨论明年的预算。") == "zh-Hans")
        // A short French opening doesn't make a mostly English text unsure.
        #expect(confidentLanguage(of: "Bonjour !\nThanks everyone for joining the call this morning, let's go through the agenda and the open questions.") == "en")
    }

    /// The recognizer alone reads only the start of a long text: this one opens in English, so
    /// it's sure it's English. Weighed over the whole text, it isn't.
    @Test func aForeignPassageInMostlyEnglishTextIsNotConfident() {
        #expect(confidentLanguage(of: mixedText) == nil)
        #expect(translationSource(runLanguage: nil, text: mixedText) == nil)
    }

    /// Chatty speech is mostly very short sentences, which the recognizer alone spreads over
    /// other languages; read in chunks of 120+ letters it is plainly English (or French).
    @Test func conversationalTextOfShortSentencesHasItsLanguage() {
        let chat = "Yeah. OK. Right. So, um, I think we should go. Sure. Totally. Mm-hmm. No, that's fine. Cool. Thanks. Yep. Got it. Okay, bye."
        let meeting = "Yeah. So the thing is, we have the numbers. Okay. Right. Um, can you share your screen? Sure. Yep, I see it. Great. So Q3 was up. Nice. Mm. And the churn? Lower. Good. Okay, next."
        let frenchChat = "Oui. D'accord. Bon. Alors, on y va. Merci. C'est ça. Voilà. Non, non. Très bien. À demain."
        #expect(confidentLanguage(of: chat) == "en")
        #expect(confidentLanguage(of: meeting) == "en")
        #expect(confidentLanguage(of: frenchChat) == "fr")
        #expect(translationSource(runLanguage: nil, text: meeting) == "en")
    }

    private let traditionalChinese = "大家好，歡迎今天來參加會議。我們將討論明年的預算和這個專案的進度。"
    private let simplifiedChinese = "大家好，欢迎今天来参加会议。我们将讨论明年的预算和这个项目的进度。"

    /// whisper says only "zh": the script comes from the text, or is left to the translator.
    @Test func whispersChineseGetsItsScriptFromTheText() {
        #expect(translationSource(runLanguage: "zh", text: traditionalChinese) == "zh-Hant")
        #expect(translationSource(runLanguage: "zh", text: simplifiedChinese) == "zh-Hans")
        #expect(translationSource(runLanguage: "zh", text: "OK") == nil)
        #expect(translationSource(runLanguage: "zh", text: englishParagraph) == nil)
    }

    @Test func theRunsLanguageWinsOverTheText() {
        #expect(translationSource(runLanguage: "de", text: frenchParagraph) == "de")
        #expect(translationSource(runLanguage: "fr", text: "OK") == "fr")
        #expect(translationSource(runLanguage: nil, text: frenchParagraph) == "fr")
        #expect(translationSource(runLanguage: nil, text: "OK") == nil)
    }

    @Test func runLanguagePrefersWhisperThenTheChosenLanguage() {
        var s = Settings()
        s.language = "auto"
        #expect(runLanguage(detected: "fr", settings: s) == "fr")
        #expect(runLanguage(detected: nil, settings: s) == nil)
        s.language = ""
        #expect(runLanguage(detected: nil, settings: s) == nil)
        s.language = "de"
        #expect(runLanguage(detected: nil, settings: s) == "de")
        #expect(runLanguage(detected: "fr", settings: s) == "fr")
        // whisper translated it: the text is English whatever was spoken.
        s.translate = true
        #expect(runLanguage(detected: "fr", settings: s) == "en")
    }

    @Test func errorCopy() {
        #expect(translationErrorMessage(TranslationFailure.notInstalled) ==
            "Translation failed: The language pack for this transcript isn't downloaded. Download it when asked, or in System Settings → General → Language & Region → Translation Languages.")
        #expect(translationErrorMessage(TranslationFailure.unsupportedLanguage) ==
            "Translation failed: This transcript's language can't be translated to English on this Mac.")
        #expect(translationErrorMessage(TranslationFailure.unidentifiedLanguage) ==
            "Translation failed: Couldn't tell which language this transcript is in.")
        #expect(translationErrorMessage(TranslationFailure.incomplete) ==
            "Translation failed: Some paragraphs came back untranslated.")
        struct Opaque: Error {}
        #expect(translationErrorMessage(Opaque()) == "Translation failed.")
    }
}
