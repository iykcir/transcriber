import Foundation

public struct ToolPaths: Sendable {
    public let whisperCLI: URL
    public let ffmpeg: URL

    init(helpersDir: URL) {
        whisperCLI = helpersDir.appendingPathComponent("whisper-cli")
        ffmpeg = helpersDir.appendingPathComponent("ffmpeg")
    }

    /// The tools shipped inside the app bundle at `Contents/Helpers`.
    public static func bundled(_ b: Bundle = .main) -> ToolPaths {
        ToolPaths(helpersDir: b.bundleURL.appendingPathComponent("Contents/Helpers", isDirectory: true))
    }

    /// The tools in the directory named by `$TRANSCRIBER_HELPERS` (tests, `swift run`).
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> ToolPaths? {
        guard let dir = env["TRANSCRIBER_HELPERS"], !dir.isEmpty else { return nil }
        return ToolPaths(helpersDir: URL(fileURLWithPath: dir, isDirectory: true))
    }
}

/// Finds an executable by name in `path` (default `$PATH`), then in `extraDirs`.
/// GUI apps start with a minimal PATH, so Homebrew's directories are searched too.
public func findExecutable(
    _ name: String,
    path: String? = ProcessInfo.processInfo.environment["PATH"],
    extraDirs: [String] = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin"]
) -> URL? {
    let dirs = (path ?? "").split(separator: ":").map(String.init) + extraDirs
    let fm = FileManager.default
    for dir in dirs where !dir.isEmpty {
        let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), !isDir.boolValue,
           fm.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
    }
    return nil
}
