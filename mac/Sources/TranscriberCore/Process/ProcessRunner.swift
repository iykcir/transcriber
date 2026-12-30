import Foundation

public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data
}

/// Shared state of one run. Handlers fire on arbitrary queues, so everything is behind `lock`.
private final class RunState: @unchecked Sendable {
    private let lock = NSLock()
    let process = Process()
    let outPipe = Pipe()
    let errPipe = Pipe()
    private var stdout = Data()
    private var stderr = Data()
    private var cancelled = false
    private var exited = false
    private var finished = false
    private var launched = false

    var wasCancelled: Bool { lock.withLock { cancelled } }

    func append(_ data: Data, toStdout: Bool) {
        lock.withLock { if toStdout { stdout.append(data) } else { stderr.append(data) } }
    }

    func collected() -> (Data, Data) { lock.withLock { (stdout, stderr) } }

    func markExited() { lock.withLock { exited = true } }

    /// Returns true exactly once; the caller then owns resuming the continuation.
    func claimFinish() -> Bool {
        lock.withLock {
            if finished { return false }
            finished = true
            return true
        }
    }

    /// Launches unless cancellation already arrived. Returns false if it did.
    func launch() throws -> Bool {
        try lock.withLock {
            if cancelled { return false }
            try process.run()
            launched = true
            return true
        }
    }

    /// Tears down the pipes and resumes `cont` once, whichever of EOF, exit, timeout or launch failure comes first.
    func finish(_ cont: CheckedContinuation<ProcessResult, Error>, error: Error? = nil) {
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        guard claimFinish() else { return }
        try? outPipe.fileHandleForReading.close()
        try? errPipe.fileHandleForReading.close()
        if let error {
            cont.resume(throwing: error)
        } else if wasCancelled {
            cont.resume(throwing: CancellationError())
        } else {
            let (o, e) = collected()
            cont.resume(returning: ProcessResult(status: process.terminationStatus, stdout: o, stderr: e))
        }
    }

    func cancel() {
        let pid: pid_t? = lock.withLock {
            cancelled = true
            guard launched, !exited else { return nil }
            process.terminate()
            return process.processIdentifier
        }
        guard let pid else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            let stillRunning = lock.withLock { !exited }
            if stillRunning { kill(pid, SIGKILL) }
        }
    }
}

/// Runs an external tool with an argument array (never a shell). Cancelling the calling task sends
/// SIGTERM, then SIGKILL after 2 s, waits for exit and throws `CancellationError`.
public func runProcess(
    _ executable: URL,
    _ args: [String],
    environment: [String: String]? = nil,
    collectStdout: Bool = true,
    onLaunch: (@Sendable (pid_t) -> Void)? = nil,
    onStdout: (@Sendable (Data) -> Void)? = nil,
    onStderr: (@Sendable (Data) -> Void)? = nil
) async throws -> ProcessResult {
    try Task.checkCancellation()
    let state = RunState()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<ProcessResult, Error>) in
            let p = state.process
            p.executableURL = executable
            p.arguments = args
            if let environment { p.environment = environment }
            let outPipe = state.outPipe, errPipe = state.errPipe
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = outPipe
            p.standardError = errPipe

            // Leaves once per stream at EOF and once at termination; the continuation resumes after all three.
            let group = DispatchGroup()
            group.enter(); group.enter(); group.enter()

            func attach(_ pipe: Pipe, isStdout: Bool, callback: (@Sendable (Data) -> Void)?) {
                let collect = isStdout ? collectStdout : true
                pipe.fileHandleForReading.readabilityHandler = { h in
                    let data = h.availableData
                    if data.isEmpty {
                        h.readabilityHandler = nil
                        group.leave()
                        return
                    }
                    if collect { state.append(data, toStdout: isStdout) }
                    callback?(data)
                }
            }
            attach(outPipe, isStdout: true, callback: onStdout)
            attach(errPipe, isStdout: false, callback: onStderr)

            p.terminationHandler = { _ in
                state.markExited()
                group.leave()
                // Normally both pipes reach EOF promptly. A grandchild holding a pipe open must not hang us.
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { state.finish(cont) }
            }
            group.notify(queue: .global()) { state.finish(cont) }

            do {
                if try state.launch() {
                    onLaunch?(p.processIdentifier)
                } else {
                    p.terminationHandler = nil
                    state.finish(cont, error: CancellationError())
                }
            } catch {
                p.terminationHandler = nil
                state.finish(cont, error: error)
            }
        }
    } onCancel: {
        state.cancel()
    }
}
