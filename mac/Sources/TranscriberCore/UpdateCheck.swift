import Foundation

// Checks GitHub for a newer published release. The app isn't code-signed, so
// it can't update itself; this only tells the user a new version exists.

private let repo = "iykcir/transcriber"
private let latestReleaseURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!
// Anchored with \A...\z so a trailing newline can't slip through.
nonisolated(unsafe) private let versionPattern = /\Av?(\d+)\.(\d+)\.(\d+)\z/

public struct AvailableUpdate: Equatable, Sendable {
    public let version: String
    public let url: URL

    public init(version: String, url: URL) {
        self.version = version
        self.url = url
    }
}

private func parseVersion(_ s: String) -> [Int]? {
    guard let m = s.wholeMatch(of: versionPattern),
          let a = Int(m.1), let b = Int(m.2), let c = Int(m.3) else { return nil }
    return [a, b, c]
}

/// True if `candidate` (e.g. "v1.10.0") is a strictly newer x.y.z version than
/// `current`. Anything not plain x.y.z (pre-releases, junk) is never newer.
public func isNewerVersion(_ candidate: String?, than current: String) -> Bool {
    guard let candidate, let a = parseVersion(candidate), let b = parseVersion(current) else { return false }
    return b.lexicographicallyPrecedes(a)
}

/// Returns the newer release, or nil when up to date or the check fails for any
/// reason (offline, rate-limited, bad response). The release page URL is built
/// from the validated tag rather than taken from the response, so only this
/// repo's release pages can ever be opened.
public func checkForUpdate(currentVersion: String, fetch: Fetch = defaultFetch) async -> AvailableUpdate? {
    struct Release: Decodable { let tag_name: String }
    var request = URLRequest(url: latestReleaseURL, timeoutInterval: 10)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("transcriber-app", forHTTPHeaderField: "User-Agent")
    do {
        let (data, response) = try await fetch(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
        guard isNewerVersion(tag, than: currentVersion),
              let url = URL(string: "https://github.com/\(repo)/releases/tag/\(tag)") else { return nil }
        return AvailableUpdate(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, url: url)
    } catch {
        return nil
    }
}
