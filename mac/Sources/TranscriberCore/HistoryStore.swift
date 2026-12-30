import Foundation

// Recent transcripts, persisted as one JSON array in the user data folder.
// Port of src/history.js; reads and writes the same history.json as the
// Electron app, keeping any keys it doesn't know about.

public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var fileName: String
    public var source: String
    /// Epoch milliseconds.
    public var createdAt: Int64
    public var text: String
    public var summaries: Summaries

    public init(id: String, name: String, fileName: String, source: String,
                createdAt: Int64, text: String, summaries: Summaries = Summaries()) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.source = source
        self.createdAt = createdAt
        self.text = text
        self.summaries = summaries
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, fileName, source, createdAt, text, summaries, summary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        fileName = try c.decode(String.self, forKey: .fileName)
        source = try c.decode(String.self, forKey: .source)
        createdAt = try c.decode(Int64.self, forKey: .createdAt)
        text = try c.decode(String.self, forKey: .text)
        if let s = try c.decodeIfPresent(Summaries.self, forKey: .summaries) {
            summaries = s
        } else if let legacy = try c.decodeIfPresent(Summary.self, forKey: .summary) {
            summaries = Summaries(overview: legacy)
        } else {
            summaries = Summaries()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(fileName, forKey: .fileName)
        try c.encode(source, forKey: .source)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(text, forKey: .text)
        if !summaries.isEmpty { try c.encode(summaries, forKey: .summaries) }
    }
}

/// A list-view row: the entry without its text or summaries.
public struct HistorySummary: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var fileName: String
    public var source: String
    public var createdAt: Int64
    public var chars: Int
    public var words: Int

    public init(id: String, name: String, fileName: String, source: String,
                createdAt: Int64, chars: Int, words: Int) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.source = source
        self.createdAt = createdAt
        self.chars = chars
        self.words = words
    }
}

public final class HistoryStore: @unchecked Sendable {
    private typealias Raw = [String: Any]

    private let fileURL: URL
    private let limit: Int
    private let now: @Sendable () -> Int64
    private let lock = NSLock()

    public init(
        fileURL: URL,
        limit: Int = 25,
        now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) {
        self.fileURL = fileURL
        self.limit = limit
        self.now = now
    }

    // MARK: Public API

    /// Newest first.
    public func list() -> [HistorySummary] {
        locked {
            read().compactMap { raw in
                guard let e = Self.decode(raw) else { return nil }
                return HistorySummary(
                    id: e.id, name: e.name, fileName: e.fileName, source: e.source,
                    createdAt: e.createdAt, chars: e.text.utf16.count, words: countWords(e.text))
            }
        }
    }

    public func get(_ id: String) -> HistoryEntry? {
        locked { read().first { $0["id"] as? String == id }.flatMap(Self.decode) }
    }

    /// Returns nil when the entry could not be saved.
    @discardableResult
    public func add(name: String, fileName: String, source: String, text: String) -> String? {
        locked {
            let id = UUID().uuidString.lowercased()
            let raw: Raw = [
                "id": id, "name": name, "fileName": fileName, "source": source,
                "createdAt": now(), "text": text,
            ]
            return write(Array(([raw] + read()).prefix(limit))) ? id : nil
        }
    }

    /// Only the text is editable (transcript edits, translations).
    @discardableResult
    public func update(_ id: String, text: String) -> Bool {
        locked {
            var entries = read()
            guard let i = entries.firstIndex(where: { $0["id"] as? String == id }) else { return false }
            entries[i]["text"] = text
            return write(entries)
        }
    }

    /// Sets (or, with nil, removes) one kind; the other kind is kept.
    @discardableResult
    public func updateSummary(_ id: String, kind: SummaryKind, summary: Summary?) -> Bool {
        locked {
            var entries = read()
            guard let i = entries.firstIndex(where: { $0["id"] as? String == id }),
                  let entry = Self.decode(entries[i]) else { return false }
            var summaries = entry.summaries
            summaries[kind] = summary
            entries[i].removeValue(forKey: "summary")
            if summaries.isEmpty {
                entries[i].removeValue(forKey: "summaries")
            } else if let obj = Self.jsonObject(summaries) {
                entries[i]["summaries"] = obj
            } else {
                return false
            }
            return write(entries)
        }
    }

    @discardableResult
    public func remove(_ id: String) -> Bool {
        locked { write(read().filter { $0["id"] as? String != id }) }
    }

    @discardableResult
    public func clear() -> Bool {
        locked { write([]) }
    }

    // MARK: Internals

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Raw dictionaries, so keys this app doesn't model survive a rewrite.
    private func read() -> [Raw] {
        guard let data = try? Data(contentsOf: fileURL),
              let json = try? JSONSerialization.jsonObject(with: data),
              let array = json as? [Any] else { return [] }
        return array.compactMap { $0 as? Raw }
    }

    /// Returns false when nothing was persisted.
    private func write(_ entries: [Raw]) -> Bool {
        let tmp = URL(fileURLWithPath: fileURL.path + ".tmp")
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(
                withJSONObject: entries, options: [.withoutEscapingSlashes])
            // Write-then-rename so a crash mid-write can't leave a truncated file.
            try data.write(to: tmp)
            if rename(tmp.path, fileURL.path) != 0 {
                throw CocoaError(.fileWriteUnknown)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    private static func decode(_ raw: Raw) -> HistoryEntry? {
        guard let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        return try? JSONDecoder().decode(HistoryEntry.self, from: data)
    }

    private static func jsonObject(_ value: some Encodable) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }
}
