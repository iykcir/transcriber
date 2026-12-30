// Summary shapes as saved in history.json by the Electron app
// (see normalizeSummary in src/summarize.js and src/history.js).

public enum SummaryKind: String, Codable, Sendable {
    case overview, notes
}

public struct SummaryTopic: Codable, Equatable, Sendable {
    public var title: String
    public var startSec: Double?
    public var points: [String]?

    public init(title: String, startSec: Double? = nil, points: [String]? = nil) {
        self.title = title
        self.startSec = startSec
        self.points = points
    }

    private enum CodingKeys: String, CodingKey { case title, startSec, points }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        // Electron writes an explicit null when a topic has no start time.
        try c.encode(startSec, forKey: .startSec)
        try c.encodeIfPresent(points, forKey: .points)
    }
}

public struct Summary: Codable, Equatable, Sendable {
    public var kind: SummaryKind
    public var overview: String
    public var topics: [SummaryTopic]
    /// Epoch milliseconds.
    public var createdAt: Int64

    public init(kind: SummaryKind, overview: String, topics: [SummaryTopic], createdAt: Int64) {
        self.kind = kind
        self.overview = overview
        self.topics = topics
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey { case kind, overview, topics, createdAt }

    /// Summaries saved before the notes feature have no `kind`: they are overviews.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(SummaryKind.self, forKey: .kind) ?? .overview
        overview = try c.decode(String.self, forKey: .overview)
        topics = try c.decodeIfPresent([SummaryTopic].self, forKey: .topics) ?? []
        createdAt = try c.decode(Int64.self, forKey: .createdAt)
    }
}

public struct Summaries: Codable, Equatable, Sendable {
    public var overview: Summary?
    public var notes: Summary?

    public init(overview: Summary? = nil, notes: Summary? = nil) {
        self.overview = overview
        self.notes = notes
    }

    public var isEmpty: Bool { overview == nil && notes == nil }

    public subscript(kind: SummaryKind) -> Summary? {
        get {
            switch kind {
            case .overview: overview
            case .notes: notes
            }
        }
        set {
            switch kind {
            case .overview: overview = newValue
            case .notes: notes = newValue
            }
        }
    }
}
