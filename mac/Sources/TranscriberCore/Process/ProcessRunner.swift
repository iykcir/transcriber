import Darwin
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
    /// Awake time: a Mac that sleeps mid-run (or a clock change) must not stretch or cut the 2 s limits.
    private var exitedAt: SuspendingClock.Instant?
    private var pending = 3  // stdout reader, stderr reader, process exit
    private var finished = false
    private var launched = false

    var wasCancelled: Bool { lock.withLock { cancelled } }

    func append(_ data: Data, toStdout: Bool) {
        lock.withLock { if toStdout { stdout.append(data) } else { stderr.append(data) } }
    }

    func collected() -> (Data, Data) { lock.withLock { (stdout, stderr) } }

    func markExited() { lock.withLock { exited = true; exitedAt = .now } }

    /// When the process exited, or nil while it is still running.
    var exitTime: SuspendingClock.Instant? { lock.withLock { exitedAt } }

    /// Whether the process exited at least `limit` ago, and `since` is also that long ago.
    private func quietFor(_ limit: Duration, since: SuspendingClock.Instant? = nil) -> Bool {
        guard let exit = exitTime else { return false }
        return SuspendingClock.now - max(exit, since ?? exit) >= limit
    }

    /// Marks one of the three parts done; true for the caller that completes the last one.
    func partDone() -> Bool { lock.withLock { pending -= 1; return pending == 0 } }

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

    /// Resumes `cont` once.
    func finish(_ cont: CheckedContinuation<ProcessResult, Error>, error: Error? = nil) {
        guard claimFinish() else { return }
        if let error {
            cont.resume(throwing: error)
        } else if wasCancelled {
            cont.resume(throwing: CancellationError())
        } else {
            let (o, e) = collected()
            cont.resume(returning: ProcessResult(status: process.terminationStatus, stdout: o, stderr: e))
        }
    }

    /// Closes both ends of both pipes; used when the process never ran.
    func closePipes() {
        for pipe in [outPipe, errPipe] {
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
    }

    /// Reads one pipe to EOF on the calling (background) thread, delivering chunks serially.
    /// If the process has exited and the pipe stays silent for 2 s (a grandchild holds it open), gives up.
    func readAll(isStdout: Bool, collect: Bool, callback: (@Sendable (Data) -> Void)?) {
        let handle = (isStdout ? outPipe : errPipe).fileHandleForReading
        let fd = handle.fileDescriptor
        var buf = [UInt8](repeating: 0, count: 65536)
        var lastData = SuspendingClock.now
        loop: while true {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&pfd, 1, 100)
            if r < 0 {
                if errno == EINTR { continue }
                break
            }
            if r == 0 {
                // After exit, a silent pipe for 2 s means a grandchild holds it open.
                if quietFor(.seconds(2), since: lastData) { break }
                continue
            }
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                break
            }
            if n == 0 { break }
            // A cancelled run must end soon after the direct child exits, even if a grandchild keeps writing.
            if wasCancelled, quietFor(.seconds(2)) { break }
            lastData = .now
            let data = Data(buf[0..<n])
            if collect { append(data, toStdout: isStdout) }
            callback?(data)
        }
        try? handle.close()
    }

    func cancel() {
        let targets: (pid: pid_t, descendants: [pid_t])? = lock.withLock {
            cancelled = true
            guard launched, !exited else { return nil }
            let pid = process.processIdentifier
            // Collect before signalling: children reparent to launchd once their parent dies.
            let tree = descendantPIDs(of: pid)
            for child in tree.reversed() { kill(child, SIGTERM) }  // deepest first
            process.terminate()
            return (pid, tree)
        }
        guard let targets else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            for child in targets.descendants where kill(child, 0) == 0 { kill(child, SIGKILL) }
            let stillRunning = lock.withLock { !exited }
            if stillRunning { kill(targets.pid, SIGKILL) }
        }
    }
}

/// All descendants of `root`, parents before their children (breadth first).
func descendantPIDs(of root: pid_t) -> [pid_t] {
    var result: [pid_t] = []
    var queue = [root]
    while !queue.isEmpty {
        let parent = queue.removeFirst()
        var buf = [pid_t](repeating: 0, count: 1024)
        _ = proc_listchildpids(parent, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
        for child in buf where child > 0 && !result.contains(child) && child != root {
            result.append(child)
            queue.append(child)
        }
    }
    return result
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

            p.terminationHandler = { _ in
                state.markExited()
                if state.partDone() { state.finish(cont) }
            }

            do {
                if try state.launch() {
                    onLaunch?(p.processIdentifier)
                    for (isStdout, callback) in [(true, onStdout), (false, onStderr)] {
                        let collect = isStdout ? collectStdout : true
                        DispatchQueue.global().async {
                            state.readAll(isStdout: isStdout, collect: collect, callback: callback)
                            if state.partDone() { state.finish(cont) }
                        }
                    }
                } else {
                    p.terminationHandler = nil
                    state.closePipes()
                    state.finish(cont, error: CancellationError())
                }
            } catch {
                p.terminationHandler = nil
                state.closePipes()
                state.finish(cont, error: error)
            }
        }
    } onCancel: {
        state.cancel()
    }
}
