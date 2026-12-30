import Foundation

public protocol Summarizing: Sendable {
    func summarize(_ transcript: String, apiKey: String, kind: SummaryKind) async throws -> Summary
}

/// One line for the summary card. Never holds the key or a response body.
public struct SummaryFailure: LocalizedError, Equatable {
    public let message: String
    public var errorDescription: String? { message }
}

private let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
private let apiVersion = "2026-10-21"
private let maxRetries = 2

/// Raw HTTP to the Messages API, with the retries the JS SDK used to do.
public struct ClaudeSummarizer: Summarizing {
    private let fetch: Fetch
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(fetch: @escaping Fetch = defaultFetch,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.fetch = fetch
        self.sleep = sleep
    }

    public func summarize(_ transcript: String, apiKey: String, kind: SummaryKind) async throws -> Summary {
        guard hasSpokenText(transcript) else { throw SummaryFailure(message: "Nothing to summarize.") }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 600
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(summaryBeta, forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = summaryRequestBody(transcript, kind: kind)

        var attempt = 0
        while true {
            try Task.checkCancellation()
            var failure: SummaryFailure
            var retryAfter: Duration?
            do {
                let (data, response) = try await fetch(request)
                try Task.checkCancellation()
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if (200..<300).contains(http.statusCode) { return try parseReply(data, kind: kind) }
                failure = statusFailure(http.statusCode)
                guard isRetryable(status: http.statusCode) else { throw failure }
                retryAfter = retryAfterDelay(http.value(forHTTPHeaderField: "retry-after"))
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                failure = SummaryFailure(message: error.code == .timedOut
                    ? "Claude took too long to respond. Try again."
                    : "Couldn't connect to Claude. Check your internet connection.")
            } catch {
                // CancellationError, a final SummaryFailure, or anything unexpected.
                if error is CancellationError || error is SummaryFailure { throw error }
                throw SummaryFailure(message: "Summarizing failed. Try again.")
            }
            guard attempt < maxRetries else { throw failure }
            try Task.checkCancellation()
            try await sleep(retryAfter ?? .seconds(attempt == 0 ? 0.5 : 1))
            attempt += 1
        }
    }
}

private func isRetryable(status: Int) -> Bool {
    status == 408 || status == 409 || status == 429 || status >= 500
}

private func statusFailure(_ status: Int) -> SummaryFailure {
    let message = switch status {
    case 401, 403: "Your API key was rejected. Check it in Settings."
    case 429: "Hit the API rate limit. Wait a minute and try again."
    case 400, 413: "Claude couldn't summarize this transcript. It may be too long."
    case 500...: "Claude is unavailable right now. Try again in a moment."
    default: "Summarizing failed. Try again."
    }
    return SummaryFailure(message: message)
}

/// A `retry-after` in seconds from 0 to 60; anything else uses the default backoff.
private func retryAfterDelay(_ header: String?) -> Duration? {
    guard let header, let seconds = Double(header.trimmingCharacters(in: .whitespaces)),
          seconds.isFinite, (0...60).contains(seconds) else { return nil }
    return .seconds(seconds)
}

private let unreadable = SummaryFailure(message: "Claude returned a summary the app couldn't read. Try again.")

private func parseReply(_ data: Data, kind: SummaryKind) throws -> Summary {
    guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unreadable }
    switch reply["stop_reason"] as? String {
    case "refusal": throw SummaryFailure(message: "Claude declined to summarize this transcript.")
    case "max_tokens": throw SummaryFailure(message: "The summary was cut off. Try again.")
    case "schema_enforcement_failed": throw unreadable
    default: break
    }
    let content = reply["content"] as? [[String: Any]] ?? []
    guard let text = summaryReplyText(content),
          let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
          let summary = try? normalizeSummary(json, kind: kind, now: { Int64(Date().timeIntervalSince1970 * 1000) })
    else { throw unreadable }
    return summary
}
