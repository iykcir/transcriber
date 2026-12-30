import CryptoKit
import Foundation
import Testing
@testable import TranscriberCore

private func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("yd-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var f = 0, d = 0
    private var urls: [URL] = []
    var fetches: Int { lock.withLock { f } }
    var downloads: Int { lock.withLock { d } }
    var downloadURLs: [URL] { lock.withLock { urls } }
    func fetch() { lock.withLock { f += 1 } }
    func download(_ u: URL) { lock.withLock { d += 1; urls.append(u) } }
}

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let nowFn: @Sendable () -> Date = { t0 }
private var nowMs: Int64 { Int64(t0.timeIntervalSince1970 * 1000) }

private func release(_ tag: String, asset: Bool = true) -> Data {
    let assets = asset ? #"[{"name":"yt-dlp","browser_download_url":"x"},{"name":"yt-dlp_macos","browser_download_url":"y"}]"# : "[]"
    return Data(#"{"tag_name":"\#(tag)","assets":\#(assets)}"#.utf8)
}

private let machO = Data([0xcf, 0xfa, 0xed, 0xfe]) + Data("binary".utf8)

private func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

private func goodSums(_ d: Data = machO) -> String {
    "\(hex(Data("other".utf8)))  yt-dlp\n\(hex(d))  yt-dlp_macos\n"
}

private struct SumsReply { var body: Data; var status = 200; var fails = false }

private func okFetch(_ calls: Calls, _ body: Data, status: Int = 200, sums: SumsReply? = nil) -> Fetch {
    let sums = sums ?? SumsReply(body: Data(goodSums().utf8))
    return { req in
        if req.url!.lastPathComponent == "SHA2-256SUMS" {
            if sums.fails { throw URLError(.notConnectedToInternet) }
            return (sums.body, HTTPURLResponse(url: req.url!, statusCode: sums.status, httpVersion: nil, headerFields: nil)!)
        }
        calls.fetch()
        return (body, HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private func okDownload(_ calls: Calls, delay: Duration? = nil, bytes: Data = machO) -> Download {
    { url, _ in
        calls.download(url)
        if let delay { try await Task.sleep(for: delay) }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
        try bytes.write(to: f)
        return f
    }
}

private func seed(_ bin: URL, tag: String, checkedAt: Int64) throws {
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: bin.appendingPathComponent("yt-dlp"))
    try Data(#"{"tag":"\#(tag)","checkedAt":\#(checkedAt)}"#.utf8).write(to: bin.appendingPathComponent("yt-dlp-meta.json"))
}

private func meta(_ bin: URL) throws -> (String?, Int64?) {
    let o = try JSONSerialization.jsonObject(with: Data(contentsOf: bin.appendingPathComponent("yt-dlp-meta.json"))) as! [String: Any]
    return (o["tag"] as? String, (o["checkedAt"] as? NSNumber)?.int64Value)
}

private func mgr(_ bin: URL, _ calls: Calls, body: Data = release("2026.10.01"), status: Int = 200,
                 download: Download? = nil, sums: SumsReply? = nil, systemPath: String? = "", extra: [String] = []) -> YtDlpManager {
    YtDlpManager(binDir: bin, fetch: okFetch(calls, body, status: status, sums: sums), download: download ?? okDownload(calls),
                 now: nowFn, systemPath: systemPath, extraDirs: extra)
}

@Suite struct YtDlpManagerTests {
    @Test func freshCheckDoesNotFetch() async throws {
        let bin = tempDir(), calls = Calls()
        try seed(bin, tag: "2026.10.01", checkedAt: nowMs - 3_600_000)
        let url = await mgr(bin, calls).ensure()
        #expect(url?.path == bin.appendingPathComponent("yt-dlp").path)
        #expect(calls.fetches == 0)
    }

    @Test func staleCheckSameTagUpdatesCheckedAtOnly() async throws {
        let bin = tempDir(), calls = Calls()
        try seed(bin, tag: "2026.10.01", checkedAt: nowMs - 25 * 3_600_000)
        _ = await mgr(bin, calls).ensure()
        #expect(calls.fetches == 1)
        #expect(calls.downloads == 0)
        let m = try meta(bin)
        #expect(m.0 == "2026.10.01")
        #expect(m.1 == nowMs)
    }

    @Test func newerTagDownloadsAssetAndWritesMeta() async throws {
        let bin = tempDir(), calls = Calls()
        try seed(bin, tag: "2026.09.01", checkedAt: 0)
        let url = try #require(await mgr(bin, calls).ensure())
        #expect(calls.downloads == 1)
        #expect(calls.downloadURLs[0].absoluteString == "https://github.com/yt-dlp/yt-dlp/releases/download/2026.10.01/yt-dlp_macos")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o755)
        #expect(try Data(contentsOf: url) == machO)
        #expect(!FileManager.default.fileExists(atPath: url.path + ".download"))
        let m = try meta(bin)
        #expect(m.0 == "2026.10.01")
        #expect(m.1 == nowMs)
    }

    @Test func firstRunWithNoBinaryDownloads() async throws {
        let bin = tempDir().appendingPathComponent("bin"), calls = Calls()
        let url = await mgr(bin, calls).ensure()
        #expect(url?.path == bin.appendingPathComponent("yt-dlp").path)
        #expect(calls.downloads == 1)
    }

    @Test func corruptMetaCountsAsStale() async throws {
        let bin = tempDir(), calls = Calls()
        try seed(bin, tag: "x", checkedAt: 0)
        try Data("not json{".utf8).write(to: bin.appendingPathComponent("yt-dlp-meta.json"))
        _ = await mgr(bin, calls).ensure()
        #expect(calls.fetches == 1)
        #expect(try meta(bin).0 == "2026.10.01")
    }

    @Test func fetchFailureFallsBackToSystemBinary() async throws {
        let bin = tempDir(), sys = tempDir()
        let fake = sys.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\n".utf8).write(to: fake)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        let m = YtDlpManager(binDir: bin, fetch: { _ in throw URLError(.notConnectedToInternet) },
                             download: okDownload(Calls()), now: nowFn, systemPath: sys.path, extraDirs: [])
        #expect(await m.ensure()?.path == fake.path)
    }

    @Test func nothingAnywhereIsNil() async {
        let m = YtDlpManager(binDir: tempDir(), fetch: { _ in throw URLError(.notConnectedToInternet) },
                             download: okDownload(Calls()), now: nowFn, systemPath: "", extraDirs: [])
        #expect(await m.ensure() == nil)
    }

    @Test func httpErrorIsNotInstalled() async throws {
        let bin = tempDir(), calls = Calls()
        let url = await mgr(bin, calls, body: Data("{}".utf8), status: 403).ensure()
        #expect(url == nil)
        #expect(calls.downloads == 0)
        #expect(!FileManager.default.fileExists(atPath: bin.appendingPathComponent("yt-dlp-meta.json").path))
    }

    @Test func downloadFailureKeepsOldBinaryAndMeta() async throws {
        let bin = tempDir(), calls = Calls()
        try seed(bin, tag: "2026.09.01", checkedAt: 0)
        let m = mgr(bin, calls, download: { _, _ in throw DownloadError(status: 404) })
        let url = await m.ensure()
        #expect(try String(contentsOf: #require(url), encoding: .utf8) == "old")
        #expect(try meta(bin).0 == "2026.09.01")
    }

    @Test(arguments: ["../evil", "a/b", "a b", "..", "1.0\n", "", "x..y", "-rf"])
    func badTagsAreRejected(tag: String) async throws {
        let bin = tempDir(), calls = Calls()
        let body = try JSONSerialization.data(withJSONObject: ["tag_name": tag, "assets": [["name": "yt-dlp_macos"]]])
        let url = await mgr(bin, calls, body: body).ensure()
        #expect(url == nil)
        #expect(calls.downloads == 0)
        #expect(!FileManager.default.fileExists(atPath: bin.appendingPathComponent("yt-dlp-meta.json").path))
    }

    @Test func concurrentEnsureDownloadsOnce() async throws {
        let bin = tempDir(), calls = Calls()
        let m = mgr(bin, calls, download: okDownload(calls, delay: .milliseconds(300)))
        async let a = m.ensure()
        async let b = m.ensure()
        async let c = m.ensure()
        let results = await [a, b, c]
        #expect(results.allSatisfy { $0?.lastPathComponent == "yt-dlp" })
        #expect(calls.fetches == 1)
        #expect(calls.downloads == 1)
    }

    private func expectRejected(sums: SumsReply? = nil, bytes: Data = machO) async throws {
        let bin = tempDir(), calls = Calls()
        try seed(bin, tag: "2026.09.01", checkedAt: 0)
        let metaBefore = try Data(contentsOf: bin.appendingPathComponent("yt-dlp-meta.json"))
        let m = mgr(bin, calls, download: okDownload(calls, bytes: bytes), sums: sums)
        let url = await m.ensure()
        #expect(calls.downloads == 1)
        #expect(try String(contentsOf: #require(url), encoding: .utf8) == "old")
        #expect(try Data(contentsOf: bin.appendingPathComponent("yt-dlp-meta.json")) == metaBefore)
        let left = try FileManager.default.contentsOfDirectory(atPath: bin.path).sorted()
        #expect(left == ["yt-dlp", "yt-dlp-meta.json"])
    }

    @Test func mismatchedSumKeepsOldBinary() async throws {
        try await expectRejected(sums: SumsReply(body: Data(goodSums(Data("zzz".utf8)).utf8)))
    }

    @Test func missingSumLineKeepsOldBinary() async throws {
        try await expectRejected(sums: SumsReply(body: Data("\(hex(machO))  yt-dlp\n".utf8)))
    }

    @Test func nonMachOBodyKeepsOldBinary() async throws {
        let html = Data("<html>404</html>".utf8)
        try await expectRejected(sums: SumsReply(body: Data(goodSums(html).utf8)), bytes: html)
    }

    @Test func emptyBodyKeepsOldBinary() async throws {
        try await expectRejected(sums: SumsReply(body: Data(goodSums(Data()).utf8)), bytes: Data())
    }

    @Test func sumsFetchFailureKeepsOldBinary() async throws {
        try await expectRejected(sums: SumsReply(body: Data(), fails: true))
    }

    @Test func sumsHttpErrorKeepsOldBinary() async throws {
        try await expectRejected(sums: SumsReply(body: Data(goodSums().utf8), status: 404))
    }

    @Test func sumsLineWithStarPrefixAndUppercaseMatches() {
        #expect(YtDlpManager.expectedSum(in: "ABCD *yt-dlp_macos\n", for: "yt-dlp_macos") == "abcd")
    }
}
