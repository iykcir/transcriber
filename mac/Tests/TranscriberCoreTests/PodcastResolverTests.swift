import Foundation
import Testing
@testable import TranscriberCore

// Ports test/podcast-link.test.js. Test names are the JS names, camelCased.

private enum Fixture {
    static func text(_ name: String) -> String {
        let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/podcast")!
        return try! String(contentsOf: url, encoding: .utf8)
    }
    static func json(_ name: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(text(name).utf8)) as! [String: Any]
    }
}

private let day: TimeInterval = 86400
private let t0 = Date(timeIntervalSince1970: 1_795_430_700) // 2026-11-23T10:45:00Z

private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

private func ep(_ title: String, _ date: Date?, _ durationSec: Double?, mediaURL: String? = nil) -> Episode {
    Episode(title: title, date: date, durationSec: durationSec,
            mediaURL: mediaURL ?? "https://x/\(title)-\(date?.timeIntervalSince1970 ?? 0).mp3")
}

// MARK: parsers

@Suite struct PodcastParsingTests {
    @Test func parseSpotifyEpisodePageReadsTitleShowDateAndDuration() {
        let r = parseSpotifyEpisodePage(Fixture.text("spotify-episode.html"))
        #expect(r == SpotifyEpisodePage(title: "Measles Is Officially Back. What Now?", show: "The Daily",
                                        date: date("2026-11-23T10:45:00Z"), durationSec: 1430))
    }

    @Test func parseSpotifyEpisodePageReturnsNilWithoutTheMetaTags() {
        #expect(parseSpotifyEpisodePage("<html></html>") == nil)
    }

    @Test func parseSpotifyEpisodePageDecodesEntities() {
        let html = #"<meta property="og:title" content="It&#x27;s Q&amp;A Time"/>"#
            + #"<meta property="og:description" content="Tom &amp; Jerry · Episode"/>"#
        let r = parseSpotifyEpisodePage(html)
        #expect(r?.title == "It's Q&A Time")
        #expect(r?.show == "Tom & Jerry")
        #expect(r?.date == nil)
        #expect(r?.durationSec == nil)
    }

    @Test func parseAppleEpisodePageReadsTitleDateAndLength() {
        #expect(parseAppleEpisodePage(Fixture.text("apple-episode.html"))
            == EpisodeTarget(title: "Measles Is Officially Back. What Now?", date: date("2026-11-23T00:00:00Z"), durationSec: 1430))
        #expect(parseAppleEpisodePage("<html></html>") == nil)
    }

    @Test func parseAppleEpisodePageFallsBackToOgTitleWhenThereIsNoStructuredData() {
        #expect(parseAppleEpisodePage(#"<meta property="og:title" content="Just a Title">"#)
            == EpisodeTarget(title: "Just a Title", date: nil, durationSec: nil))
    }

    @Test func parseAppleLookupReturnsShowFeedAndEpisodes() {
        let r = parseAppleLookup(Fixture.json("apple-lookup.json"))
        #expect(r.show == "The Daily")
        #expect(r.feedURL == "https://feeds.simplecast.com/Sl5CSM3S")
        #expect(r.episodes.count == 3)
        #expect(r.episodes[0].trackId == "1000803574143")
        #expect(r.episodes[0].title == "Measles Is Officially Back. What Now?")
        #expect(r.episodes[0].durationSec == 1430)
        #expect(r.episodes[0].date == date("2026-11-23T10:45:00Z"))
        #expect(r.episodes[0].mediaURL?.contains("default.mp3?") == true)
    }

    @Test func parseRssItemsReadsTitlesEnclosuresDatesAndDurations() {
        let items = parseRssItems(Fixture.text("feed.xml"))
        #expect(items.count == 5)
        #expect(items[0].title == "Q&A: Ask Us Anything")
        #expect(items[0].mediaURL == "https://example.com/audio/qa.mp3?x=1&y=2")
        #expect(items[0].durationSec == 3723) // HH:MM:SS
        #expect(items[0].date == date("2024-03-01T10:45:00Z"))
        #expect(items[1].durationSec == 1430) // plain seconds
        #expect(items[2].durationSec == nil)
        #expect(items[3].durationSec == 1500) // MM:SS
        #expect(items[4].title == "It’s a \"Feed\" Episode")
        #expect(items[4].mediaURL == "https://example.com/audio/feed.mp3")
    }

    @Test func parseDateReadsFeedAndDirectoryDateForms() {
        let want = date("2024-03-01T10:45:00Z")
        #expect(parseDate("Fri, 01 Mar 2024 10:45:00 GMT") == want)
        #expect(parseDate("Fri, 01 Mar 2024 10:45:00 -0000") == want)
        #expect(parseDate("Fri, 01 Mar 2024 11:45:00 +0100") == want)
        #expect(parseDate("Fri, 01 Mar 2024 05:45:00 EST") == want)
        #expect(parseDate("01 Mar 2024 10:45 GMT") == want)
        #expect(parseDate("  2024-03-01T10:45:00Z ") == want)
        #expect(parseDate("2024-03-01T10:45:00.000Z") == want)
        #expect(parseDate("2024-03-01") == date("2024-03-01T00:00:00Z"))
        #expect(parseDate("Sat, 29 Feb 2020 00:00:00 GMT") == date("2020-02-29T00:00:00Z"))
        #expect(parseDate("soon") == nil)
        #expect(parseDate("") == nil)
        #expect(parseDate(nil) == nil)
    }

    @Test func parseRssItemsToleratesCaseAndMissingPieces() {
        let xml = "<ITEM><TITLE>Loud</TITLE><itunes:title>Not this</itunes:title></ITEM>"
            + "<item><enclosure url=\"https://x/a.mp3\"/></item><item><title>No close"
        let items = parseRssItems(xml)
        #expect(items.count == 2)
        #expect(items[0].title == "Loud")
        #expect(items[0].mediaURL == nil)
        #expect(items[1].title == "")
        #expect(items[1].mediaURL == "https://x/a.mp3")
    }

    @Test func parseRssItemsHandlesALargeFeedQuickly() {
        let item = "<item><title>Episode &amp; number</title><pubDate>Fri, 01 Mar 2024 10:45:00 GMT</pubDate>"
            + "<description><![CDATA[" + String(repeating: "lorem ipsum ", count: 80) + "]]></description>"
            + "<enclosure url=\"https://example.com/a.mp3\"/></item>\n"
        let xml = "<rss><channel>" + String(repeating: item, count: 5_000) + "</channel></rss>"
        let start = SuspendingClock.now
        #expect(parseRssItems(xml).count == 5_000)
        #expect(SuspendingClock.now - start < .seconds(5)) // the regex-based scan this replaced needed ~10 s for 20 MB
    }

    @Test func normalizeTitleIgnoresQuoteStyleDashesAndPunctuation() {
        #expect(normalizeTitle("It’s “Back”—Now!") == normalizeTitle("It's \"Back\" Now"))
        #expect(normalizeTitle("  A   B  ") == "a b")
    }

    @Test func normalizeTitleSeesThroughEntitiesEncodedTwice() {
        #expect(normalizeTitle("Tom &amp; It&#8217;s Back") == normalizeTitle("Tom & It's Back"))
        let items = parseRssItems(#"<item><title>Tom &amp;amp; Jerry</title><enclosure url="https://x/a.mp3"/></item>"#)
        #expect(matchEpisode(EpisodeTarget(title: "Tom & Jerry", date: nil, durationSec: nil), items) == items[0])
    }

    @Test func normalizeTitleUsesCompatibilityNormalization() {
        #expect(normalizeTitle("ＡＢＣ ﬁsh") == "abc fish")
    }

    // MARK: matchEpisode

    @Test func matchEpisodeMatchesTitlesAcrossQuoteStyles() {
        let want = ep("It’s Possible", t0, 1954)
        #expect(matchEpisode(EpisodeTarget(title: "It's Possible", date: t0, durationSec: 1954), [ep("Other", t0, 10), want]) == want)
    }

    @Test func matchEpisodePicksTheDuplicateTitleNearTheTargetDate() {
        let near = ep("The Best of 2023", t0 + day, 1500)
        let far = ep("The Best of 2023", t0 - 300 * day, 1500)
        #expect(matchEpisode(EpisodeTarget(title: "The Best of 2023", date: t0, durationSec: nil), [far, near]) == near)
    }

    @Test func matchEpisodeTwoDayTitleWindowIsInclusive() {
        let target = EpisodeTarget(title: "Rerun", date: t0, durationSec: nil)
        let edge = ep("Rerun", t0 + 2 * day, nil)
        #expect(matchEpisode(target, [edge]) == edge)
        #expect(matchEpisode(target, [ep("Rerun", t0 + 2 * day + 1, nil)]) == nil)
    }

    @Test func matchEpisodeRefusesDuplicateTitlesThatAreBothNear() {
        let a = ep("Rerun", t0, 100)
        let b = ep("Rerun", t0 + day, 100)
        #expect(matchEpisode(EpisodeTarget(title: "Rerun", date: t0, durationSec: 100), [a, b]) == nil)
    }

    @Test func matchEpisodeAcceptsATitleMatchWhenDatesAreUnknown() {
        let a = ep("Only One", nil, nil)
        #expect(matchEpisode(EpisodeTarget(title: "Only One", date: nil, durationSec: nil), [a]) == a)
    }

    @Test func matchEpisodeFallsBackToOneEpisodeWithTheSameDayAndLength() {
        let want = ep("Renamed in the feed", t0 + 3600, 1440)
        #expect(matchEpisode(EpisodeTarget(title: "Spotify title", date: t0, durationSec: 1430),
                             [ep("Old", t0 - 30 * day, 1430), want]) == want)
    }

    @Test func matchEpisodeRefusesWhenTwoEpisodesFitTheDateAndLength() {
        let eps = [ep("A", t0, 1430), ep("B", t0 + 3600, 1440)]
        #expect(matchEpisode(EpisodeTarget(title: "Spotify title", date: t0, durationSec: 1430), eps) == nil)
    }

    @Test func matchEpisodeReturnsNilWhenNothingIsClose() {
        #expect(matchEpisode(EpisodeTarget(title: "Nope", date: t0, durationSec: 1430), [ep("A", t0 - 10 * day, 3000)]) == nil)
    }

    @Test func matchEpisodeLengthWindowIsFivePercentOrThirtySeconds() {
        // 1430 s: 5% is 71.5 s, so 1500 fits and 1502 does not.
        let target = EpisodeTarget(title: "Spotify title", date: t0, durationSec: 1430)
        let inside = ep("In", t0, 1500)
        #expect(matchEpisode(target, [inside]) == inside)
        #expect(matchEpisode(target, [ep("Out", t0, 1502)]) == nil)
        // 100 s: 5% is 5 s, so the 30 s floor applies.
        let short = EpisodeTarget(title: "Spotify title", date: t0, durationSec: 100)
        let floor = ep("Floor", t0, 130)
        #expect(matchEpisode(short, [floor]) == floor)
        #expect(matchEpisode(short, [ep("Over", t0, 131)]) == nil)
        // One-day window on the date.
        let late = ep("Late", t0 + day, 1430)
        #expect(matchEpisode(target, [late]) == late)
        #expect(matchEpisode(target, [ep("Later", t0 + day + 1, 1430)]) == nil)
    }
}

