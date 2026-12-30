import Foundation

// The user data folder shared with the Electron app (its `userData` directory).

public struct AppPaths: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// ~/Library/Application Support/transcriber (lowercase, as Electron names it).
    public static let standard = AppPaths(
        root: FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("transcriber", isDirectory: true))

    /// The folder the app uses: `$TRANSCRIBER_DATA_DIR` when set (development and test launches,
    /// so they never touch the real data), otherwise `standard`.
    public static func current(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppPaths {
        guard let dir = environment["TRANSCRIBER_DATA_DIR"], !dir.isEmpty else { return standard }
        return AppPaths(root: URL(fileURLWithPath: dir, isDirectory: true))
    }

    public var models: URL { root.appendingPathComponent("models", isDirectory: true) }
    public var history: URL { root.appendingPathComponent("history.json") }
    public var config: URL { root.appendingPathComponent("config.json") }
    public var bin: URL { root.appendingPathComponent("bin", isDirectory: true) }
}
