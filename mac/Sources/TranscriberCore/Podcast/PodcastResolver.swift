import Foundation

// Turns Spotify and Apple Podcasts episode links into the episode's public
// audio URL, via Apple's podcast directory and the show's RSS feed.

public struct ResolvedEpisode: Equatable, Sendable {
    public let mediaURL: URL
    public let title: String
    public let show: String
    /// "Spotify" or "Apple Podcasts".
    public let service: String

    public init(mediaURL: URL, title: String, show: String, service: String) {
        self.mediaURL = mediaURL; self.title = title; self.show = show; self.service = service
    }
}

/// Every failure; the messages are written for people (and match the Electron app's).
public enum PodcastError: LocalizedError, Equatable {
    case showLink, spotifyUnreadable, showNotFound, episodeNotFound, subscribersOnly, network, other

    public var errorDescription: String? {
        switch self {
        case .showLink: "This is a link to a whole show. Paste a link to a single episode."
        case .spotifyUnreadable: "Couldn't read this Spotify link. Check that it's a podcast episode."
        case .showNotFound: "Couldn't find this show in a public podcast directory. Spotify-only shows can't be transcribed."
        case .episodeNotFound: "Couldn't find this episode in the show's public feed."
        case .subscribersOnly: "This episode is only available to subscribers, so it can't be transcribed."
        case .network: "Couldn't reach the podcast service. Check your internet connection."
        case .other: "Couldn't load this podcast link."
        }
    }
}

public protocol PodcastResolving: Sendable {
    func resolve(_ url: String) async throws -> ResolvedEpisode
    /// The link a short link stands for, so the app can tell an episode from a
    /// show before it changes anything on screen. Other links come back unchanged.
    func expandShortLink(_ url: String) async throws -> String
}

private let requestTimeout: TimeInterval = 15
private let maxFeedBytes = 20 * 1024 * 1024
private let maxCandidateShows = 3
private let maxRedirects = 5

nonisolated(unsafe) private let webAddress = /\Ahttps?:\/\//.ignoresCase()
nonisolated(unsafe) private let spotifyInBody = /https:\/\/open\.spotify\.com\/(?:intl-[a-z-]+\/)?(?:episode|show)\/[A-Za-z0-9]{22}/.ignoresCase()

/// An HTTP answer that wasn't a success: the server replied, as opposed to the request failing.
private struct HTTPFailure: Error { let code: PodcastError }

