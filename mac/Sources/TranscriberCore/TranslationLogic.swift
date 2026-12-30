import Foundation
import NaturalLanguage

// Translating a finished transcript to English (port of translateTranscript in
// src/renderer.js). Electron sent the text to Google; this app uses Apple's on-device
// Translation framework, which the app target wraps behind `ParagraphTranslating`.

public let translateButtonLabel = "Translate to English"
public let translatingButtonLabel = "Translating…"
public let translationCompleteToast = "Translation complete"

/// Translating afterwards is offered only when the text may not be English: whisper's own
/// Translate toggle is off and the language isn't English (src/renderer.js:697).
public func offersTranslation(settings: Settings) -> Bool {
    !settings.translate && settings.language != "en"
}

/// Translates pieces of text to English, in order, in one session. The result has one
/// translation per piece.
@MainActor
public protocol ParagraphTranslating: AnyObject {
    func translate(_ paragraphs: [String], from source: String?) async throws -> [String]
    func cancel()
}

/// Why a translation failed, in words for people. The app maps the framework's errors here.
/// Electron's copy only covered Google's errors, so these messages are new.
public enum TranslationFailure: Error, LocalizedError, Equatable {
    /// The language pack is missing and wasn't downloaded (the download sheet was declined).
    case notInstalled
    case unsupportedLanguage
    case unidentifiedLanguage
    /// The translator answered with fewer or more pieces than it was given.
    case incomplete

    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            "The language pack for this transcript isn't downloaded. Download it when asked, or in System Settings → General → Language & Region → Translation Languages."
        case .unsupportedLanguage: "This transcript's language can't be translated to English on this Mac."
        case .unidentifiedLanguage: "Couldn't tell which language this transcript is in."
        case .incomplete: "Some paragraphs came back untranslated."
        }
    }
}

/// The banner text for a failed translation: Electron's "Translation failed: <message>".
public func translationErrorMessage(_ error: Error) -> String {
    let message = describe(error, fallback: "")
    return message.isEmpty ? "Translation failed." : "Translation failed: \(message)"
}

nonisolated(unsafe) private let timestampLineRE: Regex<Substring> = /^\s*\[[^\]]*-->[^\]]*\]\s*/

/// A transcript cut into the pieces a translator gets and the layout around them. Paragraphs
/// are split on "\n\n" and joined back with it, so blank and whitespace-only paragraphs stay
/// where they were. Around each piece, its leading and trailing whitespace stays put; in a
/// timestamped paragraph each line is a piece and its "[start --> end]" prefix is kept.
/// Pieces without words ("[BLANK_AUDIO]", "…") are kept as they are, not sent.
public struct TranslatableText: Sendable, Equatable {
    private enum Part: Sendable, Equatable {
        case kept(String)
        case translated(String)
    }

    private let parts: [Part]

    public init(_ transcript: String) {
        var parts: [Part] = []
        for (i, paragraph) in transcript.split(separator: "\n\n", omittingEmptySubsequences: false).enumerated() {
            if i > 0 { parts.append(.kept("\n\n")) }
            let lines = paragraph.split(separator: "\n", omittingEmptySubsequences: false)
            if lines.contains(where: { $0.prefixMatch(of: timestampLineRE) != nil }) {
                for (j, line) in lines.enumerated() {
                    if j > 0 { parts.append(.kept("\n")) }
                    if let m = line.prefixMatch(of: timestampLineRE) {
                        parts.append(.kept(String(m.output)))
                        Self.appendBody(line[m.range.upperBound...], to: &parts)
                    } else {
                        Self.appendBody(line, to: &parts)
                    }
                }
            } else {
                Self.appendBody(paragraph, to: &parts)
            }
        }
        self.parts = parts
    }

    private static func appendBody(_ text: Substring, to parts: inout [Part]) {
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else {
            if !text.isEmpty { parts.append(.kept(String(text))) }
            return
        }
        if first > text.startIndex { parts.append(.kept(String(text[..<first]))) }
        let core = String(text[first...last])
        parts.append(hasSpokenText(core) ? .translated(core) : .kept(core))
        let after = text.index(after: last)
        if after < text.endIndex { parts.append(.kept(String(text[after...]))) }
    }

    /// What goes to the translator, in order.
    public var paragraphs: [String] {
        parts.compactMap { if case .translated(let s) = $0 { s } else { nil } }
    }

    /// The transcript with each piece replaced by its translation, or nil unless there is
    /// exactly one translation per piece.
    public func filled(with translations: [String]) -> String? {
        guard translations.count == paragraphs.count else { return nil }
        var next = translations.makeIterator()
        return parts.map { part in
            switch part {
            case .kept(let s): s
            case .translated: next.next()!
            }
        }.joined()
    }
}

/// The language most of the text is in ("en", "fr", "zh-Hans"…), or nil when it can't be
/// told. Detected once over the whole transcript, so a short opening line in another
/// language doesn't decide it.
public func dominantLanguage(of text: String) -> String? {
    let recognizer = NLLanguageRecognizer()
    recognizer.processString(text)
    guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
    return language.rawValue
}
