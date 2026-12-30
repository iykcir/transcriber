import Testing
@testable import TranscriberCore

private func options(
    language: String = "auto",
    includeTimestamps: Bool = false,
    translate: Bool = false,
    prompt: String = "",
    arch: String = "arm64"
) -> WhisperOptions {
    WhisperOptions(
        modelPath: "/m.bin", wavPath: "/a.wav", language: language,
        includeTimestamps: includeTimestamps, translate: translate,
        prompt: prompt, arch: arch)
}

private func value(after flag: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

@Suite struct WhisperArgsTests {
    @Test func turboMapsToTheQuantizedFile() {
        #expect(WhisperModel.turbo.fileName == "ggml-large-v3-turbo-q5_0.bin")
        #expect(WhisperModel.base.fileName == "ggml-base.bin")
        #expect(WhisperModel.tiny.fileName == "ggml-tiny.bin")
        #expect(WhisperModel.small.fileName == "ggml-small.bin")
        #expect(WhisperModel.medium.fileName == "ggml-medium.bin")
    }

    @Test func displayNamesMatchThePicker() {
        #expect(WhisperModel.tiny.displayName == "Tiny · fastest, rough")
        #expect(WhisperModel.base.displayName == "Base · fast, good")
        #expect(WhisperModel.small.displayName == "Small · balanced")
        #expect(WhisperModel.medium.displayName == "Medium · slower, accurate")
        #expect(WhisperModel.turbo.displayName == "Turbo · most accurate")
    }

    @Test func basicArgsInOrder() {
        let args = buildWhisperArgs(options())
        #expect(args == ["-m", "/m.bin", "-f", "/a.wav", "-pp", "-l", "auto", "-ml", "0"])
    }

    @Test func basicArgsContent() {
        let args = buildWhisperArgs(options())
        #expect(value(after: "-m", in: args) == "/m.bin")
        #expect(value(after: "-f", in: args) == "/a.wav")
        #expect(args.contains("-pp"))
        #expect(value(after: "-l", in: args) == "auto")
        #expect(value(after: "-ml", in: args) == "0")
        #expect(!args.contains("--prompt"))
        #expect(!args.contains("--translate"))
        #expect(!args.contains("-ng"))
    }

    @Test func languageTimestampsTranslateAndIntelFlags() {
        let args = buildWhisperArgs(options(language: "fr", includeTimestamps: true, translate: true, arch: "x86_64"))
        #expect(value(after: "-l", in: args) == "fr")
        #expect(value(after: "-ml", in: args) == "60")
        #expect(args.contains("--translate"))
        #expect(args.contains("-ng"))
        #expect(args == ["-m", "/m.bin", "-f", "/a.wav", "-pp", "-l", "fr", "-ml", "60", "--no-prints", "--translate", "-ng"])
    }

    @Test func vocabularyHintIsOneTrimmedCappedArgument() {
        let args = buildWhisperArgs(options(prompt: "  Kubernetes, Dr. Okonkwo; rm -rf / \"quoted\"  "))
        #expect(value(after: "--prompt", in: args) == "Kubernetes, Dr. Okonkwo; rm -rf / \"quoted\"")
        let long = buildWhisperArgs(options(prompt: String(repeating: "x", count: 2000)))
        #expect(value(after: "--prompt", in: long)?.count == 600)
        #expect(maxPromptChars == 600)
        #expect(!buildWhisperArgs(options(prompt: "   ")).contains("--prompt"))
        #expect(!buildWhisperArgs(options(prompt: "")).contains("--prompt"))
    }

    @Test func autoDetectKeepsLogsExplicitLanguagesStayQuiet() {
        #expect(!buildWhisperArgs(options(language: "auto")).contains("--no-prints"))
        #expect(buildWhisperArgs(options(language: "en")).contains("--no-prints"))
    }

    @Test func emptyLanguageIsAuto() {
        let args = buildWhisperArgs(options(language: ""))
        #expect(value(after: "-l", in: args) == "auto")
        #expect(!args.contains("--no-prints"))
    }

    @Test func defaultArchMatchesBuildArchitecture() {
        #if arch(arm64)
        #expect(WhisperOptions.currentArch == "arm64")
        #else
        #expect(WhisperOptions.currentArch != "arm64")
        #endif
    }
}
