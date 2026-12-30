import Foundation

/// The injectable network seam: tests pass a fake, production uses `defaultFetch`.
public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

public let defaultFetch: Fetch = { request in
    try await URLSession.shared.data(for: request)
}
