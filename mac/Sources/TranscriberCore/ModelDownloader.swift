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

/// Drives one download task: reports a percent only when it changes, checks the
/// HTTP status, and moves the finished file out of URLSession's reach before it is deleted.
private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let progress: @Sendable (Int) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var lastPercent = -1
    private var result: Result<URL, Error>?

    init(progress: @escaping @Sendable (Int) -> Void) { self.progress = progress }

    func setContinuation(_ c: CheckedContinuation<URL, Error>) { lock.withLock { continuation = c } }

    private func report(_ percent: Int) {
        let fire = lock.withLock { () -> Bool in
            guard percent > lastPercent else { return false }
            lastPercent = percent
            return true
        }
        if fire { progress(percent) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let pct = Int((Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100).rounded())
        report(min(100, max(0, pct)))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let outcome: Result<URL, Error>
        do {
            guard let response = downloadTask.response else { throw URLError(.badServerResponse) }
            try validateDownloadResponse(response)
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: location, to: kept)
            outcome = .success(kept)
        } catch {
            outcome = .failure(error)
        }
        lock.withLock { result = outcome }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (cont, stored) = lock.withLock { () -> (CheckedContinuation<URL, Error>?, Result<URL, Error>?) in
            defer { continuation = nil }
            return (continuation, result)
        }
        if let error {
            if case .success(let file)? = stored { try? FileManager.default.removeItem(at: file) }
            cont?.resume(throwing: (error as? URLError)?.code == .cancelled ? CancellationError() : error)
        } else if let stored {
            cont?.resume(with: stored)
        } else {
            cont?.resume(throwing: URLError(.unknown))
        }
    }
}

/// Downloads with a dedicated session so the delegate sees progress. `configuration` is injectable for tests.
func downloadWithSession(
    _ url: URL, progress: @escaping @Sendable (Int) -> Void, configuration: URLSessionConfiguration
) async throws -> URL {
    try Task.checkCancellation()
    var request = URLRequest(url: url)
    request.setValue("transcriber-app", forHTTPHeaderField: "User-Agent")
    let delegate = DownloadDelegate(progress: progress)
    let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let task = session.downloadTask(with: request)
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            delegate.setContinuation(cont)
            task.resume()
        }
    } onCancel: {
        task.cancel()
    }
}

public let defaultDownload: Download = { url, progress in
    try await downloadWithSession(url, progress: progress, configuration: .ephemeral)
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
