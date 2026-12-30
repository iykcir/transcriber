import Foundation
import Testing
@testable import TranscriberCore

// Ports the network-path cases of test/summarize.test.js.

private let key = "sk-ant-secret-1234"
private let transcript = "Hello and welcome to the show."
private let validSummary = #"{"overview":"A chat.","topics":[{"title":"Intro","startSec":null}]}"#

private func response(_ status: Int, headers: [String: String] = [:], body: Data = Data()) -> (Data, URLResponse) {
    let r = HTTPURLResponse(url: URL(string: "https://api.anthropic.com/v1/messages")!,
                            statusCode: status, httpVersion: nil, headerFields: headers)!
    return (body, r)
}

private func ok(content: [[String: Any]], stop: String = "end_turn") -> (Data, URLResponse) {
    let body = try! JSONSerialization.data(withJSONObject: ["content": content, "stop_reason": stop])
    return response(200, body: body)
}

private func okText(_ text: String, stop: String = "end_turn") -> (Data, URLResponse) {
    ok(content: [["type": "text", "text": text]], stop: stop)
}

private enum Step: Sendable {
    case reply(Data, URLResponse)
    case fail(any Error)
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [Step]
    private var _requests: [URLRequest] = []
    private var _sleeps: [Duration] = []
    init(_ steps: [Step]) { self.steps = steps }

    var requests: [URLRequest] { lock.withLock { _requests } }
    var sleeps: [Duration] { lock.withLock { _sleeps } }

    func next(_ request: URLRequest) -> Step {
        lock.withLock {
            _requests.append(request)
            return steps.count > 1 ? steps.removeFirst() : steps[0]
        }
    }
    func recordSleep(_ d: Duration) { lock.withLock { _sleeps.append(d) } }

    func summarizer() -> ClaudeSummarizer {
        ClaudeSummarizer(
            fetch: { [self] req in
                switch next(req) {
                case .reply(let d, let r): return (d, r)
                case .fail(let e): throw e
                }
            },
            sleep: { [self] d in recordSleep(d) })
    }
}

private func steps(_ replies: [(Data, URLResponse)]) -> Recorder {
    Recorder(replies.map { .reply($0.0, $0.1) })
}

private func failureMessage(_ r: Recorder, transcript: String = transcript) async -> String? {
    do {
        _ = try await r.summarizer().summarize(transcript, apiKey: key, kind: .overview)
        return nil
    } catch let e as SummaryFailure {
        return e.message
    } catch {
        return "unexpected: \(error)"
    }
}

