# Swift Rewrite Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

*Written 2026-10-28. Updated 2026-12-29 to match Electron 1.16.3: summaries with the Overview / Notes switch, Spotify and Apple Podcasts links, the live transcript, the reworked layout, System audio capture, whisper.cpp 1.9.1, and the user data folder's real name.*

**Goal:** Replace the Electron app with a native SwiftUI macOS app that has the same features, reads the same user data, and keeps whisper-cli, ffmpeg and yt-dlp as the engines.

**Architecture:** One Swift package in `mac/`. The `TranscriberCore` library holds all logic, the transcription pipeline, the Claude and podcast clients and an `@Observable` `AppModel`, all unit-tested with Swift Testing. A thin `Transcriber` executable target holds the SwiftUI views and the AppKit/AVFoundation/ScreenCaptureKit glue. A shell script turns the release build into a signed `Transcriber.app`, with `whisper-cli` and `ffmpeg` in `Contents/Helpers`. The Electron app stays in place, untouched, until the parity task (Task 23) deletes it.

**Tech Stack:** Swift 6 language mode, SwiftUI + Observation, AVFoundation/AVKit, ScreenCaptureKit, Translation framework, Security (Keychain), URLSession, UserNotifications, PDFKit/Core Text, Swift Testing. No third-party Swift packages.

**Spec:**
- `README.md`: the feature list, and the source of truth for behavior.
- `docs/superpowers/specs/2026-10-21-ui-refresh-design.md`: layout, states, controls and visual style, as amended by **UI changes since the UI spec** below.
- `docs/superpowers/specs/2026-11-22-summaries-design.md` and `2026-11-30-summary-notes-design.md`: summaries and the Overview / Notes switch.
- `docs/superpowers/specs/2026-11-23-podcast-links-design.md`: Spotify and Apple Podcasts links.
- The current `src/*.js` and `test/*.js`. Where this plan says "port", the JS file and its tests are the exact reference: same values, same copy, same edge cases.

## Global Constraints

- macOS 15.0 minimum (`LSMinimumSystemVersion` 15.0), arm64 only. The Electron app requires 13.3, so the README and the release notes must say that 2.0 needs macOS 15.
- Bundle identifier `com.transcriber.app`, product name `Transcriber`.
- No Xcode required: build with `swift build`, test with `mac/scripts/test.sh`, bundle with `mac/scripts/bundle.sh`. Only the Command Line Tools are installed on the dev machine.
- The user data directory is `~/Library/Application Support/transcriber/`, lowercase, because that's Electron's `userData` folder name. Its files keep their formats: `config.json`, `history.json`, `models/<ggml file>`, `bin/yt-dlp`, `bin/yt-dlp-meta.json`. The Swift app must read files the Electron app wrote, and vice versa. Config keys the Swift app doesn't use (`anthropicKeyEnc`, `lastDialogDir`, anything unknown) survive every save.
- External tools are always launched with an argument array via `Process`, never through a shell.
- whisper.cpp is pinned to tag `v1.9.1` from `https://github.com/ggml-org/whisper.cpp`, the version the Electron app ships. It's built static (`-DBUILD_SHARED_LIBS=OFF`) with `-DCMAKE_OSX_DEPLOYMENT_TARGET=15.0`. ffmpeg is the `ffmpeg-static` release `b6.1.1`, asset `ffmpeg-darwin-arm64.gz`.
- Network endpoints:
  - Models: `https://huggingface.co/ggerganov/whisper.cpp/resolve/main/<file>`.
  - yt-dlp: `https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest`, asset `yt-dlp_macos`, re-checked at most every 24 h.
  - Update check: `https://api.github.com/repos/iykcir/transcriber/releases/latest`.
  - Podcasts: `https://itunes.apple.com/lookup`, `https://itunes.apple.com/search`, `https://open.spotify.com/episode/<id>`, `https://podcasts.apple.com/...` episode pages, and each show's RSS feed.
  - Summaries: `POST https://api.anthropic.com/v1/messages`.
- Summaries use model `claude-opus-5-5`, as in `src/summarize.js`. Changing the model is out of scope.
- All user-facing strings that exist in the Electron app are copied verbatim: error messages, progress labels, notification text, export headings, summary and podcast copy. The recording messages come from `src/renderer.js:142-181`, not from older docs.
- **Decided changes from the Electron app.** Confirm each with the user before the task named.
  - Before Task 22: "Translate to English" after transcription uses Apple's on-device Translation framework instead of the unofficial Google endpoint.
  - Before Task 14: the Anthropic API key is stored in the Keychain as a generic password (service `com.transcriber.app`, account `anthropic-api-key`) instead of Electron's `safeStorage` blob in `config.json`. Swift can't read Electron's blob without Keychain prompts tied to the Electron app's signature, so users enter their key once more after switching. Electron's `anthropicKeyEnc` stays in `config.json`, untouched, so going back to Electron keeps working. Saved summaries don't need the key, so they still show either way.
  - Before Task 10: Word export writes the .docx package by hand and zips it with `/usr/bin/zip`.
  - Recordings are written as AAC `.m4a` instead of WebM. Nothing user-visible changes.
  - The Overview / Notes choice and the collapsed card are remembered in `UserDefaults` (keys `summaryKind`, `summaryCollapsed`) instead of the renderer's `localStorage`. They aren't migrated; both default as in Electron.

## UI changes since the UI spec

These shipped after the UI spec was written (commits `58a86d2`, `9d0cfe3`, `d57b373`). Where they conflict with the spec, they win.

- **Transcript toolbar:** Translate, Summarize, Copy and Export share one toolbar above the transcript. Export is no longer in the title bar.
- **Export menu labels:** `Plain text .txt`, `Markdown .md`, `Word .docx`, `Subtitles .srt`, `PDF .pdf` (`src/index.html:1263-1267`).
- **Progress:** a slim progress bar under the controls replaces the fill inside the Transcribe button. The label is still `progressText`.
- **Live transcript:** while whisper runs, each segment appears under the controls as it's written, and a sweep moves across the waveform at the latest segment's end time. The finished transcript replaces the preview.
- **Trim:** the waveform is tinted only once a trim is set. Handles have a grabbable tab. Until a trim is set, the label hints at dragging; once set, it offers **Reset**.
- **Translate toggle:** whisper's Translate to English is a toggle next to the Language picker (setting `translate`), not in Settings.
- **Translate button:** the after-the-fact Translate button shows only when the output may not be English, that is, when the toggle is off and the language isn't `en` (`src/renderer.js:697`).
- **Summarize button:** shown disabled without an API key, with a tooltip pointing to Settings.
- **Settings groups:**
  - **Transcripts:** Include timestamps; Remove filler words (uh, um); Keep recent transcripts on this Mac.
  - **Summaries:** Anthropic API key; Summarize automatically after transcribing; Make Overview / Notes.
  - **App:** Check for updates on launch.
- **Reading width:** the transcript, live preview and summary card are capped at a readable width.
- **Recents:** recents sit in a card. Each row has a file or link icon and a word count. The drop zone keeps a fixed height while recents show.
- **Stats:** the transcript footer shows `statsLabel` (words and audio length) instead of characters.
- **Model labels:** `Tiny · fastest, rough`, `Base · fast, good`, `Small · balanced`, `Medium · slower, accurate`, `Turbo · most accurate`.

## Review Focus

1. **Existing users' data:**
   - Electron's `history.json` loads, including entries with the old single `summary` field (read as the overview), entries with `summaries`, and summaries saved without a `kind`.
   - Electron's `config.json` loads, including unknown keys, `anthropicKeyEnc`, `lastDialogDir` and a model name the app doesn't know. Saving settings keeps all of those keys.
   - Existing models in `transcriber/models/` are found, not downloaded again.

   *(Tests in Tasks 4 and 5.)*
2. **Awkward file names:** paths with spaces, quotes, `–` dashes and non-ASCII characters (`Talk – O'Brien é.aiff`) transcribe correctly. *(Test in Task 15.)*
3. **Cancel at any phase** leaves nothing behind:
   - Cancelling during conversion, inference or a YouTube download leaves no `whisper-*.wav`, `-raw.*` or `.part` file in the temp dir and no running child process.
   - Cancelling a summary sends no further requests.

   *(Tests in Tasks 11, 14 and 15.)*
4. **Late results after the user moved on:** if the user loads other media or closes the file first, a late summary, podcast resolution, waveform or live segment is thrown away. It never lands on the new media or its history entry. *(Test in Task 17.)*
5. **Large output on both pipes:** a child process that writes megabytes to stdout and stderr at once (long whisper runs, raw PCM for waveforms) neither deadlocks nor loses data. *(Test in Task 11.)*

---

## File Structure

