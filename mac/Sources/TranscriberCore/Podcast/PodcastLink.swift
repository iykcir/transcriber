import Foundation

// Classifies Spotify and Apple Podcasts links.

public enum PodcastLinkKind: Equatable, Sendable {
    case spotify(episodeId: String)
    case apple(showId: String, episodeId: String, country: String)
    case spotifyShort
    case spotifyShow
    case appleShow
}

nonisolated(unsafe) private let spotifyURI = /\Aspotify:episode:([A-Za-z0-9]{22})\z/
nonisolated(unsafe) private let spotifyPath = /\A(?:\/intl-[a-z-]+)?\/(episode|show)\/([A-Za-z0-9]{22})\/?\z/.ignoresCase()
nonisolated(unsafe) private let appleShowPath = /\/id(\d+)\/?\z/
nonisolated(unsafe) private let digits = /\A\d+\z/
nonisolated(unsafe) private let countryCode = /\A[a-z]{2}\z/.ignoresCase()

/// Classifies Spotify and Apple Podcasts links; nil for anything else.
public func podcastLinkKind(_ url: String) -> PodcastLinkKind? {
    let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
    if let uri = trimmed.wholeMatch(of: spotifyURI) { return .spotify(episodeId: String(uri.1)) }
    guard let u = URL(string: url), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let host = u.host?.lowercased() else { return nil }
    if host == "spotify.link" { return .spotifyShort }
    if host == "open.spotify.com" {
        guard let m = u.path.wholeMatch(of: spotifyPath) else { return nil }
        return m.1.lowercased() == "episode" ? .spotify(episodeId: String(m.2)) : .spotifyShow
    }
    if host == "podcasts.apple.com" {
        guard let show = u.path.firstMatch(of: appleShowPath) else { return nil }
        let episodeId = URLComponents(url: u, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "i" }?.value
        guard let episodeId, episodeId.wholeMatch(of: digits) != nil else { return .appleShow }
        let first = u.path.split(separator: "/").first.map(String.init) ?? ""
        let country = first.wholeMatch(of: countryCode) != nil ? first.lowercased() : "us"
        return .apple(showId: String(show.1), episodeId: episodeId, country: country)
    }
    return nil
}
