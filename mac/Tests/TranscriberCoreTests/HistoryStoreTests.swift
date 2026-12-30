import Testing
import Foundation
@testable import TranscriberCore

private func tmpFile() -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hist-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("history.json")
}

private func makeStore(_ file: URL = tmpFile(), limit: Int = 25) -> HistoryStore {
    HistoryStore(fileURL: file, limit: limit)
}

@discardableResult private func add(_ store: HistoryStore, _ n: Int) -> String {
    store.add(name: "Talk \(n).mp3", fileName: "Talk \(n)", source: "/x/\(n).mp3", text: "text \(n)")!
}

private let ov = Summary(kind: .overview, overview: "O.", topics: [], createdAt: 1)
private let notes = Summary(
    kind: .notes, overview: "N.",
    topics: [SummaryTopic(title: "T", startSec: nil, points: ["p"])], createdAt: 2)

private func rawEntries(_ file: URL) throws -> [[String: Any]] {
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
    return try #require(json as? [[String: Any]])
}

@Suite struct HistoryStoreTests {
    @Test func addReturnsIdListNewestFirstOmitsText() {
        let counter = Counter(1000)
        let store = HistoryStore(fileURL: tmpFile(), now: { counter.next() })
        let a = add(store, 1)
        let b = add(store, 2)
        #expect(a != b)
        #expect(a == a.lowercased())
        let list = store.list()
        #expect(list.map(\.name) == ["Talk 2.mp3", "Talk 1.mp3"])
        #expect(list[0].chars == "text 2".count)
        #expect(list[0].words == 2)
        #expect(list[0].createdAt == 1001)
        #expect(store.get(a)?.text == "text 1")
        #expect(store.get(a)?.fileName == "Talk 1")
    }

    @Test func persistsAcrossStoreInstances() {
        let file = tmpFile()
        let id = add(makeStore(file), 1)
        #expect(makeStore(file).get(id)?.text == "text 1")
    }

    @Test func keepsOnlyNewestLimitEntries() {
        let store = makeStore(limit: 3)
        for i in 1...5 { add(store, i) }
        #expect(store.list().map(\.name) == ["Talk 5.mp3", "Talk 4.mp3", "Talk 3.mp3"])
    }

    @Test func updateChangesTextOnlyRemoveAndClearWork() {
        let store = makeStore()
        let id = add(store, 1)
        #expect(store.update(id, text: "edited"))
        #expect(store.get(id)?.text == "edited")
        #expect(store.get(id)?.name == "Talk 1.mp3")
        #expect(store.list()[0].chars == 6)
        #expect(!store.update("nope", text: "x"))
        add(store, 2)
        store.remove(id)
        #expect(store.get(id) == nil)
        #expect(store.list().count == 1)
        store.clear()
        #expect(store.list().isEmpty)
    }

    @Test func missingOrCorruptFileReadsAsEmptyAndRecovers() throws {
        let file = tmpFile()
        #expect(makeStore(file).list().isEmpty)
        try "{not json".write(to: file, atomically: true, encoding: .utf8)
        let store = makeStore(file)
        #expect(store.list().isEmpty)
        add(store, 1)
        #expect(makeStore(file).list().count == 1)
    }

    @Test func getReturnsEmptySummariesForNewEntry() {
        let store = makeStore()
        let id = add(store, 1)
        #expect(store.get(id)?.summaries == Summaries())
    }

    @Test func updateSummarySetsOneKindAndLeavesOtherAlone() {
        let store = makeStore()
        let id = add(store, 1)
        #expect(store.updateSummary(id, kind: .overview, summary: ov))
        store.updateSummary(id, kind: .notes, summary: notes)
        #expect(store.get(id)?.summaries == Summaries(overview: ov, notes: notes))
        #expect(store.get(id)?.text == "text 1")
        store.updateSummary(id, kind: .notes, summary: nil)
        #expect(store.get(id)?.summaries == Summaries(overview: ov))
    }

    @Test func legacySummaryReadsAsOverviewAndSurvivesAddingNotes() throws {
        let file = tmpFile()
        let legacy = #"{"overview":"Old.","topics":[],"createdAt":0}"#
        try """
        [{"id":"x","name":"n","fileName":"n","source":"s","createdAt":0,"text":"t","summary":\(legacy)}]
        """.write(to: file, atomically: true, encoding: .utf8)
        let store = makeStore(file)
        let old = Summary(kind: .overview, overview: "Old.", topics: [], createdAt: 0)
        #expect(store.get("x")?.summaries == Summaries(overview: old))
        store.updateSummary("x", kind: .notes, summary: notes)
        #expect(store.get("x")?.summaries == Summaries(overview: old, notes: notes))
        let raw = try rawEntries(file)
        #expect(raw[0]["summary"] == nil)
        #expect(raw[0]["summaries"] != nil)
    }