```
mac/
  Package.swift
  VERSION                         # marketing version, e.g. 2.0.0
  Transcriber.entitlements
  Info.plist.template
  scripts/
    test.sh                       # swift test, adding CLT Testing.framework flags when needed
    vendor.sh                     # builds whisper-cli, fetches ffmpeg → mac/vendor/bin (gitignored)
    bundle.sh                     # release build → mac/dist/Transcriber.app (signed ad hoc)
    run.sh                        # bundle.sh then open the app
    dmg.sh                        # Transcriber.app → mac/dist/Transcriber-<version>.dmg
  Sources/TranscriberCore/
    WhisperArgs.swift                                 # Task 1
    TranscriptText.swift                              # Task 2
    PeakAccumulator.swift                             # Task 3
    SummaryModels.swift, HistoryStore.swift           # Task 4
    AppPaths.swift, Settings.swift                    # Task 5
    UiLogic.swift, JobNotice.swift                    # Task 6
    UpdateCheck.swift, HTTP.swift                     # Task 7
    Summaries/SummaryRequest.swift, Summaries/SummaryText.swift,
    Summaries/SummaryCardLogic.swift                  # Task 8
    Export/TextExports.swift                          # Task 9
    Export/DocxExport.swift, Export/PdfExport.swift   # Task 10
    Process/ProcessRunner.swift, Process/ToolPaths.swift   # Task 11
    ModelDownloader.swift, YtDlpManager.swift         # Task 12
    Podcast/PodcastLink.swift, Podcast/PodcastParsing.swift,
    Podcast/PodcastResolver.swift                     # Task 13
    Summaries/APIKeyStore.swift, Summaries/ClaudeSummarizer.swift   # Task 14
    TranscriptionEngine.swift                         # Tasks 15–16
    AppModel.swift                                    # Task 17
  Sources/Transcriber/
    TranscriberApp.swift, AppCommands.swift, SettingsView.swift,
    DockProgress.swift, Notifier.swift, AboutPanel.swift      # Task 17
    ContentView.swift, DropZoneView.swift, LoadedBar.swift,
    ControlsBar.swift, ProgressStrip.swift, LivePreview.swift,
    TranscriptToolbar.swift, TranscriptView.swift, ExportMenu.swift,
    RecentsList.swift, ErrorBanner.swift                      # Task 18
    WaveformTrimView.swift, MediaPreview.swift                # Task 19
    MicRecorder.swift, SystemAudioRecorder.swift              # Task 20
    SummaryCard.swift                                         # Task 21
    Translator.swift                                          # Task 22
  Tests/TranscriberCoreTests/      # one <Name>Tests.swift per core file
    Fixtures/electron-history.json, Fixtures/electron-config.json,
    Fixtures/podcast/              # copied from test/fixtures/podcast
```

---

### Task 0: Package scaffold and test runner

**Files:**
- Create: `mac/Package.swift`, `mac/VERSION` (`2.0.0`), `mac/scripts/test.sh`, `mac/Sources/TranscriberCore/Core.swift`, `mac/Sources/Transcriber/TranscriberApp.swift`, `mac/Tests/TranscriberCoreTests/SmokeTests.swift`
- Modify: `.gitignore` (add `mac/.build/`, `mac/vendor/`, `mac/dist/`)

**Interfaces:**
- Produces: library `TranscriberCore`, executable `Transcriber`, test target `TranscriberCoreTests` (resources: `Fixtures/`). `public let coreVersion = "2.0.0"` is only a placeholder for the smoke test and is deleted in Task 1.

- [ ] **Step 1:** Write `Package.swift`: tools 6.0, `platforms: [.macOS(.v15)]`, the three targets above, test target `resources: [.copy("Fixtures")]`.
- [ ] **Step 2:** Write `scripts/test.sh`. When `xcode-select -p` is `/Library/Developer/CommandLineTools`, it passes `-Xswiftc -F$F -Xlinker -rpath -Xlinker $F` with `F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks`. It forwards `"$@"` to `swift test` and runs from `mac/` regardless of cwd.
- [ ] **Step 3:** Smoke test `@Test func packageBuilds() { #expect(coreVersion == "2.0.0") }`. The app target is a `WindowGroup { Text("Transcriber") }`.
- [ ] **Step 4:** Run `mac/scripts/test.sh` → `1 test … passed`. Run `swift build --package-path mac` → `Build complete!`
- [ ] **Step 5:** Commit `Scaffold Swift package for native rewrite`.

### Task 1: Whisper arguments and model files

**Files:** Create `Sources/TranscriberCore/WhisperArgs.swift`, `Tests/TranscriberCoreTests/WhisperArgsTests.swift`. Delete `Core.swift`/`SmokeTests.swift`.

**Interfaces:**
- Produces:
  - `public enum WhisperModel: String, CaseIterable, Codable, Sendable { case tiny, base, small, medium, turbo; public var fileName: String; public var displayName: String }`
  - `public let maxPromptChars = 600`
  - `public struct WhisperOptions: Sendable { modelPath: String; wavPath: String; language: String; includeTimestamps: Bool; translate: Bool; prompt: String; arch: String = WhisperOptions.currentArch }`
  - `public func buildWhisperArgs(_ o: WhisperOptions) -> [String]`

- [ ] **Step 1:** Port `test/whisper-args.test.js` 1:1 into Swift Testing. Same assertions: `WhisperModel.turbo.fileName == "ggml-large-v3-turbo-q5_0.bin"`, `-ml` `"0"`/`"60"`, `-ng` only when arch ≠ `arm64`, `--no-prints` only for a non-auto language, `--prompt` trimmed and capped at 600, and absent for blank. Test the empty string `""` for both blank and missing (there is no `undefined` in Swift). Add `WhisperModel.tiny.displayName == "Tiny · fastest, rough"`.
- [ ] **Step 2:** Run `mac/scripts/test.sh --filter WhisperArgs` → fails to compile (missing symbols).
- [ ] **Step 3:** Implement by porting `src/whisper-args.js`. Argument order must be identical. `currentArch` comes from `#if arch(arm64)`. Display names are the picker labels in `src/index.html:1195-1199`.
- [ ] **Step 4:** Run the filtered tests → PASS.
- [ ] **Step 5:** Commit `Port whisper argument building to Swift`.

### Task 2: Transcript text (reflow, filler removal, segments, word counts)

**Files:** Create `TranscriptText.swift`, `TranscriptTextTests.swift`.

**Interfaces:**
- Produces:
  - `public struct Segment: Equatable, Sendable { public var start: Double; public var end: Double; public var text: String }`
  - `public func parseSegment(_ line: String) -> Segment?`
  - `public func reflowSegments(_ raw: String, minPara: Int = 300, maxPara: Int = 600, pauseSec: Double = 2) -> String`
  - `public func removeFillers(_ text: String) -> String`, `public func removeFillersFromRaw(_ raw: String) -> String`
  - `public func detectedLanguage(_ stderr: String) -> String?`
  - `public func countWords(_ text: String) -> Int`, ported from `src/ui-logic.js:217-231`. It lives here because history (Task 4) needs it.

- [ ] **Step 1:** Port every case of `test/transcript-text.test.js`, keeping the same `seg`/`ts`/`raw` helpers and the same expected strings, including the `keep` sentence, the filler-only-line drop and the `parseSegment` cases. Port the `countWords` cases from `test/ui-logic.test.js` (timestamps ignored, `'`/`’`/`-` inside words).
- [ ] **Step 2:** Run the filtered tests → fail.
- [ ] **Step 3:** Port `src/transcript-text.js` using `Regex` literals with the same patterns (`SEGMENT_RE`, `SENTENCE_END_RE`, `FILLER_RE`, `TOKEN_RE`, `ENDS_SENTENCE_RE`). Measure paragraph length with `.count`. `FILLER_RE` is case-insensitive. `countWords` uses `TIMESTAMP_RE` and the `\p{L}\p{N}` word pattern from `src/ui-logic.js`.
- [ ] **Step 4:** Tests → PASS.
- [ ] **Step 5:** Commit `Port transcript reflow, filler removal and segment parsing`.

### Task 3: Waveform peak accumulator

**Files:** Create `PeakAccumulator.swift`, `PeakAccumulatorTests.swift`.

**Interfaces:**
- Produces: `public struct PeakAccumulator: Sendable { public init(sampleRate: Int, blockSize: Int = 64); public mutating func push(_ chunk: Data); public mutating func finish(bucketCount: Int) -> Waveform }` and `public struct Waveform: Equatable, Sendable { public var peaks: [Double]; public var duration: Double }`

- [ ] **Step 1:** Port `test/peaks.test.js`, including the odd-byte chunk splits (`cuts = [1, 3, 777, 1001, 4095, 9999, 18001]`) and the empty-input result `Waveform(peaks: [0], duration: 0)`. A `Data` slice with a non-zero `startIndex` takes the place of the odd-`byteOffset` case.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Port `src/peaks.js`. Read samples as little-endian `Int16` byte pairs so alignment can't matter, carry an odd trailing byte forward, and use `abs` on `Int32` so `-32768` maps to `1.0`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Port waveform peak accumulator`.

### Task 4: Summary data types and history store

**Files:** Create `SummaryModels.swift`, `HistoryStore.swift`, `HistoryStoreTests.swift`, `Fixtures/electron-history.json`. The fixture has three entries copied in shape from a real Electron `history.json`, all with a lowercase UUID `id` and `createdAt` in epoch **milliseconds**:
- one with the old single `summary` (no `kind`) and an extra unknown key `"pinned": true`,
- one with `summaries: {overview, notes}`, where the notes topics have `points`,
- one with neither.

