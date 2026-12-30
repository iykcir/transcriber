import Foundation
import Synchronization

/// Waits for the first audio sample of a system-audio capture. Without System Audio Recording
/// permission the stream starts but never delivers audio, so no sample within `timeout`
/// means access was denied. Single use: the first outcome (sample, timeout, cancel) sticks.
public final class SampleWatchdog: Sendable {
    private struct State {
        var result: Bool?
        var waiters: [CheckedContinuation<Bool, Never>] = []
    }

    private let state = Mutex(State())
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    /// `sleep` is the clock, injectable for tests.
    public init(timeout: Duration = .seconds(3),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.timeout = timeout
        self.sleep = sleep
    }

    /// Call from any thread, for every sample; only the first one counts.
    public func sampleArrived() { resolve(true) }

    /// Ends a pending wait with false (the recording was stopped).
    public func cancel() { resolve(false) }

    /// True once a sample arrives, false after the timeout or a cancel.
    public func waitForFirstSample() async -> Bool {
        let timer = Task { [timeout, sleep] in
            do { try await sleep(timeout) } catch { return } // cancelled: the wait is over
            self.resolve(false)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { c in
            let now = state.withLock { s -> Bool? in
                if let r = s.result { return r }
                s.waiters.append(c)
                return nil
            }
            if let now { c.resume(returning: now) }
        }
    }

    private func resolve(_ value: Bool) {
        let waiters = state.withLock { s -> [CheckedContinuation<Bool, Never>] in
            guard s.result == nil else { return [] }
            s.result = value
            defer { s.waiters = [] }
            return s.waiters
        }
        for w in waiters { w.resume(returning: value) }
    }
}
