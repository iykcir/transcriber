import Foundation
import Testing
@testable import TranscriberCore

// No test here changes the process environment: the integration suites read it in parallel.
@Suite struct ToolPathsTests {
    @Test func bundledPointsIntoHelpers() {
        let p = ToolPaths.bundled(Bundle.main)
        #expect(p.whisperCLI.path == Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whisper-cli").path)
        #expect(p.ffmpeg.lastPathComponent == "ffmpeg")
    }

    @Test func fromEnvironmentReadsHelpersDir() {
        let p = ToolPaths.fromEnvironment(["TRANSCRIBER_HELPERS": "/tmp/helpers-x"])
        #expect(p?.whisperCLI.path == "/tmp/helpers-x/whisper-cli")
        #expect(p?.ffmpeg.path == "/tmp/helpers-x/ffmpeg")
    }

    @Test func fromEnvironmentNilWhenUnset() {
        #expect(ToolPaths.fromEnvironment([:]) == nil)
        #expect(ToolPaths.fromEnvironment(["TRANSCRIBER_HELPERS": ""]) == nil)
    }
}
