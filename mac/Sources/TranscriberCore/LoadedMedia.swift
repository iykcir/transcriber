import Foundation

// The media on screen in AppModel, and how each kind of input names itself
// (as setDropzoneFile is called in src/renderer.js).

public struct LoadedMedia: Equatable, Sendable {
    public var name: String
    /// "MP3 · 4.2 MB", the link's host, "<service> · <show>", or "Saved transcript · …".
    public var subtitle: String?
    public var byteSize: Int64?
    public var source: MediaSource
    public var waveform: Waveform?
    /// What the trim view plays (see `TranscriptionServing.waveform`).
    public var previewURL: URL?
    public var isVideo: Bool
    /// The base name for history and exports: the name without its extension, or the episode title.
    public var fileName: String

    public init(name: String, subtitle: String?, byteSize: Int64?, source: MediaSource,
                waveform: Waveform? = nil, previewURL: URL? = nil, isVideo: Bool, fileName: String) {
        self.name = name
        self.subtitle = subtitle
        self.byteSize = byteSize
        self.source = source
        self.waveform = waveform
        self.previewURL = previewURL
        self.isVideo = isVideo
        self.fileName = fileName
    }

    /// A file on disk: "MP3 · 4.2 MB". Throws when it can't be read.
    static func file(_ url: URL) throws -> LoadedMedia {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let mb = String(format: "%.1f", Double(size) / 1024 / 1024)
        let ext = url.pathExtension.uppercased()
        let name = url.lastPathComponent
        return LoadedMedia(name: name, subtitle: ext.isEmpty ? "\(mb) MB" : "\(ext) · \(mb) MB",
                           byteSize: size, source: .file(url), isVideo: isVideoURL(url),
                           fileName: stripExtension(name))
    }

    /// A direct link, named after its last path component, else the link itself.
    static func link(_ url: URL) -> LoadedMedia {
        let last = url.pathComponents.last { $0 != "/" }
        let fromPath = last.map { $0 != "watch" } ?? false
        let name = fromPath ? last! : url.absoluteString
        let base = fromPath ? stripExtension(name) : ""
        return LoadedMedia(name: name, subtitle: url.host, byteSize: nil, source: .remote(url),
                           isVideo: isVideoURL(url), fileName: base.isEmpty ? "stream" : base)
    }

    /// The placeholder while a podcast episode link is resolved.
    static func resolving(_ url: URL, service: String) -> LoadedMedia {
        LoadedMedia(name: "Finding episode…", subtitle: service, byteSize: nil,
                    source: .remote(url), isVideo: false, fileName: "")
    }

    static func episode(_ e: ResolvedEpisode) -> LoadedMedia {
        LoadedMedia(name: e.title, subtitle: "\(e.service) · \(e.show)", byteSize: nil,
                    source: .remote(e.mediaURL), isVideo: isVideoURL(e.mediaURL), fileName: e.title)
    }

    /// A reopened recent transcript (no waveform: the source may be gone).
    static func recent(_ entry: HistoryEntry, now: Date = .now) -> LoadedMedia {
        let source = MediaSource(historyString: entry.source)
        let date = Date(timeIntervalSince1970: TimeInterval(entry.createdAt) / 1000)
        let url: URL = switch source { case .file(let u), .remote(let u): u }
        return LoadedMedia(name: entry.name, subtitle: "Saved transcript · \(relativeTime(date, now: now))",
                           byteSize: nil, source: source, isVideo: isVideoURL(url), fileName: entry.fileName)
    }
}

extension MediaSource {
    /// How history.json stores a source: a file path or a link.
    var historyString: String {
        switch self {
        case .file(let url): url.path
        case .remote(let url): url.absoluteString
        }
    }

    init(historyString source: String) {
        let lower = source.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://"), let url = URL(string: source) {
            self = .remote(url)
        } else {
            self = .file(URL(fileURLWithPath: source))
        }
    }
}

private let videoExtensions: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "wmv", "3gp", "ts"]

/// Video files get a visible preview instead of a hidden audio player.
private func isVideoURL(_ url: URL) -> Bool {
    videoExtensions.contains(url.pathExtension.lowercased())
}

/// "talk.mp3" → "talk"; a name without an extension is kept.
private func stripExtension(_ name: String) -> String {
    guard let dot = name.lastIndex(of: "."), name.index(after: dot) < name.endIndex else { return name }
    return String(name[..<dot])
}
