import Foundation
import Testing
@testable import TranscriberCore

@Suite struct UpdateCheckTests {
    private static let endpoint = URL(string: "https://api.github.com/repos/iykcir/transcriber/releases/latest")!

    private static func response(_ status: Int) -> URLResponse {
        HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    private static func fake(_ body: String, status: Int = 200) -> Fetch {
        { _ in (Data(body.utf8), response(status)) }
    }

    private struct Offline: Error {}

    @Test func isNewerVersionComparesNumericallyIgnoringVPrefix() {
        #expect(isNewerVersion("v1.10.0", than: "1.9.1"))
        #expect(isNewerVersion("v2.0.0", than: "1.99.99"))
        #expect(isNewerVersion("1.9.2", than: "1.9.1"))
        #expect(!isNewerVersion("v1.9.1", than: "1.9.1"))
        #expect(!isNewerVersion("1.9.0", than: "1.9.1"))
        #expect(!isNewerVersion("1.8.10", than: "1.9.1"))
    }

    @Test func isNewerVersionRejectsMalformedVersions() {
        #expect(!isNewerVersion("nightly", than: "1.9.1"))
        #expect(!isNewerVersion("v1.10", than: "1.9.1"))
        #expect(!isNewerVersion("v1.10.0-beta", than: "1.9.1"))
        #expect(!isNewerVersion("v1.10.0\n", than: "1.9.1"))
        #expect(!isNewerVersion(nil, than: "1.9.1"))
        #expect(!isNewerVersion("v2.0.0", than: "junk"))
    }

    @Test func returnsNewerReleaseWithBuiltPageURL() async {
        let result = await checkForUpdate(
            currentVersion: "1.9.1",
            fetch: Self.fake(#"{"tag_name":"v1.10.0","html_url":"https://evil.example/x"}"#))
        #expect(result == AvailableUpdate(
            version: "1.10.0",
            url: URL(string: "https://github.com/iykcir/transcriber/releases/tag/v1.10.0")!))
    }

    @Test func returnsNilWhenAlreadyCurrent() async {
        #expect(await checkForUpdate(currentVersion: "1.10.0", fetch: Self.fake(#"{"tag_name":"v1.10.0"}"#)) == nil)
    }

    @Test func returnsNilOnHTTPErrorsNetworkErrorsAndBadPayloads() async {
        #expect(await checkForUpdate(currentVersion: "1.9.1", fetch: Self.fake(#"{"message":"rate limited"}"#, status: 403)) == nil)
        #expect(await checkForUpdate(currentVersion: "1.9.1", fetch: { _ in throw Offline() }) == nil)
        #expect(await checkForUpdate(currentVersion: "1.9.1", fetch: Self.fake("{}")) == nil)
        #expect(await checkForUpdate(currentVersion: "1.9.1", fetch: Self.fake("not json")) == nil)
        #expect(await checkForUpdate(currentVersion: "1.9.1", fetch: Self.fake(#"{"tag_name":42}"#)) == nil)
        #expect(await checkForUpdate(currentVersion: "1.9.1", fetch: Self.fake(#"{"tag_name":"v9.9.9/../../evil"}"#)) == nil)
    }

    @Test func returnsNilForNonHTTPResponse() async {
        let fetch: Fetch = { _ in
            (Data(#"{"tag_name":"v9.0.0"}"#.utf8), URLResponse(url: Self.endpoint, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        #expect(await checkForUpdate(currentVersion: "1.9.1", fetch: fetch) == nil)
    }

    @Test func queriesLatestReleaseEndpointWithHeadersAndTimeout() async {
        final class Box: @unchecked Sendable { var request: URLRequest? }
        let box = Box()
        _ = await checkForUpdate(currentVersion: "1.9.1", fetch: { req in
            box.request = req
            return (Data(#"{"tag_name":"v1.9.1"}"#.utf8), Self.response(200))
        })
        let req = box.request
        #expect(req?.url == Self.endpoint)
        #expect(req?.timeoutInterval == 10)
        #expect(req?.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")
        #expect(req?.value(forHTTPHeaderField: "User-Agent") == "transcriber-app")
    }
}
