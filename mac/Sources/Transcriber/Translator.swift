import SwiftUI
import Translation
import TranscriberCore

/// Apple's on-device translator behind `ParagraphTranslating`. A `TranslationSession` only
/// exists inside SwiftUI's `.translationTask`, so a request is parked here, the configuration
/// changes to start the task, and the task's session translates the parked pieces one by one.
///
/// The source language is detected (nil) and the target is English. When the pack for the
/// detected language is missing, the system asks to download it; that sheet belongs to the
/// window the modifier is on.
@MainActor
@Observable
final class Translator: ParagraphTranslating {
    private(set) var configuration: TranslationSession.Configuration?

    private struct Request {
        let id: Int
        let paragraphs: [String]
        let continuation: CheckedContinuation<[String], Error>
    }

    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var nextID = 0

    func translate(_ paragraphs: [String]) async throws -> [String] {
        nextID += 1
        let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Only one request at a time; an older one still parked is given up.
                pending?.continuation.resume(throwing: CancellationError())
                pending = Request(id: id, paragraphs: paragraphs, continuation: continuation)
                if configuration == nil {
                    configuration = .init(source: nil, target: Locale.Language(identifier: "en"))
                } else {
                    configuration?.invalidate()
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(id, with: .failure(CancellationError())) }
        }
    }

    /// The `.translationTask` action: translates the parked request in this session, one
    /// piece at a time, so a long transcript never waits on one huge request. Built outside
    /// the main actor, so the session's work runs off it; it stops between pieces once the
    /// request is cancelled or replaced.
    nonisolated static func action(_ translator: Translator) -> (TranslationSession) async -> Void {
        { session in
            guard let (id, paragraphs) = await translator.parked() else { return }
            var out: [String] = []
            out.reserveCapacity(paragraphs.count)
            do {
                for paragraph in paragraphs {
                    guard await translator.isParked(id) else { return }
                    try Task.checkCancellation()
                    out.append(try await session.translate(paragraph).targetText)
                }
                await translator.finish(id, with: .success(out))
            } catch {
                await translator.finish(id, with: .failure(failure(for: error)))
            }
        }
    }

    private func parked() -> (Int, [String])? {
        pending.map { ($0.id, $0.paragraphs) }
    }

    private func isParked(_ id: Int) -> Bool {
        pending?.id == id
    }

    private func finish(_ id: Int, with result: Result<[String], Error>) {
        guard let request = pending, request.id == id else { return }
        pending = nil
        request.continuation.resume(with: result)
    }

    /// The framework's errors in the app's words. A session cancelled by the system (the
    /// download sheet declined, the window closed) is reported as the pack not being there,
    /// so the user sees why nothing happened.
    nonisolated private static func failure(for error: Error) -> Error {
        if error is CancellationError { return TranslationFailure.notInstalled }
        if #available(macOS 26.0, *) {
            if case TranslationError.notInstalled = error { return TranslationFailure.notInstalled }
            if case TranslationError.alreadyCancelled = error { return TranslationFailure.notInstalled }
        }
        switch error {
        case TranslationError.unsupportedSourceLanguage, TranslationError.unsupportedTargetLanguage,
             TranslationError.unsupportedLanguagePairing:
            return TranslationFailure.unsupportedLanguage
        case TranslationError.unableToIdentifyLanguage:
            return TranslationFailure.unidentifiedLanguage
        default:
            return error
        }
    }
}

extension View {
    /// Hosts the translator's session on this view.
    func translator(_ translator: Translator) -> some View {
        translationTask(translator.configuration, action: Translator.action(translator))
    }
}
