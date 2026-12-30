import Foundation

/// Downloads `url` and returns a temp file holding the body. Reports whole
/// percents while the total size is known. The caller owns the returned file.
public typealias Download = @Sendable (URL, _ progress: @escaping @Sendable (Int) -> Void) async throws -> URL

public struct DownloadError: Error, LocalizedError, Equatable {
    public let status: Int
    public var errorDescription: String? { "Download failed: HTTP \(status)" }
}

/// Throws unless `response` is an HTTP 2xx, so an error page is never saved as a model or binary.
func validateDownloadResponse(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse else {
        throw URLError(.badServerResponse)
    }
    guard (200..<300).contains(http.statusCode) else {
        throw DownloadError(status: http.statusCode)
    }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Int) -> Void
    init(progress: @escaping @Sendable (Int) -> Void) { self.progress = progress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Int((Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100).rounded()))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

public let defaultDownload: Download = { url, progress in
    var request = URLRequest(url: url)
    request.setValue("transcriber-app", forHTTPHeaderField: "User-Agent")
    do {
        let (file, response) = try await URLSession.shared.download(for: request, delegate: ProgressDelegate(progress: progress))
        do { try validateDownloadResponse(response) } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    } catch let e as URLError where e.code == .cancelled {
        throw CancellationError()
    }
}

public struct ModelDownloader: Sendable {
    let modelsDir: URL
    let baseURL: URL
    let download: Download

    public init(
        modelsDir: URL,
        baseURL: URL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main")!,
        download: @escaping Download = defaultDownload
    ) {
        self.modelsDir = modelsDir
        self.baseURL = baseURL
        self.download = download
    }

    private func path(_ m: WhisperModel) -> URL { modelsDir.appendingPathComponent(m.fileName) }

    public func isDownloaded(_ m: WhisperModel) -> Bool {
        FileManager.default.fileExists(atPath: path(m).path)
    }

    /// Returns the model file, downloading it first if needed. Only a complete
    /// download is ever moved to the final name.
    public func ensure(_ m: WhisperModel, onProgress: @escaping @Sendable (Int) -> Void) async throws -> URL {
        let dest = path(m)
        if isDownloaded(m) { return dest }
        let fm = FileManager.default
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        let partial = URL(fileURLWithPath: dest.path + ".download")
        try? fm.removeItem(at: partial)
        do {
            let temp = try await download(baseURL.appendingPathComponent(m.fileName), onProgress)
            defer { try? fm.removeItem(at: temp) }
            try Task.checkCancellation()
            try fm.moveItem(at: temp, to: partial)
            try fm.moveItem(at: partial, to: dest)
        } catch {
            try? fm.removeItem(at: partial)
            throw error is CancellationError ? CancellationError() : error
        }
        return dest
    }
}
