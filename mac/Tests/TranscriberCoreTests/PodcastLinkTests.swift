import Testing
@testable import TranscriberCore

// Ports the podcastLinkKind cases from test/ui-logic.test.js.
@Suite struct PodcastLinkTests {
    @Test func spotifyEpisodeForms() {
        let want = PodcastLinkKind.spotify(episodeId: "4ZDqaBObIEQr68g4oXT15u")
        #expect(podcastLinkKind("https://open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u") == want)
        #expect(podcastLinkKind("https://open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u?si=abc123") == want)
        #expect(podcastLinkKind("https://open.spotify.com/intl-de/episode/4ZDqaBObIEQr68g4oXT15u") == want)
        #expect(podcastLinkKind("spotify:episode:4ZDqaBObIEQr68g4oXT15u") == want)
    }

    @Test func appleEpisodeForms() {
        #expect(podcastLinkKind("https://podcasts.apple.com/us/podcast/the-daily/id1200361736?i=1000803574143")
            == .apple(showId: "1200361736", episodeId: "1000803574143", country: "us"))
        #expect(podcastLinkKind("https://podcasts.apple.com/GB/podcast/id1200361736?i=1000803574143")
            == .apple(showId: "1200361736", episodeId: "1000803574143", country: "gb"))
        #expect(podcastLinkKind("https://podcasts.apple.com/podcast/id1200361736?i=1000803574143")
            == .apple(showId: "1200361736", episodeId: "1000803574143", country: "us"))
    }

    @Test func showAndShortLinks() {
        #expect(podcastLinkKind("https://open.spotify.com/show/3IM0lmZxpFAY7CwMuv9H4g") == .spotifyShow)
        #expect(podcastLinkKind("https://podcasts.apple.com/us/podcast/the-daily/id1200361736") == .appleShow)
        #expect(podcastLinkKind("https://spotify.link/AbCdEf123") == .spotifyShort)
    }

    @Test func everythingElseIsNil() {
        for u in ["https://www.youtube.com/watch?v=x", "https://example.com/a.mp3",
                  "https://open.spotify.com/track/4ZDqaBObIEQr68g4oXT15u", "not a url", ""] {
            #expect(podcastLinkKind(u) == nil, "\(u)")
        }
    }
}
