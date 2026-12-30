import Foundation
import Testing
@testable import TranscriberCore

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func withValue<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}

@Suite struct ProcessRunnerTests {
    @Test func runsAndCollects() async throws {
        let r = try await runProcess(URL(fileURLWithPath: "/bin/echo"), ["hi"])
        #expect(r.status == 0)
        #expect(String(decoding: r.stdout, as: UTF8.self) == "hi\n")
    }

    @Test(.timeLimit(.minutes(1))) func bothPipesLargeNoDeadlock() async throws {
        let r = try await runProcess(URL(fileURLWithPath: "/bin/sh"),
            ["-c", "head -c 4000000 /dev/zero; head -c 4000000 /dev/zero >&2"])
        #expect(r.stdout.count == 4_000_000)
        #expect(r.stderr.count == 4_000_000)
    }

    @Test func streamsWithoutCollecting() async throws {
        let total = Box(0)
        let r = try await runProcess(URL(fileURLWithPath: "/bin/sh"),
            ["-c", "head -c 4000000 /dev/zero"], collectStdout: false,
            onStdout: { d in total.withValue { $0 += d.count } })
        #expect(total.withValue { $0 } == 4_000_000)
        #expect(r.stdout.isEmpty)
    }

    @Test func cancelKillsChild() async throws {
        let pid = Box<pid_t>(0)
        let task = Task {
            try await runProcess(URL(fileURLWithPath: "/bin/sleep"), ["30"],
                onLaunch: { p in pid.withValue { $0 = p } })
        }
        try await Task.sleep(for: .milliseconds(200))
        let start = SuspendingClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(SuspendingClock.now - start < .seconds(3))
        let p = pid.withValue { $0 }
        #expect(p > 0)
        #expect(kill(p, 0) != 0)
    }

    @Test func cancelBeforeLaunchDoesNotLaunch() async {
        let launched = Box(false)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await runProcess(URL(fileURLWithPath: "/bin/echo"), ["x"],
                onLaunch: { _ in launched.withValue { $0 = true } })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!launched.withValue { $0 })
    }

    @Test(.timeLimit(.minutes(1))) func slowCallbackLosesNothingAndStopsAtReturn() async throws {
        let total = Box(0)
        let inFlight = Box(false)
        let r = try await runProcess(URL(fileURLWithPath: "/bin/sh"), ["-c", "head -c 150000 /dev/zero"],
            onStdout: { d in
                inFlight.withValue { $0 = true }
                Thread.sleep(forTimeInterval: 2.5)
                total.withValue { $0 += d.count }
                inFlight.withValue { $0 = false }
            })
        // Checked immediately: nothing may still be running or undelivered at return.
        #expect(!inFlight.withValue { $0 })
        #expect(total.withValue { $0 } == 150_000)
        #expect(r.stdout.count == 150_000)
    }

    @Test(.timeLimit(.minutes(1))) func cancelIsBoundedWithTermIgnoringWritingGrandchild() async throws {
        let marker = "transcriber-test-\(UUID().uuidString)"
        let script = "(trap '' TERM; while :; do echo x; sleep 0.1; done) & echo $! ; wait # \(marker)"
        let task = Task {
            try await runProcess(URL(fileURLWithPath: "/bin/sh"), ["-c", script])
        }
        try await Task.sleep(for: .milliseconds(300))
        // Awake time: the Mac can sleep mid-test (a 214 s Maintenance Sleep failed a Date-based check).
        let start = SuspendingClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(SuspendingClock.now - start < .seconds(6))
        // Clean up the surviving grandchild.
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-9", "-f", marker]
        try? pkill.run(); pkill.waitUntilExit()
    }

    @Test func launchFailuresDoNotLeakDescriptors() async {
        func fdCount() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
        _ = try? await runProcess(URL(fileURLWithPath: "/nonexistent/tool"), [])
        let before = fdCount()
        for _ in 0..<50 { _ = try? await runProcess(URL(fileURLWithPath: "/nonexistent/tool"), []) }
        #expect(fdCount() - before < 10)
    }

    @Test func missingExecutableThrows() async {
        await #expect(throws: (any Error).self) {
            try await runProcess(URL(fileURLWithPath: "/nonexistent/tool"), [])
        }
    }

    @Test func argvNotShell() async throws {
        let arg = "$(rm -rf x); 'q'"
        let r = try await runProcess(URL(fileURLWithPath: "/bin/echo"), [arg])
        #expect(String(decoding: r.stdout, as: UTF8.self) == arg + "\n")
    }

    @Test func findsHomebrewToolWithMinimalPath() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let tool = tmp.appendingPathComponent("yt-dlp")
        try "#!/bin/sh\n".write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        #expect(findExecutable("yt-dlp", path: "/usr/bin:/bin", extraDirs: [tmp.path])?.path == tool.path)
        #expect(findExecutable("yt-dlp", path: "/usr/bin:/bin", extraDirs: []) == nil)
    }

    @Test(.timeLimit(.minutes(1))) func cancelKillsTheWholeProcessTree() async throws {
        // A unique sleep duration is the marker: pgrep -f matches both grandchildren's argv.
        let marker = "sleep 31.\(Int.random(in: 100_000...999_999))"
        let secs = marker.dropFirst(6)
        defer { _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pkill"), arguments: ["-9", "-f", marker]) }
        let task = Task {
            try await runProcess(URL(fileURLWithPath: "/bin/sh"),
                ["-c", "sleep \(secs) & (trap '' TERM; sleep \(secs)) & wait"])
        }
        try await Task.sleep(for: .milliseconds(500))
        #expect(!pgrep(marker).isEmpty)  // both grandchildren are running
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        var left = pgrep(marker)
        for _ in 0..<50 where !left.isEmpty {
            try await Task.sleep(for: .milliseconds(100))
            left = pgrep(marker)
        }
        #expect(left.isEmpty)
    }
}

func pgrep(_ pattern: String) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-f", pattern]
    let pipe = Pipe()
    p.standardOutput = pipe
    try? p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}