/// The Content-Length a response declares, or 0.
private func declaredLength(_ response: HTTPURLResponse) -> Int {
    Int(response.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0
}

/// Reads `bytes` until it ends or passes `cap`, returning at most cap + 1 bytes.
/// Stopping there is the point: a huge feed is never read into memory.
func readCapped<S: AsyncSequence>(_ bytes: S, cap: Int) async throws -> Data where S.Element == UInt8 {
    var data = Data()
    for try await byte in bytes {
        data.append(byte)
        if data.count > cap { break }
    }
    return data
}

public struct PodcastResolver: PodcastResolving {
    /// Fetches a request's body, at most `cap` + 1 bytes of it: more than `cap` means "too big".
    typealias FetchCapped = @Sendable (URLRequest, Int) async throws -> (Data, URLResponse)

    private let fetch: Fetch
    private let fetchCapped: FetchCapped
    private let fetchLimited: FetchLimited
    private let regions: [String]

    /// Fetches a request following at most `maxRedirects` redirects. Past that the
    /// redirect answer itself (a 3xx) comes back instead of being followed.
    typealias FetchLimited = @Sendable (URLRequest, Int) async throws -> (Data, URLResponse)

    /// Counts redirects for one task and refuses those past the limit.
    private final class RedirectLimiter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var hops = 0
        private let limit: Int
        init(limit: Int) { self.limit = limit }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let allowed = lock.withLock { hops += 1; return hops <= limit }
            completionHandler(allowed ? request : nil)
        }
    }

    static func redirectLimitedFetch(session: URLSession = .shared) -> FetchLimited {
        { request, limit in try await session.data(for: request, delegate: RedirectLimiter(limit: limit)) }
    }

    static let defaultFetchCapped: FetchCapped = { request, cap in
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        // Don't download an error page, or a body that says up front it's too big.
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) || declaredLength(http) > cap {
            return (Data(), response)
        }
        return (try await readCapped(bytes, cap: cap), response)
    }

    public init(fetch: @escaping Fetch = defaultFetch, regions: [String]) {
        self.init(fetch: fetch, fetchCapped: Self.defaultFetchCapped, fetchLimited: Self.redirectLimitedFetch(), regions: regions)
    }

    init(fetch: @escaping Fetch, fetchCapped: @escaping FetchCapped, fetchLimited: @escaping FetchLimited, regions: [String]) {
        self.fetch = fetch
        self.fetchCapped = fetchCapped
        self.fetchLimited = fetchLimited
        var seen = Set<String>()
        let list = regions.map { $0.lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        self.regions = list.isEmpty ? ["us"] : list
    }

    // MARK: HTTP

    /// GET `urlString`. Network failures, timeouts and 5xx become `.network`;
    /// other non-2xx answers (the page doesn't exist) become `missing`.
    private func get(_ urlString: String, missing: PodcastError = .network, capped: Bool = false,
                     limitRedirects: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString), ["http", "https"].contains(url.scheme?.lowercased()) else {
            throw PodcastError.network
        }
        let request = URLRequest(url: url, timeoutInterval: requestTimeout)
        let data: Data, response: URLResponse
        do {
            if capped {
                (data, response) = try await fetchCapped(request, maxFeedBytes)
            } else if limitRedirects {
                (data, response) = try await fetchLimited(request, maxRedirects)
            } else {
                (data, response) = try await fetch(request)
            }
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                throw CancellationError()
            }
            throw PodcastError.network
        }
        guard let http = response as? HTTPURLResponse else { throw PodcastError.network }
        guard (200..<300).contains(http.statusCode) else {
            throw HTTPFailure(code: http.statusCode >= 500 || http.statusCode == 429 ? .network : missing)
        }
        return (data, http)
    }

    private func getText(_ url: String, missing: PodcastError = .network) async throws -> String {
        String(decoding: try await get(url, missing: missing).0, as: UTF8.self)
    }

    private func getJSON(_ url: String) async throws -> Any {
        let (data, _) = try await get(url)
        do { return try JSONSerialization.jsonObject(with: data) } catch { throw PodcastError.network }
    }

    /// Episodes from a feed, or [] when the feed can't be read or is too big.
    private func feedEpisodes(_ feedURL: String?) async throws -> [Episode] {
        guard let feedURL else { return [] }
        let data: Data, http: HTTPURLResponse
        do {
            (data, http) = try await get(feedURL, capped: true)
        } catch is HTTPFailure {
            // A feed host answering with an error means no episodes from it; a
            // request that never got an answer (offline, timeout) is a network problem.
            return []
        }
        if declaredLength(http) > maxFeedBytes || data.count > maxFeedBytes { return [] }
        return parseRssItems(String(decoding: data, as: UTF8.self))
    }

    private func lookupShow(_ showId: String, country: String) async throws -> AppleLookup {
        parseAppleLookup(try await getJSON(
            "https://itunes.apple.com/lookup?id=\(encodeURIComponent(showId))&entity=podcastEpisode&limit=200&country=\(encodeURIComponent(country))"))
    }

    // MARK: resolving

    public func resolve(_ url: String) async throws -> ResolvedEpisode {
        do {
            var kind = podcastLinkKind(url)
            if kind == .spotifyShort { kind = podcastLinkKind(try await expandSpotifyShortLink(url)) }
            switch kind {
            case .spotifyShow, .appleShow: throw PodcastError.showLink
            case .apple(let showId, let episodeId, let country):
                return try await resolveApple(url, showId: showId, episodeId: episodeId, country: country)
            case .spotify(let episodeId): return try await resolveSpotify(episodeId)
            case .spotifyShort, nil: throw PodcastError.other
            }
        } catch { throw Self.surface(error) }
    }

    public func expandShortLink(_ url: String) async throws -> String {
        guard podcastLinkKind(url) == .spotifyShort else { return url }
        do { return try await expandSpotifyShortLink(url) } catch { throw Self.surface(error) }
    }

    /// Everything that leaves the resolver is a PodcastError, except cancellation.
    private static func surface(_ error: Error) -> Error {
        switch error {
        case let e as PodcastError: e
        case let e as HTTPFailure: e.code
        case let e as CancellationError: e
        default: PodcastError.other
        }
    }

    private func found(_ episode: Episode, show: String, service: String) throws -> ResolvedEpisode {
        guard let address = episode.mediaURL else { throw PodcastError.subscribersOnly }
        // Feeds are publisher-controlled and the address goes on to ffmpeg, which
        // also reads file:, concat: and more. Only web addresses pass.
        guard address.prefixMatch(of: webAddress) != nil,
              let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
              url.host?.isEmpty == false else { throw PodcastError.episodeNotFound }
        return ResolvedEpisode(mediaURL: url, title: episode.title, show: show, service: service)
    }

    private func resolveApple(_ link: String, showId: String, episodeId: String, country: String) async throws -> ResolvedEpisode {
        let lookup = try await lookupShow(showId, country: country)
        if let hit = lookup.episodes.first(where: { $0.trackId == episodeId }) {
            return try found(hit, show: lookup.show, service: "Apple Podcasts")
        }
        guard let target = parseAppleEpisodePage(try await getText(link, missing: .episodeNotFound)) else {
            throw PodcastError.episodeNotFound
        }
        guard let match = matchEpisode(target, try await feedEpisodes(lookup.feedURL)) else {
            throw PodcastError.episodeNotFound
        }
        return try found(match, show: lookup.show, service: "Apple Podcasts")
    }

    private func resolveSpotify(_ episodeId: String) async throws -> ResolvedEpisode {
        let html = try await getText("https://open.spotify.com/episode/\(episodeId)", missing: .spotifyUnreadable)
        guard let page = parseSpotifyEpisodePage(html) else { throw PodcastError.spotifyUnreadable }
        let target = page.target
        let wantShow = normalizeTitle(page.show)
        var sawShow = false
        for region in regions {
            let search = try await getJSON("https://itunes.apple.com/search?term=\(encodeURIComponent(page.show))"
                + "&media=podcast&entity=podcast&limit=10&country=\(encodeURIComponent(region))")
            let rows = ((search as? [String: Any])?["results"] as? [[String: Any]]) ?? []
            let candidates = rows.filter {
                $0["collectionId"] is NSNumber && normalizeTitle($0["collectionName"] as? String ?? "") == wantShow
            }.prefix(maxCandidateShows)
            if candidates.isEmpty { continue }
            sawShow = true
            // Shows with the same name can each hold a plausible episode, so every
            // candidate is weighed together: a title match anywhere beats a
            // date-and-length match anywhere, and a tie is never broken by guessing.
            var pool: [Episode] = []
            func add(_ episodes: [Episode], show: String) {
                for var e in episodes where !pool.contains(where: { sameEpisode($0, e) }) {
                    e.show = show
                    pool.append(e)
                }
            }
            var shows: [(feedURL: String?, show: String)] = []
            for c in candidates {
                let lookup = try await lookupShow(jsonID(c["collectionId"]), country: region)
                let name = lookup.show.isEmpty ? (c["collectionName"] as? String ?? "") : lookup.show
                shows.append((lookup.feedURL ?? c["feedUrl"] as? String, name))
                add(lookup.episodes, show: name)
            }
            var pick = try pickByTitle(target, pool)
            if pick == nil {
                for s in shows { add(try await feedEpisodes(s.feedURL), show: s.show) }
                pick = try pickByTitle(target, pool)
            }
            if pick == nil {
                let close = lengthMatches(target, pool)
                if close.count == 1 { pick = close[0] }
            }
            if let pick { return try found(pick, show: pick.show, service: "Spotify") }
        }
        throw sawShow ? PodcastError.episodeNotFound : PodcastError.showNotFound
    }

    /// The one episode in `pool` with the target's title near its date; nil when
    /// there is none. Several equally good ones fail rather than guess.
    private func pickByTitle(_ target: EpisodeTarget, _ pool: [Episode]) throws -> Episode? {
        let near = titleMatches(target, pool).near
        if near.count > 1 { throw PodcastError.episodeNotFound }
        return near.first
    }

    /// The same episode seen twice, e.g. in Apple's list and in the feed.
    private func sameEpisode(_ a: Episode, _ b: Episode) -> Bool {
        if let m = a.mediaURL, m == b.mediaURL { return true }
        guard let ad = a.date, let bd = b.date, let al = a.durationSec, let bl = b.durationSec else { return false }
        return abs(ad.timeIntervalSince(bd)) <= 3600 && abs(al - bl) <= 2
    }

    // MARK: short links

    /// Follows a spotify.link short link to the open.spotify.com URL it stands
    /// for (without query), through at most `maxRedirects` redirects: a sixth
    /// comes back as a 3xx answer, which is an unreadable link.
    private func expandSpotifyShortLink(_ link: String) async throws -> String {
        let (data, response) = try await get(link, missing: .spotifyUnreadable, limitRedirects: true)
        func isSpotify(_ u: String) -> Bool {
            switch podcastLinkKind(u) { case .spotify, .spotifyShow: true; default: false }
        }
        if let final = response.url?.absoluteString, isSpotify(final),
           var parts = URLComponents(string: final) {
            parts.query = nil
            parts.fragment = nil
            if let clean = parts.string { return clean }
        }
        let body = String(decoding: data, as: UTF8.self)
        guard let m = body.firstMatch(of: spotifyInBody), isSpotify(String(m.0)) else { throw PodcastError.spotifyUnreadable }
        return String(m.0)
    }
}

/// encodeURIComponent: everything but letters, digits and -_.!~*'() is escaped.
private func encodeURIComponent(_ s: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-_.!~*'()")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

private func jsonID(_ value: Any?) -> String {
    (value as? NSNumber).map { String($0.int64Value) } ?? ""
}
