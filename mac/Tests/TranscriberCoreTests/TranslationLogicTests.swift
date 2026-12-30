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

    @Test func dominantLanguageOfTheWholeText() {
        #expect(dominantLanguage(of: "Hello everyone, thank you for coming today. We will talk about the budget for next year.") == "en")
        #expect(dominantLanguage(of: "Bonjour tout le monde, merci d'être venus aujourd'hui. Nous allons parler du budget de l'année prochaine.") == "fr")
        // A short French opening doesn't decide a mostly English text.
        #expect(dominantLanguage(of: "Bonjour !\nThanks everyone for joining the call this morning, let's go through the agenda and the open questions.") == "en")
        #expect(dominantLanguage(of: "") == nil)
        #expect(dominantLanguage(of: "1234 …") == nil)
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
