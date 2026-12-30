import Foundation
import Testing
@testable import TranscriberCore

@Suite(.serialized) struct ToolPathsTests {
    @Test func bundledPointsIntoHelpers() {
        let p = ToolPaths.bundled(Bundle.main)
        #expect(p.whisperCLI.path == Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whisper-cli").path)
        #expect(p.ffmpeg.lastPathComponent == "ffmpeg")
    }

    @Test func fromEnvironmentReadsHelpersDir() {
        setenv("TRANSCRIBER_HELPERS", "/tmp/helpers-x", 1)
        defer { unsetenv("TRANSCRIBER_HELPERS") }
        let p = ToolPaths.fromEnvironment()
        #expect(p?.whisperCLI.path == "/tmp/helpers-x/whisper-cli")
        #expect(p?.ffmpeg.path == "/tmp/helpers-x/ffmpeg")
    }

    @Test func fromEnvironmentNilWhenUnset() {
        unsetenv("TRANSCRIBER_HELPERS")
        #expect(ToolPaths.fromEnvironment() == nil)
    }
}
