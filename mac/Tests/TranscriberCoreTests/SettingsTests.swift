import Testing
import Foundation
@testable import TranscriberCore

private func tmpFile() -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("settings-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("config.json")
}

private func fixtureCopy() throws -> URL {
    let fixture = try #require(Bundle.module.url(
        forResource: "electron-config", withExtension: "json", subdirectory: "Fixtures"))
    let file = tmpFile()
    try FileManager.default.copyItem(at: fixture, to: file)
    return file
}

private func raw(_ file: URL) throws -> [String: Any] {
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
    return try #require(json as? [String: Any])
}

@Suite struct SettingsTests {
    @Test func missingFileGivesDefaults() {
        #expect(SettingsStore(fileURL: tmpFile()).load() == Settings())
    }

    @Test func readsElectronConfig() throws {
        let s = SettingsStore(fileURL: try fixtureCopy()).load()
        #expect(s.language == "fr")
        #expect(s.timestamps == true)
        #expect(s.model == .base)
        #expect(s.autoSummarize == true)
        #expect(s.autoSummarizeKind == .overview)
        #expect(s.keepHistory == true)
        #expect(s.removeFillers == true)
        #expect(s.checkUpdates == true)
    }

    @Test func notesKindIsRead() throws {
        let file = tmpFile()
        try Data(#"{"autoSummarizeKind":"notes","model":"turbo"}"#.utf8).write(to: file)
        let s = SettingsStore(fileURL: file).load()
        #expect(s.autoSummarizeKind == .notes)
        #expect(s.model == .turbo)
    }

    @Test func corruptFileGivesDefaults() throws {
        let file = tmpFile()
        try Data("not json".utf8).write(to: file)
        #expect(SettingsStore(fileURL: file).load() == Settings())
    }

    @Test func savePreservesUnknownKeys() throws {
        let file = try fixtureCopy()
        let store = SettingsStore(fileURL: file)
        var s = store.load()
        s.checkUpdates = false
        #expect(store.save(s))
        let json = try raw(file)
        #expect(json["anthropicKeyEnc"] as? String == "djEwAAAA")
        #expect(json["lastDialogDir"] as? String == "/Users/x/Desktop")
        #expect((json["windowBounds"] as? [String: Any])?["w"] as? Int == 900)
        #expect(json["checkUpdates"] as? Bool == false)
        #expect(store.load().checkUpdates == false)
        #expect(!FileManager.default.fileExists(atPath: file.path + ".tmp"))
    }

    @Test func savedKeyNamesMatchElectron() throws {
        let file = tmpFile()
        #expect(SettingsStore(fileURL: file).save(Settings()))
        #expect(Set(try raw(file).keys) == [
            "language", "timestamps", "model", "translate", "checkUpdates", "prompt",
            "keepHistory", "removeFillers", "autoSummarize", "autoSummarizeKind",
        ])
        #expect(try raw(file)["model"] as? String == "base")
    }

    @Test func saveReportsFailure() throws {
        // The parent path is a regular file, so the directory can't be created.
        let blocker = tmpFile()
        try Data().write(to: blocker)
        let store = SettingsStore(fileURL: blocker.appendingPathComponent("config.json"))
        #expect(store.save(Settings()) == false)
    }

    @Test func appPathsLayout() {
        let p = AppPaths.standard
        #expect(p.root.lastPathComponent == "transcriber")
        #expect(p.root.deletingLastPathComponent().lastPathComponent == "Application Support")
        #expect(p.config.lastPathComponent == "config.json")
        #expect(p.history.lastPathComponent == "history.json")
        #expect(p.models.lastPathComponent == "models")
        #expect(p.bin.lastPathComponent == "bin")
    }

    @Test func appPathsDataDirOverride() {
        let custom = AppPaths.current(environment: ["TRANSCRIBER_DATA_DIR": "/tmp/tx data"])
        #expect(custom.root.path == "/tmp/tx data")
        #expect(custom.config.path == "/tmp/tx data/config.json")
        #expect(AppPaths.current(environment: [:]).root == AppPaths.standard.root)
        #expect(AppPaths.current(environment: ["TRANSCRIBER_DATA_DIR": ""]).root == AppPaths.standard.root)
    }

    @Test func languages() {
        #expect(supportedLanguages.count == 15)
        #expect(supportedLanguages.first?.code == "auto")
        #expect(supportedLanguages.first?.name == "Auto-detect")
        #expect(supportedLanguages.last?.code == "hi")
    }
}
