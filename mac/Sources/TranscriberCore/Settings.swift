import Foundation

// User preferences, persisted in the Electron app's config.json.
// Port of readConfig/writeConfig and get-settings in src/main.js. Keys this
// app doesn't model (anthropicKeyEnc, lastDialogDir, windowBounds, ...) are
// kept on every save.

public let supportedLanguages: [(code: String, name: String)] = [
    ("auto", "Auto-detect"), ("en", "English"), ("es", "Spanish"), ("fr", "French"),
    ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"), ("nl", "Dutch"),
    ("pl", "Polish"), ("ru", "Russian"), ("zh", "Chinese"), ("ja", "Japanese"),
    ("ko", "Korean"), ("ar", "Arabic"), ("hi", "Hindi"),
]

public struct Settings: Equatable, Sendable {
    public var language = "auto"
    public var timestamps = false
    public var model: WhisperModel = .base
    public var translate = false
    public var checkUpdates = true
    public var prompt = ""
    public var keepHistory = true
    public var removeFillers = true
    public var autoSummarize = false
    public var autoSummarizeKind: SummaryKind = .overview

    public init() {}
}

public final class SettingsStore: @unchecked Sendable {
    private typealias Raw = [String: Any]

    private let fileURL: URL
    private let lock = NSLock()

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> Settings {
        lock.lock()
        defer { lock.unlock() }
        let c = read()
        var s = Settings()
        if let v = c["language"] as? String, !v.isEmpty { s.language = v }
        s.timestamps = c["timestamps"] as? Bool ?? false
        s.model = (c["model"] as? String).flatMap(WhisperModel.init(rawValue:)) ?? .base
        s.translate = c["translate"] as? Bool ?? false
        s.checkUpdates = c["checkUpdates"] as? Bool ?? true
        s.prompt = c["prompt"] as? String ?? ""
        s.keepHistory = c["keepHistory"] as? Bool ?? true
        s.removeFillers = c["removeFillers"] as? Bool ?? true
        s.autoSummarize = c["autoSummarize"] as? Bool ?? false
        s.autoSummarizeKind = c["autoSummarizeKind"] as? String == "notes" ? .notes : .overview
        return s
    }

    /// Merges the settings into the existing file. Returns false when nothing was persisted.
    @discardableResult
    public func save(_ s: Settings) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var c = read()
        c["language"] = s.language
        c["timestamps"] = s.timestamps
        c["model"] = s.model.rawValue
        c["translate"] = s.translate
        c["checkUpdates"] = s.checkUpdates
        c["prompt"] = s.prompt
        c["keepHistory"] = s.keepHistory
        c["removeFillers"] = s.removeFillers
        c["autoSummarize"] = s.autoSummarize
        c["autoSummarizeKind"] = s.autoSummarizeKind.rawValue
        return write(c)
    }

    /// Raw dictionary, so keys this app doesn't model survive a rewrite.
    private func read() -> Raw {
        guard let data = try? Data(contentsOf: fileURL),
              let json = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        return json as? Raw ?? [:]
    }

    private func write(_ config: Raw) -> Bool {
        let tmp = URL(fileURLWithPath: fileURL.path + ".tmp")
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONSerialization.data(
                withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes])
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
}