// MARK: resolving with a fake fetch

private let spotifyLink = "https://open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u"
private let appleLink = "https://podcasts.apple.com/us/podcast/the-daily/id1200361736?i=1000803574143"
nonisolated(unsafe) private let lookup = Fixture.json("apple-lookup.json")
private let measlesMP3 = (lookup["results"] as! [[String: Any]])[1]["episodeUrl"] as! String

private func jsonData(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

private func editedLookup(_ edit: (inout [[String: Any]]) -> Void) -> Data {
    var results = lookup["results"] as! [[String: Any]]
    edit(&results)
    var copy = lookup
    copy["results"] = results
    return jsonData(copy)
}

private let lookupWithoutMeasles = editedLookup { $0.removeAll { "\($0["trackId"] ?? "")" == "1000803574143" && $0["kind"] as? String != "podcast" } }

private struct Reply: Sendable {
    var body: Data
    var status = 200
    var finalURL: String?
    var headers: [String: String] = [:]
    var error: (any Error)?

    init(_ text: String, status: Int = 200, finalURL: String? = nil, headers: [String: String] = [:]) {
        body = Data(text.utf8); self.status = status; self.finalURL = finalURL; self.headers = headers
    }
    init(_ data: Data) { body = data }
    init(error: any Error) { body = Data(); self.error = error }
}

private final class FakeNetwork: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    private var capsSeen: [Int] = []
    let routes: [(match: @Sendable (String) -> Bool, reply: @Sendable (String) -> Reply)]

    init(_ routes: [(@Sendable (String) -> Bool, Reply)]) {
        self.routes = routes.map { match, reply in (match, { _ in reply }) }
    }

    var calls: [String] { lock.withLock { recorded } }
    var caps: [Int] { lock.withLock { capsSeen } }
    func calls(containing part: String) -> Int { calls.filter { $0.contains(part) }.count }

    func serve(_ request: URLRequest) throws -> (Data, URLResponse) {
        let url = request.url!.absoluteString
        lock.withLock { recorded.append(url) }
        precondition(request.timeoutInterval == 15, "every request has a 15 s timeout")
        for route in routes where route.match(url) {
            let r = route.reply(url)
            if let error = r.error { throw error }
            return (r.body, HTTPURLResponse(url: URL(string: r.finalURL ?? url)!, statusCode: r.status,
                                            httpVersion: nil, headerFields: r.headers)!)
        }
        return (Data("not found".utf8), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
    }

    var fetch: Fetch { { [self] request in try serve(request) } }

    /// Behaves like the real capped fetch: at most cap + 1 bytes of body.
    var fetchCapped: PodcastResolver.FetchCapped {
        { [self] request, cap in
            lock.withLock { capsSeen.append(cap) }
            let (data, response) = try serve(request)
            return (data.prefix(cap + 1), response)
        }
    }

    func resolver(regions: [String] = ["us"], fetchCapped override: PodcastResolver.FetchCapped? = nil) -> PodcastResolver {
        PodcastResolver(fetch: fetch, fetchCapped: override ?? fetchCapped,
                        fetchLimited: { [self] request, _ in try serve(request) }, regions: regions)
    }
}

private let anyURL: @Sendable (String) -> Bool = { _ in true }
private func has(_ parts: String...) -> @Sendable (String) -> Bool { { url in parts.allSatisfy(url.contains) } }

private let feedWithMeasles = Fixture.text("feed.xml").replacingOccurrences(of: "</channel>",
    with: "<item><title>Measles Is Officially Back. What Now?</title><pubDate>Sun, 23 Nov 2026 10:45:00 GMT</pubDate>"
        + #"<itunes:duration>1430</itunes:duration><enclosure url="https://example.com/audio/measles.mp3"/></item></channel>"#)

private func expectThrows(_ expected: PodcastError, _ body: () async throws -> some Any,
                          sourceLocation: SourceLocation = #_sourceLocation) async {
    do {
        _ = try await body()
        Issue.record("expected \(expected), but it succeeded", sourceLocation: sourceLocation)
    } catch let error as PodcastError {
        #expect(error == expected, sourceLocation: sourceLocation)
    } catch {
        Issue.record("expected \(expected), got \(error)", sourceLocation: sourceLocation)
    }
}

@Suite struct PodcastResolverTests {
    @Test func resolveAppleLinkFoundInTheShowLookup() async throws {
        let net = FakeNetwork([(has("itunes.apple.com/lookup", "id=1200361736", "country=us"), Reply(jsonData(lookup)))])
        let r = try await net.resolver().resolve(appleLink)
        #expect(r == ResolvedEpisode(mediaURL: URL(string: measlesMP3)!, title: "Measles Is Officially Back. What Now?",
                                     show: "The Daily", service: "Apple Podcasts"))
        #expect(net.calls.count == 1)
    }

    @Test func resolveOlderAppleEpisodeGoesThroughThePageTitleAndTheFeed() async throws {
        let net = FakeNetwork([
            (has("itunes.apple.com/lookup"), Reply(lookupWithoutMeasles)),
            (has("podcasts.apple.com/"), Reply(Fixture.text("apple-episode.html"))),
            (has("feeds.simplecast.com/Sl5CSM3S"), Reply(feedWithMeasles)),
        ])
        let r = try await net.resolver().resolve(appleLink)
        #expect(r.mediaURL.absoluteString == "https://example.com/audio/measles.mp3")
        #expect(r.title == "Measles Is Officially Back. What Now?")
        #expect(r.show == "The Daily")
        #expect(net.caps == [20 * 1024 * 1024])
    }

    @Test func resolveAppleEpisodeWithoutPublicAudioIsSubscribersOnly() async {
        let data = editedLookup { $0[1].removeValue(forKey: "episodeUrl") }
        let net = FakeNetwork([(has("itunes.apple.com/lookup"), Reply(data))])
        await expectThrows(.subscribersOnly) { try await net.resolver().resolve(appleLink) }
    }

    @Test func resolveSpotifyLinkViaAppleSearchAndLookup() async throws {
        let net = FakeNetwork([
            (has("open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search", "country=us"), Reply(Fixture.text("apple-search.json"))),
            (has("itunes.apple.com/lookup", "id=1200361736"), Reply(jsonData(lookup))),
        ])
        let r = try await net.resolver().resolve(spotifyLink)
        #expect(r == ResolvedEpisode(mediaURL: URL(string: measlesMP3)!, title: "Measles Is Officially Back. What Now?",
                                     show: "The Daily", service: "Spotify"))
    }

    @Test func resolveSpotifyTriesTheMacRegionFirstThenTheUS() async throws {
        let net = FakeNetwork([
            (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search", "country=de"),
             Reply(#"{"resultCount":1,"results":[{"kind":"podcast","collectionId":1,"collectionName":"Die Daily"}]}"#)),
            (has("itunes.apple.com/search", "country=us"), Reply(Fixture.text("apple-search.json"))),
            (has("itunes.apple.com/lookup", "id=1200361736"), Reply(jsonData(lookup))),
        ])
        let r = try await net.resolver(regions: ["de", "us", "de"]).resolve(spotifyLink)
        #expect(r.mediaURL.absoluteString == measlesMP3)
        let searches = net.calls.filter { $0.contains("/search") }
        #expect(searches.count == 2)
        #expect(searches[0].contains("country=de"))
        #expect(searches[1].contains("country=us"))
    }

    @Test func resolveSpotifyEpisodeNotInRecentLookupFallsBackToTheFeed() async throws {
        let net = FakeNetwork([
            (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search"), Reply(Fixture.text("apple-search.json"))),
            (has("itunes.apple.com/lookup"), Reply(lookupWithoutMeasles)),
            (has("feeds.simplecast.com/Sl5CSM3S"), Reply(feedWithMeasles)),
        ])
        let r = try await net.resolver().resolve(spotifyLink)
        #expect(r.mediaURL.absoluteString == "https://example.com/audio/measles.mp3")
    }

    @Test func resolveSpotifyErrorCases() async {
        let page: (@Sendable (String) -> Bool, Reply) = (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html")))
        await expectThrows(.spotifyUnreadable) {
            try await FakeNetwork([(has("open.spotify.com"), Reply("<html></html>"))]).resolver().resolve(spotifyLink)
        }
        await expectThrows(.showNotFound) {
            try await FakeNetwork([page, (has("itunes.apple.com/search"), Reply(#"{"resultCount":0,"results":[]}"#))]).resolver().resolve(spotifyLink)
        }
        await expectThrows(.episodeNotFound) {
            try await FakeNetwork([page,
                (has("itunes.apple.com/search"), Reply(Fixture.text("apple-search.json"))),
                (has("itunes.apple.com/lookup"), Reply(lookupWithoutMeasles)),
                (has("feeds.simplecast.com"), Reply(Fixture.text("feed.xml")))]).resolver().resolve(spotifyLink)
        }
    }

    @Test func resolveShowLinksFailWithoutAnyRequest() async {
        for url in ["https://open.spotify.com/show/3IM0lmZxpFAY7CwMuv9H4g",
                    "https://podcasts.apple.com/us/podcast/the-daily/id1200361736"] {
            let net = FakeNetwork([])
            await expectThrows(.showLink) { try await net.resolver().resolve(url) }
            #expect(net.calls.isEmpty)
        }
    }

    @Test func resolveSpotifyLinkShortLinks() async throws {
        let rest: [(@Sendable (String) -> Bool, Reply)] = [
            (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search"), Reply(Fixture.text("apple-search.json"))),
            (has("itunes.apple.com/lookup"), Reply(jsonData(lookup))),
        ]
        let redirected = FakeNetwork([(has("spotify.link/"), Reply("", finalURL: "\(spotifyLink)?si=x"))] + rest)
        #expect(try await redirected.resolver().resolve("https://spotify.link/AbC").mediaURL.absoluteString == measlesMP3)
        let inBody = FakeNetwork([(has("spotify.link/"),
                                   Reply(#"<a href="\#(spotifyLink)?si=1">open</a>"#, finalURL: "https://spotify.app.link/x"))] + rest)
        #expect(try await inBody.resolver().resolve("https://spotify.link/AbC").mediaURL.absoluteString == measlesMP3)
        let neither = FakeNetwork([(has("spotify.link/"), Reply("<html></html>", finalURL: "https://spotify.app.link/x"))])
        await expectThrows(.spotifyUnreadable) { try await neither.resolver().resolve("https://spotify.link/AbC") }
        let toShow = FakeNetwork([(has("spotify.link/"), Reply("", finalURL: "https://open.spotify.com/show/3IM0lmZxpFAY7CwMuv9H4g"))])
        await expectThrows(.showLink) { try await toShow.resolver().resolve("https://spotify.link/AbC") }
    }

    @Test func resolveNetworkFailuresMapToNetwork() async {
        await expectThrows(.network) {
            try await FakeNetwork([(anyURL, Reply(error: URLError(.cannotConnectToHost)))]).resolver().resolve(appleLink)
        }
        await expectThrows(.network) {
            try await FakeNetwork([(anyURL, Reply("", status: 503))]).resolver().resolve(appleLink)
        }
        await expectThrows(.network) {
            try await FakeNetwork([(anyURL, Reply(error: URLError(.timedOut)))]).resolver().resolve(appleLink)
        }
        await expectThrows(.network) {
            try await FakeNetwork([(anyURL, Reply("", status: 429))]).resolver().resolve(appleLink)
        }
    }

    @Test func resolveOversizedFeedsAreAbandoned() async {
        let net = FakeNetwork([
            (has("itunes.apple.com/lookup"), Reply(lookupWithoutMeasles)),
            (has("podcasts.apple.com/"), Reply(Fixture.text("apple-episode.html"))),
            (has("feeds.simplecast.com"), Reply(feedWithMeasles, headers: ["Content-Length": String(21 * 1024 * 1024)])),
        ])
        await expectThrows(.episodeNotFound) { try await net.resolver().resolve(appleLink) }
    }

    @Test func podcastErrorMessage() {
        let expected: [(PodcastError, String)] = [
            (.showLink, "This is a link to a whole show. Paste a link to a single episode."),
            (.spotifyUnreadable, "Couldn't read this Spotify link. Check that it's a podcast episode."),
            (.showNotFound, "Couldn't find this show in a public podcast directory. Spotify-only shows can't be transcribed."),
            (.episodeNotFound, "Couldn't find this episode in the show's public feed."),
            (.subscribersOnly, "This episode is only available to subscribers, so it can't be transcribed."),
            (.network, "Couldn't reach the podcast service. Check your internet connection."),
            (.other, "Couldn't load this podcast link."),
        ]
        for (error, message) in expected { #expect(error.errorDescription == message) }
        #expect(PodcastError.showLink.localizedDescription == expected[0].1)
    }

    @Test func resolveASpotifyPageThat404sIsAnUnreadableLinkNotANetworkProblem() async {
        let net = FakeNetwork([(has("open.spotify.com/episode/"), Reply("Not found", status: 404))])
        await expectThrows(.spotifyUnreadable) { try await net.resolver().resolve(spotifyLink) }
    }

    @Test func resolveAnAppleEpisodePageThat404sIsEpisodeNotFound() async {
        let net = FakeNetwork([
            (has("itunes.apple.com/lookup"), Reply(lookupWithoutMeasles)),
            (has("podcasts.apple.com/"), Reply("Not found", status: 404)),
        ])
        await expectThrows(.episodeNotFound) { try await net.resolver().resolve(appleLink) }
    }

    // MARK: final-review fixes

    private static let twoShows = #"""
    {"resultCount":2,"results":[
      {"kind":"podcast","collectionId":111,"collectionName":"The Daily","feedUrl":"https://feeds.example.com/one"},
      {"kind":"podcast","collectionId":1200361736,"collectionName":"The Daily","feedUrl":"https://feeds.simplecast.com/Sl5CSM3S"}]}
    """#
    private static let otherShowLookup = #"""
    {"resultCount":2,"results":[
      {"wrapperType":"track","kind":"podcast","collectionId":111,"collectionName":"The Daily","feedUrl":"https://feeds.example.com/one"},
      {"kind":"podcast-episode","trackId":9,"trackName":"Something Else Entirely","releaseDate":"2026-11-23T08:00:00Z",
       "trackTimeMillis":1440000,"episodeUrl":"https://example.com/wrong-show.mp3"}]}
    """#

    @Test func resolveATitleMatchInALaterShowBeatsALengthMatchInAnEarlierOne() async throws {
        let net = FakeNetwork([
            (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search"), Reply(Self.twoShows)),
            (has("itunes.apple.com/lookup", "id=111"), Reply(Self.otherShowLookup)),
            (has("itunes.apple.com/lookup", "id=1200361736"), Reply(jsonData(lookup))),
        ])
        #expect(try await net.resolver().resolve(spotifyLink).mediaURL.absoluteString == measlesMP3)
    }

    @Test func resolveTheSameEpisodeInTheLookupAndTheFeedIsNotAmbiguous() async throws {
        let renamed = editedLookup { $0[1]["trackName"] = "Renamed on Apple" }
        let feed = Fixture.text("feed.xml").replacingOccurrences(of: "</channel>",
            with: "<item><title>Renamed in the feed</title><pubDate>Sun, 23 Nov 2026 10:45:00 GMT</pubDate><itunes:duration>1430</itunes:duration>"
                + "<enclosure url=\"\(measlesMP3.replacingOccurrences(of: "&", with: "&amp;"))\"/></item></channel>")
        let net = FakeNetwork([
            (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search"), Reply(Fixture.text("apple-search.json"))),
            (has("itunes.apple.com/lookup"), Reply(renamed)),
            (has("feeds.simplecast.com"), Reply(feed)),
        ])
        #expect(try await net.resolver().resolve(spotifyLink).mediaURL.absoluteString == measlesMP3)
    }

    @Test func resolveANonWebMediaAddressFromAFeedIsRefused() async {
        for bad in ["file:///etc/passwd", "concat:a|b", "javascript:alert(1)", "FILE:///etc/passwd", "https:///no-host.mp3", "ftp://x/a.mp3"] {
            let feed = feedWithMeasles.replacingOccurrences(of: "https://example.com/audio/measles.mp3", with: bad)
            let net = FakeNetwork([
                (has("itunes.apple.com/lookup"), Reply(lookupWithoutMeasles)),
                (has("podcasts.apple.com/"), Reply(Fixture.text("apple-episode.html"))),
                (has("feeds.simplecast.com"), Reply(feed)),
            ])
            await expectThrows(.episodeNotFound) { try await net.resolver().resolve(appleLink) }
        }
    }

    @Test func resolveNonWebMediaAddressFromTheAppleLookupIsRefused() async {
        for bad in ["file:///etc/passwd", "concat:a|b", "javascript:alert(1)"] {
            let data = editedLookup { $0[1]["episodeUrl"] = bad }
            let net = FakeNetwork([(has("itunes.apple.com/lookup"), Reply(data))])
            await expectThrows(.episodeNotFound) { try await net.resolver().resolve(appleLink) }
        }
    }

    @Test func resolveAnUppercaseHttpSchemeIsAccepted() async throws {
        let data = editedLookup { $0[1]["episodeUrl"] = "HTTPS://Example.com/a.mp3" }
        let net = FakeNetwork([(has("itunes.apple.com/lookup"), Reply(data))])
        #expect(try await net.resolver().resolve(appleLink).mediaURL.host?.lowercased() == "example.com")
    }

    // MARK: deferred minors

    @Test func resolveLosingTheConnectionDuringTheFeedStepIsANetworkProblem() async {
        await expectThrows(.network) { try await Self.olderApple(Reply(error: URLError(.networkConnectionLost))).resolver().resolve(appleLink) }
        await expectThrows(.network) { try await Self.olderApple(Reply(error: URLError(.timedOut))).resolver().resolve(appleLink) }
    }

    @Test func resolveAFeedHostAnsweringWithAnErrorStillMeansEpisodeNotFound() async {
        await expectThrows(.episodeNotFound) { try await Self.olderApple(Reply("", status: 500)).resolver().resolve(appleLink) }
    }

    @Test func resolveAFeedPastTheCapGivesUp() async {
        // The capped fetch hands back at most cap + 1 bytes; seeing cap + 1 means the feed is too big.
        let net = Self.olderApple(Reply(feedWithMeasles))
        let tooBig: PodcastResolver.FetchCapped = { request, cap in
            #expect(cap == 20 * 1024 * 1024)
            return (Data(repeating: 32, count: cap + 1),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        await expectThrows(.episodeNotFound) { try await net.resolver(fetchCapped: tooBig).resolve(appleLink) }
    }

    @Test func resolveAFeedExactlyAtTheCapIsStillRead() async throws {
        let net = Self.olderApple(Reply(feedWithMeasles))
        let padded = Data(feedWithMeasles.utf8) + Data(repeating: 32, count: 20 * 1024 * 1024 - Data(feedWithMeasles.utf8).count)
        let atCap: PodcastResolver.FetchCapped = { request, _ in
            (padded, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(padded.count == 20 * 1024 * 1024)
        let r = try await net.resolver(fetchCapped: atCap).resolve(appleLink)
        #expect(r.mediaURL.absoluteString == "https://example.com/audio/measles.mp3")
    }

    @Test func resolveAStreamedFeedUnderTheCapIsReadNormally() async throws {
        let r = try await Self.olderApple(Reply(feedWithMeasles)).resolver().resolve(appleLink)
        #expect(r.mediaURL.absoluteString == "https://example.com/audio/measles.mp3")
    }

    @Test func readCappedStopsPullingAfterCapPlusOneBytes() async throws {
        let pulled = Counter()
        let endless = AsyncStream<UInt8>(unfolding: { pulled.increment(); return 32 })
        let data = try await readCapped(endless, cap: 10)
        #expect(data.count == 11)
        #expect(pulled.value == 11)
        let small = try await readCapped(AsyncStream<UInt8> { c in c.yield(1); c.yield(2); c.finish() }, cap: 10)
        #expect(small == Data([1, 2]))
    }

    @Test func resolveAnOlderAppleEpisodeWithASameTitledRerunPicksTheOneFromItsDate() async throws {
        let feed = feedWithMeasles.replacingOccurrences(of: "</channel>",
            with: "<item><title>Measles Is Officially Back. What Now?</title><pubDate>Mon, 03 Mar 2025 10:00:00 GMT</pubDate>"
                + #"<enclosure url="https://example.com/audio/measles-2025.mp3"/></item></channel>"#)
        let r = try await Self.olderApple(Reply(feed)).resolver().resolve(appleLink)
        #expect(r.mediaURL.absoluteString == "https://example.com/audio/measles.mp3")
    }

    @Test func resolveAtMostThreeCandidateShowsAreLookedUp() async {
        let many = (1...5).map { #"{"kind":"podcast","collectionId":\#($0 * 10),"collectionName":"The Daily","feedUrl":"https://feeds.example.com/\#($0)"}"# }
        let search = #"{"resultCount":5,"results":[\#(many.joined(separator: ","))]}"#
        let net = FakeNetwork([
            (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search"), Reply(search)),
            (has("itunes.apple.com/lookup"), Reply(#"{"resultCount":0,"results":[]}"#)),
        ])
        await expectThrows(.episodeNotFound) { try await net.resolver().resolve(spotifyLink) }
        #expect(net.calls(containing: "itunes.apple.com/lookup") == 3)
    }

    @Test func resolveTwoEquallyGoodTitleMatchesFailInsteadOfGuessing() async {
        let two = editedLookup {
            var copy = $0[1]
            copy["trackId"] = 5
            copy["episodeUrl"] = "https://example.com/other.mp3"
            copy["releaseDate"] = "2026-11-23T12:00:00Z"
            $0.append(copy)
        }
        let net = FakeNetwork([
            (has("open.spotify.com/episode/"), Reply(Fixture.text("spotify-episode.html"))),
            (has("itunes.apple.com/search"), Reply(Fixture.text("apple-search.json"))),
            (has("itunes.apple.com/lookup"), Reply(two)),
        ])
        await expectThrows(.episodeNotFound) { try await net.resolver().resolve(spotifyLink) }
    }

    // MARK: short links

    @Test func expandShortLinkFollowsShortLinksAndLeavesOtherLinksAlone() async throws {
        let redirected = FakeNetwork([(has("spotify.link/"), Reply("", finalURL: "https://open.spotify.com/show/3IM0lmZxpFAY7CwMuv9H4g?si=1"))])
        #expect(try await redirected.resolver().expandShortLink("https://spotify.link/AbC") == "https://open.spotify.com/show/3IM0lmZxpFAY7CwMuv9H4g")
        let none = FakeNetwork([])
        #expect(try await none.resolver().expandShortLink(spotifyLink) == spotifyLink)
        #expect(none.calls.isEmpty)
        await expectThrows(.spotifyUnreadable) {
            try await FakeNetwork([(has("spotify.link/"), Reply("<html></html>"))]).resolver().expandShortLink("https://spotify.link/AbC")
        }
    }

    // The real redirect counting, driven through a URLProtocol stub instead of the network.

    private static func stubbedResolver() -> PodcastResolver {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RedirectStub.self]
        let session = URLSession(configuration: config)
        return PodcastResolver(fetch: { _ in fatalError("unused") }, fetchCapped: { _, _ in fatalError("unused") },
                               fetchLimited: PodcastResolver.redirectLimitedFetch(session: session), regions: ["us"])
    }

    @Test func shortLinksAreFollowedForAtMostFiveHops() async throws {
        // chain5-0 -> ... -> chain5-5 is five redirects, then the answer.
        let r = try await Self.stubbedResolver().expandShortLink("https://spotify.link/chain5-0")
        #expect(r == "https://open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u")
        #expect(RedirectStub.requests(to: "chain5") == 6)
        // Six redirects is one too many.
        await expectThrows(.spotifyUnreadable) { try await Self.stubbedResolver().expandShortLink("https://spotify.link/chain6-0") }
        #expect(RedirectStub.requests(to: "chain6") == 6)
    }

    @Test func aRedirectLoopGivesUpAtTheHopLimit() async {
        await expectThrows(.spotifyUnreadable) { try await Self.stubbedResolver().expandShortLink("https://spotify.link/loop") }
        #expect(RedirectStub.requests(to: "loop") == 6)
    }

    @Test func cancellationIsNotReportedAsANetworkProblem() async {
        let net = FakeNetwork([(anyURL, Reply(error: CancellationError()))])
        do { _ = try await net.resolver().resolve(appleLink); Issue.record("expected cancellation") }
        catch is CancellationError {} catch { Issue.record("got \(error)") }
    }

    @Test func linksThatAreNotPodcastLinksAreOther() async {
        let net = FakeNetwork([])
        await expectThrows(.other) { try await net.resolver().resolve("https://example.com/a.mp3") }
        #expect(net.calls.isEmpty)
    }

    private static func olderApple(_ feed: Reply) -> FakeNetwork {
        FakeNetwork([
            (has("itunes.apple.com/lookup"), Reply(lookupWithoutMeasles)),
            (has("podcasts.apple.com/"), Reply(Fixture.text("apple-episode.html"))),
            (has("feeds.simplecast.com"), feed),
        ])
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

/// Answers every request itself, whatever the host. `/chainN-K` redirects to `/chainN-(K+1)`
/// until K reaches N, where it answers 200 with a body naming the episode; `/loop`
/// redirects to itself forever. Requests are counted per chain name.
private final class RedirectStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var seen: [String] = []
    private static let lock = NSLock()
    static func requests(to chain: String) -> Int { lock.withLock { seen.filter { $0 == chain }.count } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let parts = url.lastPathComponent.split(separator: "-")
        let chain = String(parts[0])
        Self.lock.withLock { Self.seen.append(chain) }
        let length = chain.hasPrefix("chain") ? Int(chain.dropFirst(5))! : Int.max
        let hop = parts.count > 1 ? Int(parts[1])! : 0
        let next: String? = chain == "loop" ? "https://spotify.link/loop" : hop < length ? "https://spotify.link/\(chain)-\(hop + 1)" : nil
        guard let next else {
            // The end of the chain: a page whose body names the episode.
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("https://open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": next])!
        client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: next)!), redirectResponse: response)
        // If the client refuses the redirect, this 3xx is the answer it gets; if it
        // follows, this protocol instance has been stopped and these are ignored.
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}