**Interfaces:**
- Consumes: `countWords` (Task 2).
- Produces:
  - `public enum SummaryKind: String, Codable, Sendable { case overview, notes }`
  - `public struct SummaryTopic: Codable, Equatable, Sendable { title: String; startSec: Double?; points: [String]? }`
  - `public struct Summary: Codable, Equatable, Sendable { kind: SummaryKind; overview: String; topics: [SummaryTopic]; createdAt: Int64 /* ms */ }`. A missing `kind` decodes as `.overview`.
  - `public struct Summaries: Codable, Equatable, Sendable { overview: Summary?; notes: Summary?; subscript(kind: SummaryKind) -> Summary? { get set } }`
  - `public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable { id, name, fileName, source: String; createdAt: Int64; text: String; summaries: Summaries }`. Decoding reads `summaries`, or else a legacy `summary` as `Summaries(overview: summary)`, or else empty.
  - `public struct HistorySummary: Equatable, Identifiable, Sendable { id, name, fileName, source: String; createdAt: Int64; chars: Int; words: Int }`
  - `public final class HistoryStore: @unchecked Sendable`:
    - `public init(fileURL: URL, limit: Int = 25, now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) })`
    - `list() -> [HistorySummary]`, `get(_ id: String) -> HistoryEntry?`
    - `@discardableResult add(name:fileName:source:text:) -> String`
    - `@discardableResult update(_ id: String, text: String) -> Bool`
    - `@discardableResult updateSummary(_ id: String, kind: SummaryKind, summary: Summary?) -> Bool`
    - `remove(_ id: String)`, `clear()`

    Access is serialized by an internal lock.

- [ ] **Step 1:** Port `test/history.test.js` 1:1, including:
  - an old `summary` reads as the overview,
  - `updateSummary` on one kind leaves the other alone,
  - `nil` clears a kind,
  - the rewritten entry has `summaries` and no `summary` key.

  Add `readsElectronHistoryFile`:
  - Copy the fixture to a temp dir.
  - `list()` returns all three entries newest first, with the correct `chars` and `words`.
  - `get` returns the text and the summaries, including the notes points.
  - After `add`, the file still decodes as a JSON array whose entries keep the field names `id,name,fileName,source,createdAt,text`, plus `summaries` where one was written.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Port `src/history.js`. Write a temp file then rename (`FileManager.replaceItemAt`, or write to `.tmp` then `rename(2)`). A missing or corrupt file reads as `[]`. New ids are `UUID().uuidString.lowercased()`. Encode `summaries` only when it isn't empty, so untouched entries keep their Electron shape.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Port recent-transcripts store with summaries`.

### Task 5: App paths and settings

**Files:** Create `AppPaths.swift`, `Settings.swift`, `SettingsTests.swift`, `Fixtures/electron-config.json`:

```json
{"language":"fr","model":"large","timestamps":true,"autoSummarize":true,"autoSummarizeKind":"bogus","anthropicKeyEnc":"djEwAAAA","lastDialogDir":"/Users/x/Desktop","windowBounds":{"w":900}}
```

**Interfaces:**
- Consumes: `SummaryKind` (Task 4).
- Produces:
  - `public struct AppPaths: Sendable { public let root: URL; public static let standard: AppPaths /* ~/Library/Application Support/transcriber */; public var models: URL; public var history: URL; public var config: URL; public var bin: URL }`
  - `public struct Settings: Equatable, Sendable { var language = "auto"; var timestamps = false; var model: WhisperModel = .base; var translate = false; var checkUpdates = true; var prompt = ""; var keepHistory = true; var removeFillers = true; var autoSummarize = false; var autoSummarizeKind: SummaryKind = .overview }`
  - `public final class SettingsStore: @unchecked Sendable { public init(fileURL: URL); public func load() -> Settings; public func save(_ s: Settings) }`
  - `public let supportedLanguages: [(code: String, name: String)]`, listing auto-detect plus the 14 from `src/index.html:1202-1216`, in that order.

- [ ] **Step 1:** Tests:
  - A missing file → `Settings()` defaults.
  - The fixture → `language == "fr"`, `timestamps == true`, `model == .base` (unknown model falls back), `autoSummarize == true`, `autoSummarizeKind == .overview` (anything but `"notes"`), `keepHistory == true`.
  - `save`, then read the raw JSON → `windowBounds`, `anthropicKeyEnc` and `lastDialogDir` are unchanged, and `checkUpdates:false` round-trips.
  - JSON key names are exactly `language,timestamps,model,translate,checkUpdates,prompt,keepHistory,removeFillers,autoSummarize,autoSummarizeKind`.
  - `AppPaths.standard.root.lastPathComponent == "transcriber"`.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Implement:
  - Decode via `JSONSerialization` into `[String: Any]` so unknown keys survive.
  - `save` merges into the existing object (the same merge `writeConfig` does in `src/main.js:30-33`) and writes pretty-printed JSON.
  - Defaults match `get-settings` in `src/main.js:181-196`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Add settings store compatible with Electron config.json`.

### Task 6: UI logic and job notices

**Files:** Create `UiLogic.swift`, `JobNotice.swift`, `UiLogicTests.swift`, `JobNoticeTests.swift`.

**Interfaces:**
- Produces:
  - `public enum AppState: Sendable { case empty, recording, resolving, loaded, transcribing, transcribed }`. `.resolving` is the "Finding episode…" state: Transcribe is disabled.
  - `public enum ProgressPhase: Sendable { case download, transcribe }`
  - `public func progressText(_ phase: ProgressPhase, _ pct: Int, isStream: Bool) -> String`
  - `public func relativeTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String`, always formatted with locale `en_US`
  - `public func canLoadMedia(_ s: AppState) -> Bool`
  - `public func hasSpokenText(_ text: String) -> Bool`, `public func formatTopicTime(_ sec: Double?) -> String`, `public func statsLabel(words: Int, durationSec: Double = 0) -> String`
  - `public struct CommandAvailability: Equatable { public init(state: AppState, settingsOpen: Bool); public let transcribe, export, copy: Bool }` replaces `shortcutAction`. Escape handling is native in SwiftUI. `isCancelledError` and `errorMessage` are not ported (Swift uses `CancellationError` and `LocalizedError`).
  - `public enum JobOutcome: Sendable { case done, failed, cancelled }`, `public struct JobNotice: Equatable { title, body: String }`, `public func jobNotice(outcome: JobOutcome, name: String?, focused: Bool) -> JobNotice?`

- [ ] **Step 1:** Port from `test/ui-logic.test.js`:
  - The `progressText`, `canLoadMedia` and `relativeTime` cases. Use the same dates: now = 2026-10-21 15:00 local → `Just now`, `5 min ago`, `3 hr ago`, `Yesterday`, `Oct 3`, `Dec 30, 2025`.
  - The `hasSpokenText`, `formatTopicTime` and `statsLabel` cases (`1,204 words · 12:05`).

  Port `test/notify.test.js`. Test `CommandAvailability`:
  - Transcribe is available only in `.loaded`, not in `.resolving`.
  - Export and copy are available only in `.transcribed`.
  - Everything is false while `settingsOpen`.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Implement. The progress strings use the `…` character, exactly as in JS.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Port UI state logic and job notices`.

### Task 7: Update check

**Files:** Create `HTTP.swift`, `UpdateCheck.swift`, `UpdateCheckTests.swift`.

**Interfaces:**
- Produces:
  - `public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)` and `public let defaultFetch: Fetch` (wraps `URLSession.shared.data(for:)`)
  - `public func isNewerVersion(_ candidate: String?, than current: String) -> Bool`
  - `public struct AvailableUpdate: Equatable, Sendable { version: String; url: URL }`
  - `public func checkForUpdate(currentVersion: String, fetch: Fetch = defaultFetch) async -> AvailableUpdate?`

