import Foundation
import Testing
@testable import TranscriberCore

private func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("md-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}

private final class Percents: @unchecked Sendable {
    private let lock = NSLock()
    private var v: [Int] = []
    var values: [Int] { lock.withLock { v } }
    func add(_ x: Int) { lock.withLock { v.append(x) } }
}

private func fakeDownload(_ counter: Counter, bytes: String = "model") -> Download {
    { _, progress in
        counter.bump()
        progress(50); progress(100)
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try Data(bytes.utf8).write(to: f)
        return f
    }
}

@Suite(.serialized) struct ModelDownloaderTests {
    @Test func existingFileSkipsDownload() async throws {
        let dir = tempDir()
        let file = dir.appendingPathComponent("ggml-base.bin")
        try Data("x".utf8).write(to: file)
        let calls = Counter()
        let d = ModelDownloader(modelsDir: dir, download: fakeDownload(calls))
        #expect(d.isDownloaded(.base))
        let url = try await d.ensure(.base) { _ in }
        #expect(url.path == file.path)
        #expect(calls.value == 0)
    }

    @Test func successLeavesOnlyFinalFileAndReportsProgress() async throws {
        let dir = tempDir()
        let calls = Counter(), pct = Percents()
        let d = ModelDownloader(modelsDir: dir, download: fakeDownload(calls))
        let url = try await d.ensure(.base) { pct.add($0) }
        #expect(try String(contentsOf: url, encoding: .utf8) == "model")
        #expect(!FileManager.default.fileExists(atPath: url.path + ".download"))
        #expect(pct.values.contains(100))
        #expect(d.isDownloaded(.base))
    }

    @Test func requestsModelUnderBaseURL() async throws {
        let dir = tempDir()
        final class Box: @unchecked Sendable { var url: URL? }
        let box = Box()
        let d = ModelDownloader(modelsDir: dir, baseURL: URL(string: "https://example.test/m")!) { url, _ in
            box.url = url
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
            try Data("m".utf8).write(to: f)
            return f
        }
        _ = try await d.ensure(.base) { _ in }
        #expect(box.url?.absoluteString == "https://example.test/m/ggml-base.bin")
    }

    @Test func failureLeavesNoFiles() async throws {
        let dir = tempDir()
        struct Boom: Error {}
        let d = ModelDownloader(modelsDir: dir) { _, _ in throw Boom() }
        await #expect(throws: Boom.self) { try await d.ensure(.base) { _ in } }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("ggml-base.bin").path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("ggml-base.bin.download").path))
    }

    @Test func staleDownloadFileIsNotTheModel() async throws {
        let dir = tempDir()
        try Data("partial".utf8).write(to: dir.appendingPathComponent("ggml-base.bin.download"))
        let calls = Counter()
        let d = ModelDownloader(modelsDir: dir, download: fakeDownload(calls))
        #expect(!d.isDownloaded(.base))
        let url = try await d.ensure(.base) { _ in }
        #expect(calls.value == 1)
        #expect(try String(contentsOf: url, encoding: .utf8) == "model")
        #expect(!FileManager.default.fileExists(atPath: url.path + ".download"))
    }

    @Test func cancellationRemovesPartialAndRethrows() async throws {
        let dir = tempDir()
        let partial = dir.appendingPathComponent("ggml-base.bin.download")
        let d = ModelDownloader(modelsDir: dir) { _, _ in
            try await Task.sleep(for: .seconds(30))
            throw URLError(.unknown)
        }
        let task = Task { try await d.ensure(.base) { _ in } }
        try await Task.sleep(for: .milliseconds(100))
        try Data("partial".utf8).write(to: partial)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: partial.path))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("ggml-base.bin").path))
    }

    @Test func nonSuccessStatusIsRejected() throws {
        let url = URL(string: "https://example.test/x")!
        func resp(_ code: Int) -> URLResponse {
            HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        }
        try validateDownloadResponse(resp(200))
        try validateDownloadResponse(resp(206))
        #expect(throws: DownloadError(status: 404)) { try validateDownloadResponse(resp(404)) }
        #expect(throws: DownloadError(status: 500)) { try validateDownloadResponse(resp(500)) }
        #expect(throws: URLError.self) { try validateDownloadResponse(URLResponse()) }
    }

    @Test func realDownloadReportsMonotonicProgressToHundred() async throws {
        let body = Data(repeating: 7, count: 4 * 1024 * 1024)
        StubProtocol.setBody(body, status: 200)
        let pct = Percents()
        let file = try await downloadWithSession(URL(string: "https://stub.test/m.bin")!,
                                                 progress: { pct.add($0) }, configuration: StubProtocol.configuration())
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try Data(contentsOf: file) == body)
        let v = pct.values
        #expect(!v.isEmpty)
        #expect(v == v.sorted())
        #expect(Set(v).count == v.count)
        #expect(v.last == 100)
    }

    @Test func realDownloadRejectsErrorStatus() async throws {
        StubProtocol.setBody(Data("not found".utf8), status: 404)
        await #expect(throws: DownloadError(status: 404)) {
            _ = try await downloadWithSession(URL(string: "https://stub.test/m.bin")!,
                                              progress: { _ in }, configuration: StubProtocol.configuration())
        }
    }
}

/// Serves a canned body in chunks with Content-Length, with no network.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var body = Data()
    nonisolated(unsafe) private static var status = 200
    private static let lock = NSLock()

    static func setBody(_ b: Data, status s: Int) { lock.withLock { body = b; status = s } }
    static func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return c
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (body, status) = Self.lock.withLock { (Self.body, Self.status) }
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Length": "\(body.count)"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        let chunk = 64 * 1024
        var i = 0
        while i < body.count {
            client?.urlProtocol(self, didLoad: body.subdata(in: i..<min(i + chunk, body.count)))
            i += chunk
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}
