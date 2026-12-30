// whisper-cli model files and argument building.
import Foundation

public enum WhisperModel: String, CaseIterable, Codable, Sendable {
    case tiny, base, small, medium, turbo

    /// The ggml file name under the models folder. Turbo is the 5-bit
    /// quantized large-v3-turbo: ~574 MB instead of 1.6 GB, near-identical accuracy.
    public var fileName: String {
        switch self {
        case .tiny: "ggml-tiny.bin"
        case .base: "ggml-base.bin"
        case .small: "ggml-small.bin"
        case .medium: "ggml-medium.bin"
        case .turbo: "ggml-large-v3-turbo-q5_0.bin"
        }
    }

    /// The label shown in the model picker.
    public var displayName: String {
        switch self {
        case .tiny: "Tiny · fastest, rough"
        case .base: "Base · fast, good"
        case .small: "Small · balanced"
        case .medium: "Medium · slower, accurate"
        case .turbo: "Turbo · most accurate"
        }
    }
}

/// Whisper's initial prompt is capped at half its text context (224 tokens);
/// 600 characters stays comfortably inside that.
public let maxPromptChars = 600

public struct WhisperOptions: Sendable {
    public var modelPath: String
    public var wavPath: String
    public var language: String
    public var includeTimestamps: Bool
    public var translate: Bool
    public var prompt: String
    public var arch: String

    #if arch(arm64)
    public static let currentArch = "arm64"
    #else
    public static let currentArch = "x86_64"
    #endif

    public init(
        modelPath: String, wavPath: String, language: String,
        includeTimestamps: Bool, translate: Bool, prompt: String,
        arch: String = WhisperOptions.currentArch
    ) {
        self.modelPath = modelPath
        self.wavPath = wavPath
        self.language = language
        self.includeTimestamps = includeTimestamps
        self.translate = translate
        self.prompt = prompt
        self.arch = arch
    }
}

public func buildWhisperArgs(_ o: WhisperOptions) -> [String] {
    let auto = o.language.isEmpty || o.language == "auto"
    var args = [
        "-m", o.modelPath,
        "-f", o.wavPath,
        "-pp",  // print-progress: emits "progress = N%" on stderr
        "-l", auto ? "auto" : o.language,
        // max segment length: split for timestamps, otherwise no hard split
        "-ml", o.includeTimestamps ? "60" : "0",
    ]
    // Suppress log noise, except in auto mode: the logs report the detected
    // language, which decides whether English-only cleanup applies.
    if !auto { args.append("--no-prints") }
    if o.translate { args.append("--translate") }

    // Names and jargon to bias spelling toward. One argv entry, no shell quoting.
    let hint = String(o.prompt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxPromptChars))
    if !hint.isEmpty { args += ["--prompt", hint] }

    // Metal backend silently produces empty output on Intel iGPUs.
    // CPU (BLAS) path is reliable everywhere.
    if o.arch != "arm64" { args.append("-ng") }
    return args
}
