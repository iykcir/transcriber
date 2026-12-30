import Foundation

// Pure parsers and the episode matcher. No XML library: feeds in the wild are
// often malformed, so the extractor is as tolerant as the Electron app's.

struct Episode: Equatable {
    var title: String
    var date: Date?
    var durationSec: Double?
    var mediaURL: String?
    /// Apple's id, set only for episodes from a lookup.
    var trackId: String?
    /// The show an episode was found under; set while weighing candidates.
    var show: String

    init(title: String, date: Date? = nil, durationSec: Double? = nil, mediaURL: String? = nil,
         trackId: String? = nil, show: String = "") {
        self.title = title; self.date = date; self.durationSec = durationSec
        self.mediaURL = mediaURL; self.trackId = trackId; self.show = show
    }
}

struct EpisodeTarget: Equatable {
    var title: String
    var date: Date?
    var durationSec: Double?
}

struct SpotifyEpisodePage: Equatable {
    var title: String
    var show: String
    var date: Date?
    var durationSec: Double?

    var target: EpisodeTarget { EpisodeTarget(title: title, date: date, durationSec: durationSec) }
}

struct AppleLookup {
    var show: String
    var feedURL: String?
    var episodes: [Episode]
}

private let day: TimeInterval = 86400

// Declared once: the feed extractor runs over feeds of up to 20 MB.
nonisolated(unsafe) private let entityPattern = /&(#x[0-9a-f]+|#\d+|[a-z]+);/.ignoresCase()
nonisolated(unsafe) private let attributePattern = /([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/
nonisolated(unsafe) private let metaTagPattern = /<meta\b[^>]*>/.ignoresCase()
nonisolated(unsafe) private let ldJSONPattern = /<script\b[^>]*application\/ld\+json[^>]*>([\s\S]*?)<\/script>/.ignoresCase()
nonisolated(unsafe) private let numberPart = /\A\d+(?:\.\d+)?\z/
nonisolated(unsafe) private let isoDuration = /\APT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?\z/
nonisolated(unsafe) private let cdataPattern = /<!\[CDATA\[([\s\S]*?)\]\]>/
nonisolated(unsafe) private let nonWordPattern = /[^\p{L}\p{N}]+/

private let namedEntities = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]

func decodeEntities(_ s: String) -> String {
    s.replacing(entityPattern) { m in
        let code = String(m.1)
        if code.hasPrefix("#") {
            let hex = code.dropFirst().first?.lowercased() == "x"
            let n = hex ? UInt32(code.dropFirst(2), radix: 16) : UInt32(code.dropFirst(), radix: 10)
            if let n, n > 0, let scalar = Unicode.Scalar(n) { return String(Character(scalar)) }
            return String(m.0)
        }
        return namedEntities[code.lowercased()] ?? String(m.0)
    }
}

/// Attributes of a single tag, e.g. `<meta property="x" content="y">`. Keys are lowercased.
func tagAttributes(_ tag: String) -> [String: String] {
    var attrs: [String: String] = [:]
    for m in tag.matches(of: attributePattern) {
        attrs[m.1.lowercased()] = decodeEntities(String(m.2 ?? m.3 ?? ""))
    }
    return attrs
}

/// Content of the `<meta>` whose property or name is `key`, or nil.
private func metaContent(_ html: String, _ key: String) -> String? {
    for m in html.matches(of: metaTagPattern) {
        let a = tagAttributes(String(m.0))
        if a["property"] == key || a["name"] == key, let content = a["content"] {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    return nil
}

// MARK: dates and durations

nonisolated(unsafe) private let isoFormatters: [ISO8601DateFormatter] = {
    let plain = ISO8601DateFormatter()
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let dateOnly = ISO8601DateFormatter()
    dateOnly.formatOptions = [.withFullDate]
    return [plain, fractional, dateOnly]
}()

private let rfc2822Formatters: [DateFormatter] = [
    "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, dd MMM yyyy HH:mm Z",
    "EEE, dd MMM yyyy HH:mm zzz", "dd MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss zzz",
].map { format in
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = format
    return f
}

private let monthNumbers = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                             "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
private let zoneHours = ["gmt": 0, "ut": 0, "utc": 0, "z": 0, "est": -5, "edt": -4, "cst": -6,
                         "cdt": -5, "mst": -7, "mdt": -6, "pst": -8, "pdt": -7]

/// "Fri, 01 Mar 2024 10:45:00 GMT" and its common variants. Feeds hold thousands of
/// these and DateFormatter takes ~0.2 ms each, so the usual shape is read by hand.
private func parseRFC2822Fast(_ s: String) -> Date? {
    var tokens = s.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" })
    if let first = tokens.first, first.first?.isLetter == true, tokens.count > 1, tokens[1].first?.isNumber == true {
        tokens.removeFirst() // the day of the week
    }
    guard tokens.count >= 4, let day = Int(tokens[0]), (1...31).contains(day),
          let month = monthNumbers[tokens[1].prefix(3).lowercased()],
          var year = Int(tokens[2]) else { return nil }
    if tokens[2].count <= 2 { year += year < 50 ? 2000 : 1900 }
    let clock = tokens[3].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
    guard (2...3).contains(clock.count), let hour = clock[0], let minute = clock[1],
          let second = clock.count == 3 ? clock[2] : 0,
          hour < 24, minute < 60, second < 61 else { return nil }
    var offset = 0
    if tokens.count >= 5 {
        let zone = tokens[4]
        if let hours = zoneHours[zone.lowercased()] {
            offset = hours * 3600
        } else if zone.count == 5, let sign = zone.first, sign == "+" || sign == "-",
                  let hh = Int(zone.dropFirst().prefix(2)), let mm = Int(zone.suffix(2)), mm < 60 {
            offset = (sign == "-" ? -1 : 1) * (hh * 3600 + mm * 60)
        } else {
            return nil
        }
    }
    // Days since 1970-01-01 (Howard Hinnant's days-from-civil).
    let y = month <= 2 ? year - 1 : year
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    let days = era * 146097 + doe - 719468
    return Date(timeIntervalSince1970: TimeInterval(days * 86400 + hour * 3600 + minute * 60 + second - offset))
}

/// ISO 8601 (as Apple and Spotify give) or RFC 2822 (as feeds give); nil otherwise.
func parseDate(_ s: String?) -> Date? {
    guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
    if let d = parseRFC2822Fast(s) { return d }
    for f in isoFormatters { if let d = f.date(from: s) { return d } }
    for f in rfc2822Formatters { if let d = f.date(from: s) { return d } }
    return nil
}

/// Seconds from "1430", "25:00" or "1:02:03"; nil otherwise.
func parseDuration(_ s: String?) -> Double? {
    guard let s else { return nil }
    let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count), parts.allSatisfy({ $0.wholeMatch(of: numberPart) != nil }) else { return nil }
    return parts.reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
}

/// Seconds from an ISO 8601 duration such as "PT23M50S" or "PT1H2M3S"; nil otherwise.
private func parseIsoDuration(_ s: Any?) -> Double? {
    guard let s = s as? String,
          let m = s.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(of: isoDuration),
          m.1 != nil || m.2 != nil || m.3 != nil else { return nil }
    return (Double(m.1 ?? "0") ?? 0) * 3600 + (Double(m.2 ?? "0") ?? 0) * 60 + (Double(m.3 ?? "0") ?? 0)
}

// MARK: pages and directory responses

func parseSpotifyEpisodePage(_ html: String) -> SpotifyEpisodePage? {
    let title = metaContent(html, "og:title")
    let description = metaContent(html, "og:description") ?? ""
    let show = (description.components(separatedBy: " · ").first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard let title, !title.isEmpty, !show.isEmpty, description.contains(" · ") else { return nil }
    return SpotifyEpisodePage(title: title, show: show,
                              date: parseDate(metaContent(html, "music:release_date")),
                              durationSec: parseDuration(metaContent(html, "music:duration")))
}

func parseAppleEpisodePage(_ html: String) -> EpisodeTarget? {
    var episode: [String: Any]?
    for m in html.matches(of: ldJSONPattern) {
        if let data = String(m.1).data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           json["@type"] as? String == "PodcastEpisode" {
            episode = json
            break
        }
    }
    let named = (episode?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let title = (named?.isEmpty == false ? named : nil) ?? metaContent(html, "og:title"), !title.isEmpty else { return nil }
    return EpisodeTarget(title: decodeEntities(title),
                         date: parseDate(episode?["datePublished"] as? String),
                         durationSec: parseIsoDuration(episode?["duration"]))
}

private func jsonString(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    if let n = value as? NSNumber { return String(n.int64Value) }
    return nil
}

/// `json` is a parsed iTunes lookup response.
func parseAppleLookup(_ json: Any?) -> AppleLookup {
    let results = ((json as? [String: Any])?["results"] as? [[String: Any]]) ?? []
    let showRow = results.first { $0["kind"] as? String == "podcast" }
        ?? results.first { ($0["collectionName"] as? String)?.isEmpty == false }
    let episodes: [Episode] = results.compactMap { r in
        guard r["kind"] as? String == "podcast-episode", let title = r["trackName"] as? String else { return nil }
        let url = r["episodeUrl"] as? String
        return Episode(
            title: title,
            date: parseDate(r["releaseDate"] as? String),
            durationSec: (r["trackTimeMillis"] as? NSNumber).map { ($0.doubleValue / 1000).rounded() },
            mediaURL: url?.isEmpty == false ? url : nil,
            trackId: jsonString(r["trackId"]) ?? "")
    }
    return AppleLookup(show: showRow?["collectionName"] as? String ?? "",
                       feedURL: showRow?["feedUrl"] as? String,
                       episodes: episodes)
}

// MARK: RSS

// The extractor scans bytes rather than running regexes: the engine needs about
// ten seconds for a 20 MB feed, this needs a fraction of one. It matches what
// `<name\b[^>]*>([\s\S]*?)</name>` would, ASCII case-insensitively.

private func lowerASCII(_ b: UInt8) -> UInt8 { (65...90).contains(b) ? b + 32 : b }

private func isWordByte(_ b: UInt8) -> Bool {
    (48...57).contains(b) || (65...90).contains(b) || (97...122).contains(b) || b == 95 || b >= 128
}

/// True if `bytes` at `i` starts with `needle` (lowercase ASCII), ignoring case.
private func hasPrefix(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int, _ needle: [UInt8]) -> Bool {
    guard i + needle.count <= bytes.count else { return false }
    for k in 0..<needle.count where lowerASCII(bytes[i + k]) != needle[k] { return false }
    return true
}

private func index(of byte: UInt8, in bytes: UnsafeBufferPointer<UInt8>, from: Int) -> Int? {
    var i = from
    while i < bytes.count { if bytes[i] == byte { return i }; i += 1 }
    return nil
}

/// The first start tag at or after `from` whose name is `open` (`<name`, lowercase),
/// including its `>`.
private func startTag(in bytes: UnsafeBufferPointer<UInt8>, open: [UInt8], from: Int) -> Range<Int>? {
    var i = from
    while let lt = index(of: 60, in: bytes, from: i) {
        i = lt + 1
        guard hasPrefix(bytes, at: lt, open) else { continue }
        let afterName = lt + open.count
        if afterName < bytes.count, isWordByte(bytes[afterName]) { continue }
        guard let gt = index(of: 62, in: bytes, from: afterName) else { return nil }
        return lt..<gt + 1
    }
    return nil
}

/// The first element at or after `from`: its start tag, its content (up to the
/// first `close`, `</name>` in lowercase) and where to resume.
private func element(in bytes: UnsafeBufferPointer<UInt8>, open: [UInt8], close: [UInt8], from: Int)
    -> (tag: Range<Int>, content: Range<Int>, next: Int)? {
    guard let tag = startTag(in: bytes, open: open, from: from) else { return nil }
    var j = tag.upperBound
    while let lt = index(of: 60, in: bytes, from: j) {
        if hasPrefix(bytes, at: lt, close) { return (tag, tag.upperBound..<lt, lt + close.count) }
        j = lt + 1
    }
    return nil // no closing tag after the first start tag means none after a later one either
}

private func string(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> String {
    String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)
}

/// Text of the first element `name`, CDATA unwrapped and decoded.
private func elementText(_ bytes: UnsafeBufferPointer<UInt8>, _ name: String) -> String? {
    let lower = Array(name.lowercased().utf8)
    guard let e = element(in: bytes, open: [60] + lower, close: [60, 47] + lower + [62], from: 0) else { return nil }
    let raw = string(bytes, e.content).replacing(cdataPattern) { String($0.1) }
    return decodeEntities(raw).trimmingCharacters(in: .whitespacesAndNewlines)
}

func parseRssItems(_ xml: String) -> [Episode] {
    var items: [Episode] = []
    let all = ContiguousArray(xml.utf8)
    all.withUnsafeBufferPointer { bytes in
        var from = 0
        while let item = element(in: bytes, open: Array("<item".utf8), close: Array("</item>".utf8), from: from) {
            from = item.next
            let body = UnsafeBufferPointer(rebasing: bytes[item.content])
            let enclosure = startTag(in: body, open: Array("<enclosure".utf8), from: 0)
            let url = enclosure.flatMap { tagAttributes(string(body, $0))["url"] }
            items.append(Episode(
                title: elementText(body, "title") ?? "",
                date: parseDate(elementText(body, "pubDate")),
                durationSec: parseDuration(elementText(body, "itunes:duration")),
                mediaURL: url?.isEmpty == false ? url : nil))
        }
    }
    return items
}

// MARK: matching

func normalizeTitle(_ s: String) -> String {
    // Some feeds encode entities twice (`&amp;amp;`), so decode until stable.
    var text = s
    for _ in 0..<3 {
        let next = decodeEntities(text)
        if next == text { break }
        text = next
    }
    return text.precomposedStringWithCompatibilityMapping
        .lowercased()
        .map { "‘’‚‛′".contains($0) ? "'" : "“”„‟″".contains($0) ? "\"" : String($0) }.joined()
        .replacing(nonWordPattern, with: " ")
        .trimmingCharacters(in: .whitespaces)
}

/// Episodes with the target's title, and those of them within 2 days of it.
func titleMatches(_ target: EpisodeTarget, _ episodes: [Episode]) -> (sameTitle: Bool, near: [Episode]) {
    let want = normalizeTitle(target.title)
    let same = episodes.filter { normalizeTitle($0.title) == want }
    let near = same.filter { e in
        guard let a = e.date, let b = target.date else { return true }
        return abs(a.timeIntervalSince(b)) <= 2 * day
    }
    return (!same.isEmpty, near)
}

/// Episodes within a day of the target with nearly the same length.
func lengthMatches(_ target: EpisodeTarget, _ episodes: [Episode]) -> [Episode] {
    guard let date = target.date, let length = target.durationSec else { return [] }
    let tolerance = max(length * 0.05, 30)
    return episodes.filter { e in
        guard let d = e.date, let l = e.durationSec else { return false }
        return abs(d.timeIntervalSince(date)) <= day && abs(l - length) <= tolerance
    }
}

/// The episode that confidently matches `target`, or nil if none does or
/// several do. Never guesses between equally good candidates.
func matchEpisode(_ target: EpisodeTarget, _ episodes: [Episode]) -> Episode? {
    let byTitle = titleMatches(target, episodes)
    if byTitle.sameTitle { return byTitle.near.count == 1 ? byTitle.near[0] : nil }
    let close = lengthMatches(target, episodes)
    return close.count == 1 ? close[0] : nil
}