    @Test func clearingLastSummaryDropsTheKey() throws {
        let file = tmpFile()
        let store = makeStore(file)
        let id = add(store, 1)
        store.updateSummary(id, kind: .overview, summary: ov)
        store.updateSummary(id, kind: .overview, summary: nil)
        #expect(try rawEntries(file)[0]["summaries"] == nil)
    }

    @Test func listOmitsSummaries() {
        let store = makeStore()
        let id = add(store, 1)
        store.updateSummary(id, kind: .notes, summary: notes)
        #expect(store.list().count == 1)
    }

    @Test func updateSummaryOnMissingIdReturnsFalse() {
        #expect(!makeStore().updateSummary("nope", kind: .overview, summary: ov))
    }

    @Test func failedWriteReportsFailureAndLeavesNoTmpFile() throws {
        // The target's parent is a regular file, so nothing can be written.
        let blocker = tmpFile().deletingLastPathComponent().appendingPathComponent("blocker")
        try "x".write(to: blocker, atomically: true, encoding: .utf8)
        let file = blocker.appendingPathComponent("history.json")
        let store = makeStore(file)
        #expect(store.add(name: "n", fileName: "n", source: "s", text: "t") == nil)
        #expect(!store.update("x", text: "y"))
        #expect(!store.remove("x"))
        #expect(!FileManager.default.fileExists(atPath: file.path + ".tmp"))

        // Existing entry: update/updateSummary fail when the rename can't happen.
        let good = tmpFile()
        let s2 = makeStore(good)
        let id = try #require(s2.add(name: "n", fileName: "n", source: "s", text: "t"))
        try FileManager.default.removeItem(at: good)
        try FileManager.default.createDirectory(at: good, withIntermediateDirectories: false)
        try "x".write(to: good.appendingPathComponent("keep"), atomically: true, encoding: .utf8)
        #expect(!s2.update(id, text: "z"))
        #expect(!FileManager.default.fileExists(atPath: good.path + ".tmp"))
    }

    @Test func readsElectronHistoryFile() throws {
        let fixture = try #require(Bundle.module.url(
            forResource: "electron-history", withExtension: "json", subdirectory: "Fixtures"))
        let file = tmpFile()
        try FileManager.default.copyItem(at: fixture, to: file)
        let store = makeStore(file)

        let list = store.list()
        #expect(list.map(\.name) == ["Standup.m4a", "Lecture 2.mp3", "Talk 1.mp3"])
        #expect(list.map(\.chars) == [18, 72, 30])
        #expect(list.map(\.words) == [4, 8, 6])
        #expect(list[1].createdAt == 1761500000000)

        let lecture = try #require(store.get("bbbbbbbb-2222-4222-8222-000000000002"))
        #expect(lecture.text.hasSuffix("Today we cover caching."))
        #expect(lecture.summaries.overview?.kind == .overview)
        #expect(lecture.summaries.overview?.topics.first?.points == nil)
        let n = try #require(lecture.summaries.notes)
        #expect(n.kind == .notes)
        #expect(n.topics[0].points == ["Welcome", "Scope"])
        #expect(n.topics[1].startSec == nil)
        #expect(n.topics[1].points == ["Why cache"])

        let talk = try #require(store.get("aaaaaaaa-1111-4111-8111-000000000001"))
        #expect(talk.summaries.overview?.kind == .overview)
        #expect(talk.summaries.overview?.overview == "A short talk.")
        #expect(talk.summaries.notes == nil)

        let bare = try #require(store.get("cccccccc-3333-4333-8333-000000000003"))
        #expect(bare.summaries == Summaries())

        let newId = add(store, 9)
        store.updateSummary(newId, kind: .overview, summary: ov)
        let raw = try rawEntries(file)
        #expect(raw.count == 4)
        for e in raw {
            for key in ["id", "name", "fileName", "source", "createdAt", "text"] {
                #expect(e[key] != nil)
            }
        }
        #expect(raw[0]["summaries"] != nil)
        #expect(raw[0]["summary"] == nil)
        #expect(raw[3]["pinned"] as? Bool == true)
        #expect(raw[3]["summary"] != nil)
        #expect(raw[3]["summaries"] == nil)
        #expect(raw[1]["summaries"] == nil)
    }
}

private final class Counter: @unchecked Sendable {
    private var value: Int64
    private let lock = NSLock()
    init(_ start: Int64) { value = start }
    func next() -> Int64 {
        lock.lock(); defer { lock.unlock() }
        defer { value += 1 }
        return value
    }
}