- [ ] **Step 1:** Port `test/update-check.test.js` with a fake `Fetch`: `HTTPURLResponse` status 200/403, a thrown error, `{}`, and `tag_name: "v9.9.9/../../evil"` → nil. Also check that the request URL is the latest-release endpoint, `timeoutInterval == 10`, and the headers `Accept: application/vnd.github+json` and `User-Agent: transcriber-app`.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Port `src/update-check.js`. The release URL is built from the validated tag: `https://github.com/iykcir/transcriber/releases/tag/<tag>`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Port GitHub update check`.

### Task 8: Summary request, normalizing, text and card logic

**Files:** Create `Summaries/SummaryRequest.swift`, `Summaries/SummaryText.swift`, `Summaries/SummaryCardLogic.swift`, `SummaryRequestTests.swift`, `SummaryTextTests.swift`, `SummaryCardLogicTests.swift`.

**Interfaces:**
- Consumes: `Summary`, `SummaryKind`, `Summaries` (Task 4), `formatTopicTime`, `hasSpokenText` (Task 6).
- Produces:
  - `public let summaryModel = "claude-opus-5-5"` and `public let summaryBeta = "server-side-fallback-2026-07-01"`
  - `public func summaryRequestBody(_ transcript: String, kind: SummaryKind) -> Data`. The JSON has exactly the keys of `buildSummaryRequest` in `src/summarize.js:83-98` except `betas`, which travels as a header (Task 14):
    - `model`
    - `max_tokens` 16000
    - `fallbacks` `"default"`
    - `output_config` `{effort: "low", format: {type: "json_schema", schema}}`
    - `system`
    - `messages` `[{role: "user", content: transcript}]`

    `SUMMARY_SCHEMA`, `NOTES_SCHEMA`, `SYSTEM_PROMPT` and `NOTES_PROMPT` are copied verbatim from `src/summarize.js:9-81`.
  - `public func normalizeSummary(_ raw: Any, kind: SummaryKind, now: () -> Int64) throws -> Summary`
  - `public func summaryReplyText(_ content: [[String: Any]]) -> String?` returns the last `text` block after the last `fallback` block (`src/summarize.js:189-192`).
  - `public func summaryHeading(_ s: Summary) -> String`, `public func summaryToText(_ s: Summary) -> String`, `public func summaryToMarkdown(_ s: Summary) -> String`
  - `public func otherKind(_ k: SummaryKind) -> SummaryKind`
  - `public func pickSummaryKind(summaries: Summaries, running: SummaryKind?, lastChosen: SummaryKind) -> SummaryKind`
  - `public enum SummaryCardState: Sendable { case hidden, running, error, summary, empty }`
  - `public struct SummaryView: Equatable, Sendable { card: SummaryCardState; showSummarizeButton, summarizeEnabled, canRegenerate, canMake: Bool; blockedBy: SummaryKind?; showError: Bool; errorText: String }`
  - `public func summaryView(hasKey: Bool, summaries: Summaries, shown: SummaryKind, running: SummaryKind?, errors: [SummaryKind: String]) -> SummaryView`
  - `public func exportSummary(_ s: Summaries, shown: SummaryKind) -> Summary?`
  - `public func shouldAutoSummarize(autoSummarize: Bool, hasKey: Bool, text: String, sameMedia: Bool) -> Bool`

- [ ] **Step 1:** Port the pure parts of `test/summarize.test.js`:
  - Request: the notes schema requires `points`; the overview request is unchanged.
  - Normalizing: trim; drop empty points and the model's leading bullets (`-5%` survives); cap at 6 or 8 topics and 8 points; a notes topic with no points keeps `[]`; an invalid overview throws.
  - `summaryToText` and `summaryToMarkdown`, with and without points, under each heading.
  - The fallback reply case.

  Decode `summaryRequestBody` with `JSONSerialization` and assert each key above. Port the `summaryView`, `pickSummaryKind`, `exportSummary` and `shouldAutoSummarize` cases from `test/ui-logic.test.js` 1:1.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Port `buildSummaryRequest`, `normalizeSummary`, `normalizePoints`, `summaryHeading`, `summaryToText`, `summaryToMarkdown` from `src/summarize.js`, and the summary functions in `src/ui-logic.js:84-162`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Port summary request, normalizing and card logic`.

### Task 9: Text, Markdown and SRT export

**Files:** Create `Export/TextExports.swift`, `TextExportsTests.swift`.

**Interfaces:**
- Consumes: `Summary`, `summaryToText`, `summaryToMarkdown` (Task 8).
- Produces:
  - `public enum ExportFormat: String, CaseIterable, Sendable { case txt, md, docx, srt, pdf; public var ext: String; public var menuTitle: String /* Plain text, Markdown, Word, Subtitles, PDF */; public var saveTitle: String /* Text, Markdown, Word Document, Subtitles, PDF */; public var contentType: UTType }`. The order is the menu's.
  - `public func transcribedOnLine(_ date: Date) -> String` → `"Transcribed on October 28, 2026"` (en_US, `MMMM d, y`)
  - `public func exportText(_ transcript: String, summary: Summary?) -> String`
  - `public func exportMarkdown(_ transcript: String, title: String, date: Date, summary: Summary?) -> String`
  - `public func exportSRT(_ transcript: String) -> String`

