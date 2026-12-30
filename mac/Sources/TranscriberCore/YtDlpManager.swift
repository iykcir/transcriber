import CryptoKit
import Foundation

/// Keeps an app-managed yt-dlp in `binDir`, re-checking GitHub at most daily.
/// The meta file format (`tag`, `checkedAt` in ms) is shared with the Electron app.
enum YtDlpVerificationError: Error { case notMachO, sumsUnavailable, noSumLine, mismatch }

public actor YtDlpManager {
    static let apiURL = URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!
    static let assetName = "yt-dlp_macos"
    static let checkIntervalMs: Double = 24 * 60 * 60 * 1000

    private struct Meta: Codable {
        var tag: String?
        var checkedAt: Double?
    }

    private let binDir: URL
    private let fetch: Fetch
    private let download: Download
    private let now: @Sendable () -> Date
    private let systemPath: String?
    private let extraDirs: [String]
    private var inFlight: Task<URL?, Never>?

    public init(
        binDir: URL,
        fetch: @escaping Fetch = defaultFetch,
        download: @escaping Download = defaultDownload,
        now: @escaping @Sendable () -> Date = { .now },
        systemPath: String? = ProcessInfo.processInfo.environment["PATH"]
    ) {
        self.init(binDir: binDir, fetch: fetch, download: download, now: now, systemPath: systemPath,
                  extraDirs: ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin"])
    }

    init(binDir: URL, fetch: @escaping Fetch, download: @escaping Download,
         now: @escaping @Sendable () -> Date, systemPath: String?, extraDirs: [String]) {
        self.binDir = binDir
        self.fetch = fetch
        self.download = download
        self.now = now
        self.systemPath = systemPath
        self.extraDirs = extraDirs
    }

    /// A working yt-dlp: the managed copy, else one on the system, else nil.
    /// Concurrent callers share one update check and download.
    public func ensure() async -> URL? {
        if let inFlight { return await inFlight.value }
        let task = Task { await self.run() }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }

    private var binPath: URL { binDir.appendingPathComponent("yt-dlp") }
    private var metaPath: URL { binDir.appendingPathComponent("yt-dlp-meta.json") }

    private func readMeta() -> Meta {
        guard let data = try? Data(contentsOf: metaPath),
              let meta = try? JSONDecoder().decode(Meta.self, from: data) else { return Meta(tag: nil, checkedAt: 0) }
        return meta
    }

    private func nowMs() -> Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded()) }

    /// Release tags go into a URL and a file, so accept only plain tag characters.
    static func isValidTag(_ tag: String) -> Bool {
        guard !tag.isEmpty, tag.count <= 64, !tag.contains("..") else { return false }
        guard tag.first!.isASCII, tag.first!.isLetter || tag.first!.isNumber else { return false }
        return tag.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }

    private func run() async -> URL? {
        let fm = FileManager.default
        let meta = readMeta()
        let haveBinary = fm.fileExists(atPath: binPath.path)
        let stale = Double(nowMs()) - (meta.checkedAt ?? 0) > Self.checkIntervalMs

        if !haveBinary || stale {
            do { try await refresh(meta: meta, haveBinary: haveBinary) } catch {
                // Offline or GitHub unreachable: use whatever we already have.
            }
        }
        if fm.fileExists(atPath: binPath.path) { return binPath }
        return findExecutable("yt-dlp", path: systemPath, extraDirs: extraDirs)
    }

    private func refresh(meta: Meta, haveBinary: Bool) async throws {
        var request = URLRequest(url: Self.apiURL)
        request.setValue("transcriber-app", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await fetch(request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw DownloadError(status: http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, Self.isValidTag(tag) else {
            throw URLError(.cannotParseResponse)
        }
        let fm = FileManager.default
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        if !haveBinary || tag != meta.tag {
            let assets = json["assets"] as? [[String: Any]] ?? []
            if assets.contains(where: { $0["name"] as? String == Self.assetName }) {
                let url = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(tag)/\(Self.assetName)")!
                let temp = try await download(url) { _ in }
                defer { try? fm.removeItem(at: temp) }
                try await verify(temp, tag: tag)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temp.path)
                let staged = URL(fileURLWithPath: binPath.path + ".download")
                try? fm.removeItem(at: staged)
                try fm.moveItem(at: temp, to: staged)
                try Self.replace(binPath, with: staged)
                // replaceItemAt keeps the old file's attributes, so set the mode on the result too.
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binPath.path)
            }
        }
        try writeMeta(Meta(tag: tag, checkedAt: Double(nowMs())))
    }

    /// Checks the download is a Mach-O binary whose SHA-256 matches the release's `SHA2-256SUMS`.
    private func verify(_ file: URL, tag: String) async throws {
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count >= 4, Self.machOMagics.contains(Array(data.prefix(4))) else {
            throw YtDlpVerificationError.notMachO
        }
        var request = URLRequest(url: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(tag)/SHA2-256SUMS")!)
        request.setValue("transcriber-app", forHTTPHeaderField: "User-Agent")
        let (sums, response) = try await fetch(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw YtDlpVerificationError.sumsUnavailable
        }
        guard let expected = Self.expectedSum(in: String(decoding: sums, as: UTF8.self), for: Self.assetName) else {
            throw YtDlpVerificationError.noSumLine
        }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw YtDlpVerificationError.mismatch }
    }

    private static let machOMagics: [[UInt8]] = [
        [0xca, 0xfe, 0xba, 0xbe], [0xfe, 0xed, 0xfa, 0xcf], [0xcf, 0xfa, 0xed, 0xfe], [0xbe, 0xba, 0xfe, 0xca],
    ]

    static func expectedSum(in text: String, for name: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count == 2, parts[1].hasPrefix("*") ? parts[1].dropFirst() == name[...] : parts[1] == name[...] else { continue }
            return parts[0].lowercased()
        }
        return nil
    }

    private static func replace(_ dest: URL, with source: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: source)
        } else {
            try fm.moveItem(at: source, to: dest)
        }
    }

    private func writeMeta(_ meta: Meta) throws {
        // Integer ms, as JS's Date.now() writes.
        let json = "{\"tag\":\(String(data: try JSONEncoder().encode(meta.tag), encoding: .utf8)!),\"checkedAt\":\(Int64(meta.checkedAt ?? 0))}"
        let tmp = URL(fileURLWithPath: metaPath.path + ".tmp")
        try Data(json.utf8).write(to: tmp)
        try Self.replace(metaPath, with: tmp)
    }
}
