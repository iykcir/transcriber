import SwiftUI
import Translation
import TranscriberCore

/// Apple's on-device translator behind `ParagraphTranslating`. A `TranslationSession` only
/// exists inside SwiftUI's `.translationTask`, so a request is parked here, the configuration
/// changes to start the task, and the task's session translates the parked pieces in batches.
///
/// The source is the language AppModel detected over the whole transcript, or nil to let the
/// framework detect it; the target is English. When the pack for the source is missing, the
/// system asks to download it; that sheet belongs to the window the modifier is on.
@MainActor
@Observable
final class Translator: ParagraphTranslating {
    private(set) var configuration: TranslationSession.Configuration?

    /// Pieces per `translations(from:)` call: few calls for a long timestamped transcript,
    /// and a cancel still takes effect between batches.
    nonisolated static let batchSize = 50

    private struct Request {
        let id: Int
        let paragraphs: [String]
        let continuation: CheckedContinuation<[String], Error>
    }

    @ObservationIgnored private var pending: Request?
    @ObservationIgnored private var nextID = 0

    func translate(_ paragraphs: [String], from source: String?) async throws -> [String] {
        nextID += 1
        let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Only one request at a time; an older one still parked is given up.
                pending?.continuation.resume(throwing: CancellationError())
                pending = Request(id: id, paragraphs: paragraphs, continuation: continuation)
                var next = TranslationSession.Configuration(
                    source: source.map { Locale.Language(identifier: $0) },
                    target: Locale.Language(identifier: "en"))
                // The same languages as last time: a new version is what starts the task again.
                if let current = configuration, current.source == next.source, current.target == next.target {
                    next = current
                    next.invalidate()
                }
                configuration = next
            }
        } onCancel: {
            Task { @MainActor in self.finish(id, with: .failure(CancellationError())) }
        }
    }

    /// The model's cancel (close, new media, quit): the parked request is given up now, so
    /// the running action sees it gone and stays silent.
    func cancel() {
        guard let request = pending else { return }
        pending = nil
        request.continuation.resume(throwing: CancellationError())
    }

    /// The `.translationTask` action: translates the parked request in this session, in
    /// batches. Built outside the main actor, so the session's work runs off it; it stops
    /// between batches once the request is cancelled or replaced.
    nonisolated static func action(_ translator: Translator) -> (TranslationSession) async -> Void {
        { session in
            guard let (id, paragraphs) = await translator.parked() else { return }
            var out: [String] = []
            out.reserveCapacity(paragraphs.count)
            do {
                for batchStart in stride(from: 0, to: paragraphs.count, by: batchSize) {
                    guard await translator.isParked(id) else { return }
                    try Task.checkCancellation()
                    let batch = paragraphs[batchStart..<min(batchStart + batchSize, paragraphs.count)]
                    let requests = batch.indices.map {
                        TranslationSession.Request(sourceText: paragraphs[$0], clientIdentifier: String($0))
                    }
                    let responses = try await session.translations(from: requests)
                    // Matched by identifier, not position, so order can't shift a piece.
                    let byID = Dictionary(responses.compactMap { r in r.clientIdentifier.map { ($0, r.targetText) } },
                                          uniquingKeysWith: { first, _ in first })
                    for i in batch.indices {
                        guard let text = byID[String(i)] else { throw TranslationFailure.incomplete }
                        out.append(text)
                    }
                }
                await translator.finish(id, with: .success(out))
            } catch is CancellationError {
                // Still parked means the model didn't ask for this: the system ended the
                // session (the download sheet declined). A cancel the model asked for is silent.
                guard await translator.isParked(id) else { return }
                await translator.finish(id, with: .failure(TranslationFailure.notInstalled))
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

    /// The framework's errors in the app's words.
    nonisolated private static func failure(for error: Error) -> Error {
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