- [ ] **Step 1:** Port `test/export.test.js`: both SRT cases and the TXT and Markdown cases with and without a summary (overview and notes), using the same strings. Add `exportMarkdown("  body \n", title: "Talk", date: <2026-10-28>, summary: nil) == "# Talk\n\n*Transcribed on October 28, 2026*\n\n---\n\nbody\n"`.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Port `exportSRT`, `exportMarkdown` and `buildTxt` from `src/export.js:171-214`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Port text, Markdown and SRT export`.

### Task 10: Word and PDF export

**Files:** Create `Export/DocxExport.swift`, `Export/PdfExport.swift`, `DocxExportTests.swift`, `PdfExportTests.swift`.

**Interfaces:**
- Consumes: `transcribedOnLine` (Task 9), `summaryHeading`, `formatTopicTime` (Tasks 6, 8).
- Produces: `public func exportDOCX(_ transcript: String, title: String, date: Date, summary: Summary?, to url: URL) throws`, `public func exportPDF(_ transcript: String, title: String, date: Date, summary: Summary?, to url: URL) throws`

- [ ] **Step 1:** Tests.
  - DOCX: export `"Line <one> & \"two\"\nSecond"` with title `"Q&A"`. Then `/usr/bin/unzip -p out.docx word/document.xml` contains `Q&amp;A`, `Line &lt;one&gt; &amp; &quot;two&quot;`, `Transcribed on`, two body `<w:p>` paragraphs after the date, and `w:val="Heading1"`. `unzip -l` lists `[Content_Types].xml`, `_rels/.rels`, `word/document.xml`, `word/styles.xml`.
  - DOCX with a notes summary: `document.xml` contains `w:val="Heading2"`, the heading `Notes`, the topic time in a bold run, and each point paragraph with `<w:ind w:left="720"/>`.
  - PDF: a 20 000-word transcript gives `PDFDocument(url:)!.pageCount > 1`. Page 1's `string` contains the title, `Transcribed on` and `Page 1 of N`, and the last page contains `Page N of N`.
  - PDF with a summary: page 1 contains `Summary`, the overview and `•  0:04  ` before the first topic title.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** DOCX: write the four XML parts into a temp dir and run `/usr/bin/zip -X -r out.docx [Content_Types].xml _rels word` with the temp dir as cwd, via `Process` with an argument array. Formatting matches `exportDOCX` in `src/export.js:110-169`:
  - Times New Roman throughout.
  - Title: bold, `w:sz` 48, `Heading1`, spacing after 80.
  - Date: italic, color `666666`, size 20, spacing after 240.
  - Summary heading: `Heading2`, bold, size 28, spacing after 120. Then the overview (spacing after 120), then one paragraph per topic: `•  `, the time bold followed by two spaces, then the title, spacing after 60. Each point is `–  point`, indent left 720, spacing after 40. An empty paragraph with spacing after 240 ends the section.
  - Body: one paragraph per line, size 24, spacing after 120, `xml:space="preserve"`.

  PDF: a Core Text frame-per-page layout into a `CGContext(url:mediaBox:)` PDF context, then a second pass for the page footers. Letter 612×792, margins 72.
  - Title: Times-Bold 20.
  - Date: Times-Roman 11, `#666666`.
  - Divider: 0.5 pt `#cccccc`.
  - Summary (`src/export.js:51-70`): heading Times-Bold 14, `#1a1a1a`; overview Times-Roman 12, line spacing 4; topic lines `•  <time>  <title>`, line spacing 2; points `–  <point>` indented 18 pt; then another divider.
  - Body: Times-Roman 12, `#1a1a1a`, line spacing 4.
  - Footer: `Page i of n`, Times-Roman 10, `#999999`, centered at y = 50 from the bottom.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Add Word and PDF export`.

### Task 11: Vendored tools, tool paths and the process runner

**Files:** Create `scripts/vendor.sh`, `Process/ProcessRunner.swift`, `Process/ToolPaths.swift`, `ProcessRunnerTests.swift`, `ToolPathsTests.swift`.

**Interfaces:**
- Produces:
  - `public struct ProcessResult: Sendable { status: Int32; stdout: Data; stderr: Data }`
  - `public func runProcess(_ executable: URL, _ args: [String], environment: [String: String]? = nil, collectStdout: Bool = true, onLaunch: (@Sendable (pid_t) -> Void)? = nil, onStdout: (@Sendable (Data) -> Void)? = nil, onStderr: (@Sendable (Data) -> Void)? = nil) async throws -> ProcessResult`. When the calling task is cancelled it sends SIGTERM, then SIGKILL after 2 s, waits for exit and throws `CancellationError`.
  - `public struct ToolPaths: Sendable { whisperCLI: URL; ffmpeg: URL; public static func bundled(_ b: Bundle = .main) -> ToolPaths /* Contents/Helpers */; public static func fromEnvironment() -> ToolPaths? /* $TRANSCRIBER_HELPERS dir */ }`
  - `public func findExecutable(_ name: String, path: String?, extraDirs: [String] = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin"]) -> URL?`

- [ ] **Step 1:** `vendor.sh`:
  - Shallow-clone `https://github.com/ggml-org/whisper.cpp` at tag `v1.9.1` into `mac/vendor/whisper.cpp`.
  - Build: `cmake -B build -DBUILD_SHARED_LIBS=OFF -DGGML_METAL_EMBED_LIBRARY=ON -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 && cmake --build build --config Release -j`. Copy `build/bin/whisper-cli` to `mac/vendor/bin/`.
  - Download `https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-arm64.gz`, gunzip it to `mac/vendor/bin/ffmpeg` and `chmod 755`.
  - Idempotent: skip a binary that already exists.

  Run it. `mac/vendor/bin/whisper-cli --help` and `mac/vendor/bin/ffmpeg -version` both exit 0. `otool -l mac/vendor/bin/whisper-cli | grep minos` prints `15.0`.
- [ ] **Step 2:** Write the failing tests:
  - `runsAndCollects`: `/bin/echo hi` → status 0, stdout `"hi\n"`.
  - `bothPipesLargeNoDeadlock`: `/bin/sh -c 'head -c 4000000 /dev/zero; head -c 4000000 /dev/zero >&2'` (the shell is the *test's* child process, not app code) → stdout.count == 4_000_000 and stderr.count == 4_000_000, within a 20 s time limit.
  - `streamsWithoutCollecting`: `collectStdout: false` → `onStdout` chunks total 4 000 000 and `result.stdout` is empty.
  - `cancelKillsChild`: start `/bin/sleep 30` in a `Task`, cancel after 0.2 s → throws `CancellationError` within 3 s, and `kill(pid, 0)` then fails (the pid comes from `onLaunch`).
  - `argvNotShell`: `/bin/echo` with the argument `"$(rm -rf x); 'q'"` echoes it literally.
  - `findsHomebrewToolWithMinimalPath`: create a temp dir holding an executable `yt-dlp`. `findExecutable("yt-dlp", path: "/usr/bin:/bin", extraDirs: [tmp])` returns it, and returns nil when extraDirs is empty.
- [ ] **Step 3:** Run → fail.
- [ ] **Step 4:** Implement. Read both pipes on their own `readabilityHandler`s, finish on `terminationHandler`, and drain the remaining data after exit. Wrap the run in `withTaskCancellationHandler`. `ToolPaths.bundled` points at `Bundle.main.bundleURL/Contents/Helpers/{whisper-cli,ffmpeg}`.
- [ ] **Step 5:** Run → PASS.
- [ ] **Step 6:** Commit `Add vendored tool build, tool paths and cancellable process runner`.

### Task 12: Model downloader and yt-dlp manager

**Files:** Create `ModelDownloader.swift`, `YtDlpManager.swift`, `ModelDownloaderTests.swift`, `YtDlpManagerTests.swift`.

**Interfaces:**
- Consumes: `AppPaths` (Task 5), `Fetch` (Task 7), `findExecutable` (Task 11).
- Produces:
  - `public typealias Download = @Sendable (URL, _ progress: @escaping @Sendable (Int) -> Void) async throws -> URL /* temp file */`. The default uses `URLSession.download(from:delegate:)` and reports a whole-percent value when `Content-Length` is known.
  - `public struct ModelDownloader: Sendable { public init(modelsDir: URL, baseURL: URL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main")!, download: Download = defaultDownload); public func isDownloaded(_ m: WhisperModel) -> Bool; public func ensure(_ m: WhisperModel, onProgress: @escaping @Sendable (Int) -> Void) async throws -> URL }`
  - `public actor YtDlpManager { public init(binDir: URL, fetch: Fetch = defaultFetch, download: Download = defaultDownload, now: @escaping @Sendable () -> Date = { .now }, systemPath: String? = ProcessInfo.processInfo.environment["PATH"]); public func ensure() async -> URL? }`

- [ ] **Step 1:** Write the failing tests.
  - Model:
    - A file already present at `models/ggml-base.bin` → `download` is never called and the result is that path.
    - Success → the final file exists, no `.download` file remains, and progress reports reach 100.
    - `download` throws → no final file and no `.download` file.
    - A stale `ggml-base.bin.download` left over from a crash is not treated as the model.
  - yt-dlp:
    - Binary present and `yt-dlp-meta.json` `{"tag":"2026.10.01","checkedAt":<now-1h ms>}` → no fetch.
    - Stale check with the same tag → no download, and `checkedAt` is updated.
    - Newer tag → downloads the `yt-dlp_macos` asset, sets mode 0755 and writes the meta.
    - Fetch throws with no binary and a `systemPath` holding a fake `yt-dlp` → returns the system one.
    - Nothing anywhere (and `extraDirs` empty via an internal init) → nil.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Implement by porting `downloadModel` and `ensureYtdlp` from `src/transcribe.js:43-185`. Write to `<file>.download` and move it into place. The meta JSON keys `tag` and `checkedAt` (ms) stay the same so the Electron app's file is reused.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Add model downloader and managed yt-dlp`.

### Task 13: Spotify and Apple Podcasts links

**Files:** Create `Podcast/PodcastLink.swift`, `Podcast/PodcastParsing.swift`, `Podcast/PodcastResolver.swift`, `PodcastLinkTests.swift`, `PodcastResolverTests.swift`. Copy `test/fixtures/podcast/*` to `Tests/TranscriberCoreTests/Fixtures/podcast/`.

**Interfaces:**
- Consumes: `Fetch` (Task 7).
- Produces:
  - `public enum PodcastLinkKind: Equatable, Sendable { case spotify(episodeId: String), apple(showId: String, episodeId: String, country: String), spotifyShort, spotifyShow, appleShow }`
  - `public func podcastLinkKind(_ url: String) -> PodcastLinkKind?`
  - `public struct ResolvedEpisode: Equatable, Sendable { mediaURL: URL; title: String; show: String; service: String /* "Spotify" or "Apple Podcasts" */ }`
  - `public enum PodcastError: LocalizedError, Equatable { case showLink, spotifyUnreadable, showNotFound, episodeNotFound, subscribersOnly, network, other }`. The messages are verbatim from `MESSAGES` in `src/podcast-link.js:211-219`.
  - `public protocol PodcastResolving: Sendable { func resolve(_ url: String) async throws -> ResolvedEpisode; func expandShortLink(_ url: String) async throws -> String }`
  - `public struct PodcastResolver: PodcastResolving { public init(fetch: Fetch = defaultFetch, regions: [String]) }`

- [ ] **Step 1:** Port `test/podcast-link.test.js` (39 tests) 1:1, plus the `podcastLinkKind` cases from `test/ui-logic.test.js`. The fake `Fetch` serves the fixtures keyed by URL and records requests. Keep the cases for:
  - CDATA titles and `&amp;` in feeds; HTML entities in meta tags,
  - `HH:MM:SS` and plain-second durations,
  - the 2-day title window and the 1-day/5%-or-30 s length window,
  - two equally good episodes failing as `episodeNotFound` instead of guessing,
  - the Mac's region searched first, then `us`,
  - at most 3 candidate shows,
  - a feed over 20 MB giving up,
  - 5xx and timeouts mapping to `network`,
  - short links followed for at most 5 hops.
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Port `src/podcast-link.js` and `podcastLinkKind` from `src/ui-logic.js:191-215`:
  - Each request has `timeoutInterval` 15.
  - Feeds are read with a byte cap of `20 * 1024 * 1024`.
  - Title normalizing uses NFKC (`precomposedStringWithCompatibilityMapping`).
  - No XML library: the same tolerant extractor for `<title>`, `<enclosure url>`, `<pubDate>` and `<itunes:duration>`.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Port Spotify and Apple Podcasts link resolving`.

### Task 14: API key store and Claude summarizer

Confirm the Keychain decision in Global Constraints with the user before starting.

**Files:** Create `Summaries/APIKeyStore.swift`, `Summaries/ClaudeSummarizer.swift`, `APIKeyStoreTests.swift`, `ClaudeSummarizerTests.swift`.

**Interfaces:**
- Consumes: `Fetch` (Task 7), `summaryRequestBody`, `summaryReplyText`, `normalizeSummary`, `summaryModel`, `summaryBeta` (Task 8), `hasSpokenText` (Task 6).
- Produces:
  - `public protocol APIKeyStoring: Sendable { func save(_ key: String) throws; func remove() throws; func get() -> String? }`
  - `public struct KeychainAPIKeyStore: APIKeyStoring { public init(service: String = "com.transcriber.app", account: String = "anthropic-api-key") }`
  - `public enum APIKeyError: LocalizedError { case empty /* "Enter an API key." */, unavailable /* "Secure storage is not available on this Mac." */ }`
  - `public protocol Summarizing: Sendable { func summarize(_ transcript: String, apiKey: String, kind: SummaryKind) async throws -> Summary }`
  - `public struct ClaudeSummarizer: Summarizing { public init(fetch: Fetch = defaultFetch, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) }`
  - `public struct SummaryFailure: LocalizedError, Equatable { public let message: String }`

- [ ] **Step 1:** Key store tests, using a unique `service` per test, deleted afterwards:
  - `save("  sk-abc\n")` → `get() == "sk-abc"`.
  - `save("   ")` throws `.empty`.
  - `remove()` → `get() == nil`.
  - Saving twice keeps one item (update, not duplicate).
- [ ] **Step 2:** Summarizer tests with a fake `Fetch`:
  - The request is `POST https://api.anthropic.com/v1/messages` with headers `x-api-key: <key>`, `anthropic-version: 2026-10-21`, `anthropic-beta: server-side-fallback-2026-07-01` and `content-type: application/json`, `timeoutInterval == 600`, and a body equal to `summaryRequestBody`.
  - A 200 with `content: [{type:"thinking"}, {type:"text", text:"{partial"}, {type:"fallback"}, {type:"text", text:<valid JSON>}]` → the summary from the last text block.
  - `stop_reason: "refusal"` → `Claude declined to summarize this transcript.`
  - `"max_tokens"` → `The summary was cut off. Try again.`
  - Unparseable text, or `"schema_enforcement_failed"` → `Claude returned a summary the app couldn't read. Try again.`
  - Status mapping, each a `SummaryFailure` with exactly this message:
    - 401 and 403 → `Your API key was rejected. Check it in Settings.`
    - 429 → `Hit the API rate limit. Wait a minute and try again.`
    - 400 and 413 → `Claude couldn't summarize this transcript. It may be too long.`
    - 500 and 529 → `Claude is unavailable right now. Try again in a moment.`
    - 404 → `Summarizing failed. Try again.`
    - `URLError(.timedOut)` → `Claude took too long to respond. Try again.`
    - `URLError(.notConnectedToInternet)` → `Couldn't connect to Claude. Check your internet connection.`
  - Retries: 529, 529, then 200 → three requests and a summary. 529 three times → the unavailable message after three requests. A `retry-after: 2` header → the injected `sleep` gets 2 s. 401 is never retried.
  - A transcript with no spoken text → `Nothing to summarize.` and no request.
  - Cancelling the task during the fake `Fetch` → `CancellationError`, and no retry follows.
  - No error message contains the key.
- [ ] **Step 3:** Run both → fail.
- [ ] **Step 4:** Implement.
  - Key store: `SecItemAdd`/`SecItemUpdate`/`SecItemCopyMatching`/`SecItemDelete` with `kSecClassGenericPassword` and `kSecAttrAccessibleAfterFirstUnlock`. `errSecNotAvailable` maps to `.unavailable`.
  - Summarizer: port `summarizeTranscript` and `summaryErrorMessage` from `src/summarize.js:173-233` to raw HTTP. There's no Swift SDK, so the retries the JS SDK did come here: up to 2 retries on 408, 409, 429, ≥500 and connection errors, waiting `retry-after` seconds when given, else 0.5 s then 1 s. The key goes only into the `x-api-key` header, never into a log or message.
- [ ] **Step 5:** Run → PASS.
- [ ] **Step 6:** Commit `Add Keychain API key store and Claude summarizer`.

### Task 15: Transcription engine

**Files:** Create `TranscriptionEngine.swift`, `TranscriptionEngineTests.swift` (unit tests), `TranscriptionIntegrationTests.swift` (runs only when `TRANSCRIBER_HELPERS` is set and `ggml-tiny.bin` exists in `AppPaths.standard.models`).

**Interfaces:**
- Consumes: Tasks 1, 2, 5, 11, 12.
- Produces:
  - `public enum MediaSource: Equatable, Sendable { case file(URL), remote(URL); public var isYouTube: Bool; public var isStream: Bool }`. YouTube detection uses `YOUTUBE_RE` from `src/transcribe.js:87`. A resolved podcast episode is a `.remote` of its media URL.
  - `public struct TranscribeRequest: Sendable { source: MediaSource; start: Double?; end: Double?; settings: Settings }`
  - `public enum TranscribeEvent: Sendable { case downloadingModel(Int), progress(Int), segment(Segment) }`. Segment times are relative to the start of the trimmed audio.
  - `public enum TranscribeError: LocalizedError, Equatable { case whisperMissing, conversionFailed, urlLoadFailed, youTubeUnavailable, whisperFailed(code: Int32, tail: String) }`. Messages, verbatim from `src/transcribe.js`:
    - `conversionFailed`: `Audio conversion failed. The file may be corrupted or in an unsupported format.`
    - `urlLoadFailed`: `Could not load URL. Check the link is accessible and points to audio or video.`
    - `youTubeUnavailable`: `Couldn't get the YouTube downloader (yt-dlp). Check your internet connection and try again.`
    - `whisperFailed`: `Transcription failed: whisper-cli exited with code N.\n<last 300 chars of stderr>`
  - `public protocol TranscriptionServing: Sendable { func transcribe(_ r: TranscribeRequest, onEvent: @escaping @Sendable (TranscribeEvent) -> Void) async throws -> String; func waveform(for s: MediaSource, buckets: Int) async throws -> (Waveform, previewURL: URL) }`
  - `public actor TranscriptionEngine: TranscriptionServing { public init(tools: ToolPaths, models: ModelDownloader, ytdlp: YtDlpManager, tempDir: URL = FileManager.default.temporaryDirectory) }`
  - `static func ffmpegWavArgs(input: String, output: String, start: Double?, end: Double?) -> [String]` (internal, tested)

- [ ] **Step 1:** Unit tests (no binaries needed):
  - `ffmpegWavArgs` with start 5 and end 12 → `["-nostats","-loglevel","error","-y","-i",IN,"-ss","5.0","-t","7.0","-ar","16000","-ac","1","-c:a","pcm_s16le",OUT]` (numbers formatted with no exponent; assert parsed `Double`s).
  - `MediaSource.isYouTube` for `youtu.be/<11 chars>`, `youtube.com/shorts/<11>` and `watch?v=` → true; `https://example.com/a.mp3` → false.
  - Fake-whisper flow: point `ToolPaths.whisperCLI` at a test-written script. It prints `progress = 50%` to stderr and two segment lines to stdout, the second split across two writes.
    - Events, in order: `progress(0)`, `progress(5)`, `segment` × 2 (the split line arrives whole), `progress(52)` (5 + round(50 × 0.94)), `progress(100)`.
    - The result is the reflowed text.
    - With `removeFillers` on and `language: "de"`, fillers are kept.
  - The model-missing path emits `downloadingModel(0)` first.
- [ ] **Step 2:** Integration tests (gated):
  - Generate `Talk – O'Brien é.aiff` in a temp dir with `/usr/bin/say -o <path> "Hello world. This is a test."`. Transcribe with `.tiny` and `language: "en"`. The lowercased result contains `hello` and `test`, and at least one `.segment` event arrived.
  - Trim: `start: 0, end: 1.0` gives a shorter result.
  - Cancel during conversion: transcribe a 10-minute generated file (`ffmpeg -f lavfi -i sine=d=600`), cancel after 0.3 s → `CancellationError`, with no `whisper-*.wav` in `tempDir` afterwards.
  - Cancel during inference → the same check, and no `whisper-cli` process remains (`pgrep -f <unique wav name>` is empty).
- [ ] **Step 3:** Run both → fail.
- [ ] **Step 4:** Implement by porting from `src/transcribe.js:191-461`: `transcribeAudio`, `convertToWav`, `ffmpegToWav`, `downloadYouTube` and `runWhisper`.
  - `downloadYouTube`: `-x --audio-format best -o <tmp>/whisper-<ts>-raw.%(ext)s --no-playlist URL`. Delete `-raw.*`/`.part` siblings on failure or cancel.
  - Progress milestones are 0 → 2 (converting) → 5 → 5 + round(p × 0.94) → 100.
  - stdout is split on `\n` with the partial last line carried to the next chunk. Each whole line goes through `parseSegment`, and a segment with text is emitted.
  - A local `.wav` with no trim skips conversion.
  - Filler removal applies only when `translate` is on or the spoken language (explicit, or `detectedLanguage(stderr)` in auto mode) is `en`.
  - Empty output → `(no speech detected)`. Timestamps off → `reflowSegments(raw)` (raw text if that comes back empty).
  - The model download runs in `Task.detached` and is awaited, so a cancel doesn't interrupt it (the model still finishes and is cached). `Task.checkCancellation()` runs right after it.
  - Remove the temp WAV in `defer`.
- [ ] **Step 5:** Run `mac/scripts/test.sh` → unit tests PASS. Run `TRANSCRIBER_HELPERS=$PWD/mac/vendor/bin mac/scripts/test.sh --filter Integration` → PASS.
- [ ] **Step 6:** Commit `Add transcription engine`.

### Task 16: Waveform peaks and the YouTube preview cache

**Files:** Modify `TranscriptionEngine.swift`; create `WaveformTests.swift`.

**Interfaces:**
- Consumes: `PeakAccumulator` (Task 3), `runProcess(collectStdout: false, onStdout:)` (Task 11).
- Produces: `TranscriptionEngine.waveform(for:buckets:)` (default `buckets` 800). For a YouTube source, the downloaded WAV is cached by URL and reused by the next `transcribe` of the same URL. The previous cache file is deleted when another URL is previewed.

- [ ] **Step 1:** Gated test: the `say` fixture → `peaks.count == 800` (or the sample count if that's smaller), `0 < duration < 5`, and `previewURL == input`. A non-media file throws with the message `Could not read audio for waveform preview.`
- [ ] **Step 2:** Run → fail.
- [ ] **Step 3:** Port `computePeaksFromLocalFile` (ffmpeg args `-nostats -loglevel error -vn -i IN -ar 8000 -ac 1 -f s16le pipe:1`) and `getWaveformPeaks`, feeding chunks to the accumulator as they arrive.
- [ ] **Step 4:** Run → PASS.
- [ ] **Step 5:** Commit `Add waveform peaks and YouTube preview cache`.

### Task 17: App model, bundle script and app shell

**Files:**
- Create `Sources/TranscriberCore/AppModel.swift`, `Tests/.../AppModelTests.swift`.
- Create `mac/Info.plist.template`, `mac/Transcriber.entitlements`, `mac/scripts/bundle.sh`, `mac/scripts/run.sh`.
- Create the Task 17 files under `Sources/Transcriber/` (see File Structure).

**Interfaces:**
- Consumes: everything above.
- Produces:
  - `@MainActor @Observable public final class AppModel`, initialised with `init(engine: TranscriptionServing, history: HistoryStore, settingsStore: SettingsStore, keyStore: APIKeyStoring, summarizer: Summarizing, podcasts: PodcastResolving, defaults: UserDefaults = .standard)`.
  - Media and transcript state:
    - `state: AppState`
    - `media: LoadedMedia?`, with `name`, `subtitle: String?` (size, or `<service> · <show>`), `byteSize: Int64?`, `source: MediaSource`, `waveform: Waveform?`, `previewURL: URL?`, `isVideo: Bool`
    - `start: Double?`, `end: Double?`
    - `transcript: String`, `liveSegments: [Segment]`
    - `progressLabel: String?`, `progressFraction: Double`
    - `errorMessage: String?`
    - `recents: [HistorySummary]`
    - `settings: Settings`. Its `didSet` saves; turning `keepHistory` off clears history and recents.
    - `currentHistoryID: String?`
  - Summary state:
    - `hasAPIKey: Bool`
    - `summaries: Summaries`
    - `summaryShown: SummaryKind`
    - `summaryRunning: SummaryKind?`
    - `summaryErrors: [SummaryKind: String]`
    - `summaryCollapsed: Bool`, persisted in `defaults` under `summaryCollapsed`
    - `lastChosenKind: SummaryKind`, persisted under `summaryKind`
    - `public var summaryCard: SummaryView`, computed with `summaryView`
  - Actions:
    - `load(_ s: MediaSource) async`, ignored unless `canLoadMedia`
    - `loadLink(_ text: String) async`:
      - A podcast show link → `errorMessage` = the show-link message, and the current media is kept.
      - A short link → `expandShortLink`, then classify again.
      - An episode link → `.resolving` with `media.name = "Finding episode…"`, then `load(.remote(mediaURL))`, with the episode title as the name and `<service> · <show>` as the subtitle. On failure → `.empty` and `errorMessage`.
      - Anything else → `load(.remote(url))`.
    - `transcribe() async`, `cancel()`, `close()`
    - `openRecent(_ id: String)`, `removeRecent(_ id: String)`
    - `editTranscript(_ text: String)`, which saves to history
    - `beginRecording()`, `finishRecording(_ file: URL?) async`
    - `summarize(_ kind: SummaryKind) async`, `cancelSummary()`, `chooseSummaryKind(_ k: SummaryKind)` (the only action that sets `lastChosenKind`), `toggleSummaryCollapsed()`
    - `saveAPIKey(_ key: String) -> String?`, which returns an error message or nil; `removeAPIKey()`
    - `onJobFinished: ((JobOutcome, String) -> Void)?`, used by the app for the Dock and notifications
  - `public var commands: CommandAvailability`.
  - An internal `mediaGeneration: Int` goes up on every load, close and recording. Every async result (waveform, resolve, transcribe events, summary) checks it before applying.

- [ ] **Step 1:** `AppModelTests` with fakes for every dependency:
  - Load → `.loaded` with the waveform set.
  - Transcribe succeeds:
    - The state becomes `.transcribed`.
    - History gets one entry with `name`, `fileName` (name without extension) and `source`.
    - `onJobFinished(.done, name)` fires.
    - `liveSegments` fill from `.segment` events and are cleared at the end.
  - The engine throws `CancellationError` → back to `.loaded`, `errorMessage == nil`, `.cancelled`.
  - The engine throws `TranscribeError.conversionFailed` → `.loaded` with `errorMessage` set to that message.
  - `keepHistory = false` → recents empty and nothing added on the next run.
  - `load` while `.transcribing` → ignored.
  - `editTranscript` → `history.get(id)!.text` is updated.
  - Progress events map to `progressLabel` via `progressText`, with `isStream` true for `.remote`.
  - Podcast links:
    - An episode link → `.resolving`, then `.loaded` with the resolved title and subtitle.
    - History's `source` is the media URL.
    - A show link → the show-link message, and the previous media stays.
    - A failed resolve → `.empty` with the error.
  - Summaries:
    - Auto-summarize on with a key → after transcribing, `summarize(settings.autoSummarizeKind)` runs and `summaries` and history both get it.
    - Auto-summarize does not run for `(no speech detected)`.
    - Without a key, the Summarize button is disabled and saved summaries still show.
    - While notes run, the overview view has `blockedBy == .notes`.
    - Starting a run switches `summaryShown` to that kind and leaves `lastChosenKind` alone.
    - `removeAPIKey()` cancels a running summary and leaves `settings.autoSummarize` as it was.
  - **Late results** (Review Focus 4). A fake resolver, waveform and summarizer each finish after `close()` or after another `load`. In every case the new state is untouched, and no history entry is written for the old media.
- [ ] **Step 2:** Run → fail. Implement `AppModel` → PASS.
- [ ] **Step 3:** `bundle.sh`:
  - Run `swift build -c release --arch arm64 --package-path mac`.
  - Assemble `mac/dist/Transcriber.app`: `Contents/MacOS/Transcriber`, `Contents/Helpers/{whisper-cli,ffmpeg}` from `mac/vendor/bin`, `Contents/Resources/icon.icns` from `assets/icon.icns`, and `Info.plist` from the template with the version from `mac/VERSION`.
  - The Info.plist sets `CFBundleIdentifier com.transcriber.app`, `LSMinimumSystemVersion 15.0`, `CFBundleIconFile icon` and `NSMicrophoneUsageDescription "Transcriber records from your microphone so it can transcribe what you say."`.
  - Sign the helpers first, then the app: `codesign --force --options runtime --entitlements mac/Transcriber.entitlements -s -`. The entitlements are `com.apple.security.device.audio-input` only.
  - `run.sh` runs `bundle.sh`, then `open mac/dist/Transcriber.app`.
- [ ] **Step 4:** App shell:
  - Window 900×700, minimum 700×550, hidden title bar, translucent background.
  - A `Settings` scene (⌘,) with the groups and copy from **UI changes since the UI spec**:
    - The API key is a `SecureField` with Save and Remove. Once a key is saved it shows `Key saved`. The note under it reads `Summaries send the transcript text to Anthropic. Get a key at console.anthropic.com.`
    - The auto-summarize toggle and the Make picker are enabled only while a key is saved.
  - Menus mirror `src/main.js:86-167`, using `CommandAvailability` to enable Open Audio… ⌘O, Transcribe ⌘↩, Export ⌘S and Copy ⌘⇧C. Help → whisper.cpp on GitHub. About uses the standard panel with credits `Offline audio transcription powered by whisper.cpp.`
  - `DockProgress` draws a progress bar over the app icon (`NSDockTile.contentView`).
  - `Notifier` uses `UNUserNotificationCenter` with `jobNotice` (focused = `NSApp.isActive`). Clicking a notification activates the window.
  - The launch update check runs after 3 s when enabled, and an **Update available** button in the title bar opens the release URL.
- [ ] **Step 5:** Verify:
  - `mac/scripts/run.sh` opens a window.
  - ⌘, opens Settings, and a toggled setting appears in `config.json` with `anthropicKeyEnc` still there.
  - Saving a key creates the Keychain item (`security find-generic-password -s com.transcriber.app -a anthropic-api-key` exits 0), and `config.json` doesn't contain the key.
  - `codesign --verify --deep --strict mac/dist/Transcriber.app` exits 0.
- [ ] **Step 6:** Commit `Add app model, bundling and app shell`.

### Task 18: Main window: load, transcribe, edit, export, recents

**Files:** Create the Task 18 files under `Sources/Transcriber/`.

**Interfaces:**
- Consumes: `AppModel` (Task 17), `ExportFormat` and the export functions (Tasks 9–10), `exportSummary` (Task 8), `supportedLanguages` (Task 5), `statsLabel`, `countWords` (Tasks 2, 6).

- [ ] **Step 1:** Build the views to the UI spec's Layout, States and Controls sections, as amended by **UI changes since the UI spec**:
  - The drop zone accepts drops anywhere in the window and opens a file dialog when clicked. Allowed extensions are the list in `src/main.js:116`.
  - The URL field loads on Enter or **Load** through `loadLink`.
  - The loaded state collapses to a slim bar showing the name and the subtitle, with **Change** and **×**.
  - The Model picker (the Task 1 labels), the Language picker with the Translate toggle next to it, and the Spelling hints field sit beside Transcribe. The hints field shows the explanation from `src/index.html` while it has focus and text.
  - `ProgressStrip` is a slim bar showing `progressLabel`, with Cancel next to it.
  - `LivePreview` lists `liveSegments` under the controls while transcribing.
  - The transcript is an editable `TextEditor`, capped at the reading width, with `statsLabel` below it. Edits save to history, debounced by 500 ms.
  - `TranscriptToolbar` holds Translate (Task 22), Summarize, Copy and Export:
    - Summarize is shown when `summaryCard.showSummarizeButton`, enabled per `summarizeEnabled`, and has the tooltip `Add your Anthropic API key in Settings to summarize` while disabled.
    - Copy (⌘⇧C) puts the transcript on the pasteboard.
    - Export (⌘S) lists `ExportFormat.allCases` with `menuTitle` and the extension. It uses an `NSSavePanel` with default name `<fileName>.<ext>` and title `Save Transcript as <saveTitle>`, and passes `exportSummary(model.summaries, shown: model.summaryShown)`.
  - Recents appear in a card under the drop zone when nothing is loaded. Each row has a file or link icon, `relativeTime`, the word count and a hover **×**.
  - Errors show in a dismissible banner.
- [ ] **Step 2:** Verify with `run.sh`, step by step:
  - Drop the `say` fixture → it loads. Transcribe with Tiny → segments appear live, the bar fills and the text appears.
  - Edit the text, quit and reopen → the recent entry shows the edit.
  - Export each of the 5 formats → each file opens (TextEdit, Pages/Word, Preview).
  - Cancel mid-run → the state returns to loaded with no error.
  - An Electron-era recent entry opens.
  - Paste an Apple Podcasts episode link → `Finding episode…`, then the episode title and `Apple Podcasts · <show>`.
- [ ] **Step 3:** Commit `Build main window`.

### Task 19: Trim waveform and media preview

**Files:** Create `WaveformTrimView.swift`, `MediaPreview.swift`.

**Interfaces:**
- Consumes: `AppModel.media.waveform`, `previewURL`, `isVideo`, `start`, `end`, `liveSegments`.

- [ ] **Step 1:**
  - `WaveformTrimView` is a `Canvas` that draws the peaks, with two draggable handles that each have a grabbable tab. Handles clamp to `0…duration` and keep at least 0.5 s between them.
  - The area outside the selection is tinted only once a trim is set. The label hints at dragging until then, and shows **Reset** after.
  - While transcribing, a sweep line sits at the last live segment's `end` plus `start ?? 0`.
  - Dragging a handle plays a 0.6 s snippet from the handle's position.
  - The play/pause button plays the selection and stops at `end`.
  - `MediaPreview` shows an `AVPlayerView` (wrapped with `NSViewRepresentable`) above the waveform for video files. Audio files get a hidden `AVPlayer`.
  - `start`/`end` are nil when the selection covers the whole file, so no trim is passed.
  - Once transcribed, the waveform folds away.
- [ ] **Step 2:** Verify with `run.sh`:
  - Trim the fixture to its second half, then transcribe → only the second sentence, with the sweep moving through the trimmed half.
  - An `.mp4` shows video.
  - A YouTube URL loads its waveform once, and transcribing it does not download again (watch for a single `yt-dlp` process).
- [ ] **Step 3:** Commit `Add trim waveform and media preview`.

### Task 20: Microphone and system-audio recording

**Files:** Create `MicRecorder.swift`, `SystemAudioRecorder.swift`.

**Interfaces:**
- Consumes: `AppModel.beginRecording()`, `finishRecording(_:)`.
- Produces: `@MainActor final class MicRecorder { func start() throws; func stop() -> URL; func cancel() }`, `@MainActor final class SystemAudioRecorder { func start() async throws; func stop() async -> URL?; func cancel() async }`, with an `elapsed: TimeInterval` property for the timer.

- [ ] **Step 1:**
  - Mic: `AVAudioRecorder` writing AAC `.m4a` to `tmp/recording-<ts>.m4a`.
  - System audio:
    - `SCShareableContent` picks the main display.
    - `SCStream` with `capturesAudio = true`, `excludesCurrentProcessAudio = true`, and a 2×2 video size at 1 fps.
    - Audio sample buffers are written through `AVAssetWriter` to `.m4a`.
  - The recording state shows a red dot, an `m:ss` timer, the label `Recording from microphone…` or `Capturing system audio…`, **Stop** and **Cancel**. Cancel deletes the file and returns to empty.
  - Errors use the copy in `src/renderer.js:142-181`:
    - Mic denied → `Microphone access denied. Check System Settings → Privacy & Security → Microphone.`
    - Other mic failures → `Could not access microphone: <message>`
    - Screen Recording denied (check `CGPreflightScreenCaptureAccess()` first) → `Screen recording access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording, then reopen the app.`
    - No audio samples within 3 s → `System audio access denied. Allow Transcriber in System Settings → Privacy & Security → Screen & System Audio Recording.`
    - Other capture failures → `Could not capture system audio: <message>`
- [ ] **Step 2:** Verify with `run.sh`:
  - Record 5 s of speech from the mic → it loads, then transcribes.
  - Play a YouTube video in Safari, capture system audio for 10 s → it transcribes.
  - Deny the mic permission in System Settings → the error banner shows the copy above.
  - Cancel during a recording → back to empty, with no recording file left in tmp.
- [ ] **Step 3:** Commit `Add microphone and system audio recording`.

### Task 21: Summary card

**Files:** Create `SummaryCard.swift`; modify `TranscriptView.swift`.

**Interfaces:**
- Consumes: `AppModel` summary state and actions (Task 17), `formatTopicTime` (Task 6), `otherKind` (Task 8).

- [ ] **Step 1:** Build the card above the transcript, per the two summary specs, from `model.summaryCard`:
  - The header has `Summary ▾` (collapse), an `Overview | Notes` segmented picker bound to `chooseSummaryKind`, which the arrow keys move, and ⟳ when `canRegenerate`.
  - `.running` → `Summarizing…` or `Making notes…`, with a Cancel link.
  - `.summary` → the overview, then topics as `• <time> <title>`, with points nested under each topic in a smaller secondary style. A failed remake keeps the summary and adds the error line with Retry.
  - `.error` → the error line with Retry.
  - `.empty` → `No notes yet` / `No overview yet`, plus `Make notes` / `Make overview` only when `canMake`.
  - When `blockedBy` is set, Make and ⟳ are disabled with the tooltip `Wait for the notes to finish` / `Wait for the overview to finish`.
  - The card is capped at the reading width. Collapsing it is remembered.
- [ ] **Step 2:** Verify with `run.sh`, with a real key:
  - Summarize → the overview appears.
  - Switch to Notes → `No notes yet` and no request (watch the network with Little Snitch or `nettop`), then Make notes → notes with points.
  - Switching back and forth is instant.
  - Reopen the recent → both kinds return.
  - Export Markdown on Notes → the `## Notes` section with nested points.
  - Remove the key → both kinds still show, read-only.
- [ ] **Step 3:** Commit `Add summary card with Overview and Notes`.

### Task 22: Translate a finished transcript

Confirm the on-device translation decision in Global Constraints with the user before starting.

**Files:** Create `Translator.swift`; modify `TranscriptToolbar.swift`.

- [ ] **Step 1:** Add the **Translate to English** button to the toolbar. It's shown only for a finished transcript when `settings.translate` is off and `settings.language != "en"`.
  - It uses `.translationTask(configuration)` with source `nil` (auto) and target `en`.
  - It translates paragraph by paragraph (`split(separator: "\n\n")`) and joins with `\n\n`, so timestamps and layout survive.
  - The result replaces the transcript and saves to history. Summaries are kept.
  - If the language pack is missing, the system download sheet appears.
- [ ] **Step 2:** Verify:
  - Transcribe a French clip (`say -v Thomas -o fr.aiff "Bonjour tout le monde"`) with Language set to French, then translate → English text.
  - The recent entry shows the translation after reopening.
  - With Language set to English the button is hidden.
- [ ] **Step 3:** Commit `Add on-device translation`.

### Task 23: Parity check, DMG and Electron removal

**Files:** Create `mac/scripts/dmg.sh`. Modify `README.md`, `.claude/skills/run-app/` (point it at `mac/scripts/run.sh`). Delete `src/`, `test/`, `package.json`, `package-lock.json`, `electron-builder.json`, `eslint.config.js`, `jsconfig.json`, `generate-icon.js`, `build/`.

- [ ] **Step 1:** Walk the README feature list top to bottom against the built app and tick each item in the PR description. Do the same for the **UI changes since the UI spec** list. Any gap goes back to the task that owns it.
- [ ] **Step 2:** `dmg.sh`: `hdiutil create -volname "Transcriber <version>" -srcfolder mac/dist/Transcriber.app -format ULFO mac/dist/Transcriber-<version>.dmg`. Verify that it mounts and the app launches from it.
- [ ] **Step 3:** Delete the Electron files. Update the README:
  - Requirements: macOS 15, Apple Silicon.
  - Build instructions: `vendor.sh`, `bundle.sh`.
  - Translation is now on-device.
  - The API key is kept in the Keychain and must be entered again once after updating from 1.x.
  - The File size section: ffmpeg is still bundled.

  Run `mac/scripts/test.sh` → all PASS.
- [ ] **Step 4:** Commit `Replace Electron app with native Swift app` and bump the version to 2.0.0, following the repo's `Bump version` commit pattern. The 2.0.0 release notes say it needs macOS 15 (1.16.3 stays available for 13.3–14), and that the API key has to be entered once more.