@Suite struct ClaudeSummarizerTests {
    @Test func sendsTheMessagesRequest() async throws {
        let r = steps([okText(validSummary)])
        let s = try await r.summarizer().summarize(transcript, apiKey: key, kind: .notes)
        #expect(s.overview == "A chat.")
        let req = try #require(r.requests.first)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == key)
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(req.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(req.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(req.timeoutInterval == 600)
        #expect(req.httpBody == summaryRequestBody(transcript, kind: .notes))
    }

    @Test func usesTheLastTextBlockAfterTheLastFallback() async throws {
        let r = steps([ok(content: [
            ["type": "thinking"], ["type": "text", "text": "{partial"],
            ["type": "fallback"], ["type": "text", "text": validSummary],
        ])])
        let s = try await r.summarizer().summarize(transcript, apiKey: key, kind: .overview)
        #expect(s.overview == "A chat.")
        #expect(s.kind == .overview)
    }

    @Test func refusal() async {
        let m = await failureMessage(steps([okText("", stop: "refusal")]))
        #expect(m == "Claude declined to summarize this transcript.")
    }

    @Test func maxTokens() async {
        let m = await failureMessage(steps([okText("{", stop: "max_tokens")]))
        #expect(m == "The summary was cut off. Try again.")
    }

    @Test func unreadableSummaries() async {
        let unreadable = "Claude returned a summary the app couldn't read. Try again."
        #expect(await failureMessage(steps([okText("not json")])) == unreadable)
        #expect(await failureMessage(steps([okText(#"{"overview":"","topics":[]}"#)])) == unreadable)
        #expect(await failureMessage(steps([okText(validSummary, stop: "schema_enforcement_failed")])) == unreadable)
        #expect(await failureMessage(steps([ok(content: [["type": "thinking"]])])) == unreadable)
        #expect(await failureMessage(steps([response(200, body: Data("garbage".utf8))])) == unreadable)
    }

    @Test(arguments: [
        (401, "Your API key was rejected. Check it in Settings."),
        (403, "Your API key was rejected. Check it in Settings."),
        (429, "Hit the API rate limit. Wait a minute and try again."),
        (400, "Claude couldn't summarize this transcript. It may be too long."),
        (413, "Claude couldn't summarize this transcript. It may be too long."),
        (500, "Claude is unavailable right now. Try again in a moment."),
        (529, "Claude is unavailable right now. Try again in a moment."),
        (404, "Summarizing failed. Try again."),
    ])
    func statusMapping(status: Int, message: String) async {
        let m = await failureMessage(steps([response(status, body: Data(key.utf8))]))
        #expect(m == message)
    }

    @Test func urlErrors() async {
        let timeout = Recorder([.fail(URLError(.timedOut))])
        #expect(await failureMessage(timeout) == "Claude took too long to respond. Try again.")
        let offline = Recorder([.fail(URLError(.notConnectedToInternet))])
        #expect(await failureMessage(offline) == "Couldn't connect to Claude. Check your internet connection.")
    }

    @Test func connectionErrorsRetryTwice() async {
        let r = Recorder([.fail(URLError(.networkConnectionLost))])
        #expect(await failureMessage(r) == "Couldn't connect to Claude. Check your internet connection.")
        #expect(r.requests.count == 3)
    }

    @Test func retriesAnOverloadThenSucceeds() async throws {
        let r = steps([response(529), response(529), okText(validSummary)])
        let s = try await r.summarizer().summarize(transcript, apiKey: key, kind: .overview)
        #expect(s.overview == "A chat.")
        #expect(r.requests.count == 3)
        #expect(r.sleeps == [.seconds(0.5), .seconds(1)])
    }

    @Test func givesUpAfterThreeRequests() async {
        let r = steps([response(529)])
        #expect(await failureMessage(r) == "Claude is unavailable right now. Try again in a moment.")
        #expect(r.requests.count == 3)
    }

    @Test func honorsRetryAfter() async throws {
        let r = steps([response(429, headers: ["retry-after": "2"]), okText(validSummary)])
        _ = try await r.summarizer().summarize(transcript, apiKey: key, kind: .overview)
        #expect(r.sleeps == [.seconds(2)])
    }

    @Test(arguments: ["-1", "soon", "61", "nan", "inf", ""])
    func absurdRetryAfterFallsBackToTheDefault(value: String) async throws {
        let r = steps([response(429, headers: ["retry-after": value]), okText(validSummary)])
        _ = try await r.summarizer().summarize(transcript, apiKey: key, kind: .overview)
        #expect(r.sleeps == [.seconds(0.5)])
    }

    @Test func authFailuresAreNotRetried() async {
        for status in [401, 403, 400, 404] {
            let r = steps([response(status)])
            _ = await failureMessage(r)
            #expect(r.requests.count == 1)
        }
    }

    @Test func retriesRequestTimeoutAndConflict() async {
        for status in [408, 409] {
            let r = steps([response(status)])
            #expect(await failureMessage(r) == "Summarizing failed. Try again.")
            #expect(r.requests.count == 3)
        }
    }

    @Test func nothingToSummarizeMakesNoRequest() async {
        for text in ["", "   ", "[00:00:00.000 --> 00:00:02.000]  "] {
            let r = steps([okText(validSummary)])
            #expect(await failureMessage(r, transcript: text) == "Nothing to summarize.")
            #expect(r.requests.isEmpty)
        }
    }

    @Test func cancellingDuringFetchStopsWithoutRetrying() async {
        let started = AsyncStream<Void>.makeStream()
        let counter = Recorder([.reply(response(529).0, response(529).1)])
        let summarizer = ClaudeSummarizer(
            fetch: { req in
                _ = counter.next(req)
                started.continuation.yield()
                // Ignores cancellation and fails retryably, as a real fetch can.
                while !Task.isCancelled { try await Task.sleep(for: .milliseconds(5)) }
                return response(529)
            },
            sleep: { d in counter.recordSleep(d) })
        let task = Task { try await summarizer.summarize(transcript, apiKey: key, kind: .overview) }
        for await _ in started.stream { break }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("expected CancellationError")
        } catch is CancellationError {
        } catch {
            Issue.record("expected CancellationError, got \(error)")
        }
        #expect(counter.requests.count == 1)
        #expect(counter.sleeps.isEmpty)
    }

    @Test func cancelledURLSessionErrorIsACancellation() async {
        let task = Task { () -> Error? in
            let r = Recorder([.fail(URLError(.cancelled))])
            do { _ = try await r.summarizer().summarize(transcript, apiKey: key, kind: .overview); return nil }
            catch { return error }
        }
        #expect(await task.value is CancellationError)
    }

    @Test func noMessageContainsTheKey() async {
        var messages: [String] = []
        for status in [401, 403, 429, 400, 413, 500, 529, 404, 418] {
            let r = steps([response(status, body: Data("echo \(key)".utf8))])
            messages.append(await failureMessage(r) ?? "")
        }
        messages.append(await failureMessage(Recorder([.fail(URLError(.timedOut))])) ?? "")
        messages.append(await failureMessage(steps([okText("bad \(key)")])) ?? "")
        for m in messages {
            #expect(!m.isEmpty && !m.contains(key))
        }
        let e = SummaryFailure(message: "x")
        #expect(!String(describing: e).contains(key) && !String(reflecting: e).contains(key))
    }

    @Test func summaryFailureDescribesItself() {
        #expect(SummaryFailure(message: "boom").errorDescription == "boom")
    }
}
