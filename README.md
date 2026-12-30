# Transcriber

A native macOS app for offline audio and video transcription, powered by [whisper.cpp](https://github.com/ggerganov/whisper.cpp). No API key required — transcription runs entirely on-device. (Optional summaries use Claude with your own API key.)

## Features

### Input
| Method | Details |
|---|---|
| Drag & drop or browse | Drop a file anywhere on the window, click the drop zone, or use File → Open (⌘O) |
| Record from microphone | Click **Record mic** to capture live audio |
| Capture system audio | Click **System audio** to record whatever is playing on your Mac (meetings, podcasts, videos) |
| URL | Paste a direct link to audio or video and press Enter or click **Load**; YouTube links are supported out of the box (the app manages its own `yt-dlp` binary, kept up to date automatically). Spotify and Apple Podcasts links to a single episode work too: the app finds the episode in the show's public feed. Spotify-only shows have no public feed, so they can't be transcribed |

Once something is loaded, the drop zone collapses into a slim bar showing the file name and size. Click **Change** to pick another file, or **×** to close it and get back to the record and link options.

### Supported formats
Audio: MP3, M4A, WAV, OGG, WebM, FLAC  
Video: MP4, MOV, MKV, AVI, M4V, WMV, 3GP, TS — audio is extracted automatically

### File size
No limit. Files of any size are accepted; a copy of ffmpeg, still bundled with the app, converts them to the 16 kHz mono WAV format whisper requires before transcription — no separate ffmpeg install needed.

### Trim & preview
Once a file loads, a waveform appears with draggable start/end handles to select just the part you want transcribed — useful for skipping a long intro or trimming a recording down to the relevant clip. Drag a handle to hear a brief snippet of where it lands, or use the **play/pause button** next to the waveform to play the full selection (auto-stopping at the end). Video files show a real video preview above the waveform instead of just an audio scrubber.

### Models
Downloaded automatically on first use and cached in `~/Library/Application Support/transcriber/models/`.

| Model | Size | Speed |
|---|---|---|
| Tiny | 75 MB | Fastest |
| Base | 142 MB | Recommended |
| Small | 466 MB | More accurate |
| Medium | 1.5 GB | Very accurate |
| Turbo (large-v3-turbo, quantized) | 574 MB | Most accurate — near large-v3 quality, faster than Medium |

### Transcription options
**Model**, **Language**, **Translate to English** and optional **Spelling hints** are chosen right next to the Transcribe button; whatever you pick is remembered for next time. **Timestamps**, filler-word removal, recent transcripts, your Anthropic API key and auto-summarize (overview or notes), and the launch-time update check live in Settings (⌘,).

- **Spelling hints** — names, jargon or acronyms whisper should spell exactly, separated by commas (e.g. *Okonkwo, Kubernetes, MBS*); a short explanation appears under the field while you type

- **Language** — auto-detect or choose from 14 languages (English, Spanish, French, German, Italian, Portuguese, Dutch, Polish, Russian, Chinese, Japanese, Korean, Arabic, Hindi)
- **Remove filler words** — on by default: drops "uh", "um", "er", "hmm" and similar from English transcripts and tidies the punctuation around them. Words that are only sometimes fillers ("like", "you know") are left alone, and other languages are untouched
- **Timestamps** — include `[HH:MM:SS → HH:MM:SS]` segment markers in the output
- **Translate to English** — whisper transcribes audio in any language and outputs English text directly

### Post-transcription
- **Translate to English** — translates a completed transcript to English without re-transcribing, using macOS's on-device translation, so the text never leaves your Mac. The button shows when the transcript may not be in English. The first time you translate from a language, macOS may ask to download it

### Summaries
A quick read on what a recording covers, so you can decide whether it's worth listening to. A **Summary** card above the transcript gives a 2–3 sentence overview and the 4–6 main topics in order. When the transcript has timestamps, each topic shows where it starts.

Switch the card between **Overview** and **Notes**. Notes keep the overview and topics but add 3–6 points under each topic: the names, numbers, decisions and quotes from that part, like notes someone took while listening. Each transcript keeps both, so once you've made them, switching back and forth is instant. Switching to one you haven't made yet shows a **Make notes** (or **Make overview**) button; nothing is sent until you click it.

- **Summarize** in the toolbar above the transcript creates one, of whichever kind you last picked on the switch. It's grayed out until you add an API key. The circular-arrow button on the card makes a new one of the kind on screen, for example after editing or translating the transcript. Clicking **Summary** on the card folds it away, and the app remembers that choice.
- **Summarize automatically after transcribing** (Settings) creates a summary as soon as each transcription finishes; choose whether it makes an Overview or Notes.
- Summaries are saved with recent transcripts and included at the top of TXT, Markdown, DOCX and PDF exports: whichever kind is on screen, with notes' points nested under their topics.

Summaries are optional and use Claude, so they need your own [Anthropic API key](https://console.anthropic.com), added in Settings. The key is kept in your macOS Keychain. If you're updating from 1.x, enter it once more in Settings: 2.0 can't read the key earlier versions saved. Only the transcript text is sent to Anthropic, and only when you click Summarize or turn on auto-summarize. Transcription itself stays on your Mac. A one-hour episode costs about $0.07 to summarize; notes are longer, so they cost a little more and take a little longer. Saved summaries stay readable after you remove your key.

### Recent transcripts
Every finished transcript is saved on your Mac and listed under the drop zone when no file is open — click one to reopen it. Edits and translations are saved automatically. Hover a row and click **×** to remove it, or turn off **Keep recent transcripts** in Settings to stop saving and clear the list. The 25 most recent are kept.

### Export
From the **Export** menu in the toolbar above the transcript (⌘S): TXT · Markdown · DOCX (Word) · SRT (subtitles) · PDF

### Other
- A slim progress bar under the controls shows the phase (fetching, preparing, transcribing) and percentage, and the transcript appears underneath as it's written
- **Cancel** stops a running transcription immediately (a model download in progress finishes and is cached)
- Progress also shows on the Dock icon, and if you've switched to another app you get a notification when the transcription finishes
- Model download progress shown on first use
- Once transcribed, the waveform folds away so the transcript fills the window
- Copy transcript to clipboard (⌘⇧C)
- Light/dark mode (follows system)
- **Update check** — on launch the app checks GitHub for a newer release and shows an **Update available** button in the title bar that opens the download page (turn it off in Settings)

## Requirements

Summaries need an Anthropic API key and an internet connection; everything else works offline.

Download the latest DMG from [Releases](https://github.com/iykcir/transcriber/releases/latest), open it and drag Transcriber to Applications.

To use the packaged app (DMG), just macOS 15 (Sequoia) or later on Apple Silicon — ffmpeg ships bundled, and yt-dlp is downloaded automatically on first YouTube use and kept up to date, so neither needs a separate install. On macOS 13.3–14, use [Transcriber 1.16.3](https://github.com/iykcir/transcriber/releases/tag/v1.16.3), the last version that supports them.

To build from source:
- macOS 15+ on Apple Silicon
- Xcode or the Command Line Tools, with Swift 6
- [cmake](https://cmake.org/) — `brew install cmake` (needed to compile whisper-cli)

## Development

```bash
# Compile whisper-cli and fetch ffmpeg into mac/vendor/bin (once)
mac/scripts/vendor.sh

# Build the app and open it
mac/scripts/run.sh

# Checks
mac/scripts/test.sh   # unit tests (Swift Testing)
TRANSCRIBER_HELPERS=mac/vendor/bin mac/scripts/test.sh
                      # also runs the 5 integration tests against the real whisper-cli and
                      # ffmpeg (skipped without it; needs the Tiny or Base model already downloaded)
mac/scripts/smoke.sh  # launches the built app and checks that its window shows
```

## Build

```bash
mac/scripts/vendor.sh
mac/scripts/bundle.sh
# Output: mac/dist/Transcriber.app (signed ad hoc)

mac/scripts/dmg.sh
# Output: mac/dist/Transcriber-<version>.dmg
```

## Usage

1. Launch the app (`mac/scripts/run.sh` or install from DMG)
2. Choose an input — drop a file, record, capture system audio, or paste a URL
3. Optionally drag the waveform handles to trim to just the part you want, using the play/pause button to preview the selection
4. Pick a model and language next to the Transcribe button, and tick **Translate to English** to have Whisper translate as it goes (Settings, ⌘,, holds timestamps)
5. Click **Transcribe** or press ⌘↩ — press **Cancel** to stop
6. Edit the transcript if needed
7. Use **Translate to English** to translate, **Copy**, or save via **Export** (⌘S)

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| Open audio/video file | ⌘O |
| Transcribe | ⌘↩ |
| Export menu | ⌘S (↑/↓ to choose, Enter to save) |
| Copy transcript | ⌘⇧C |
| Close Export menu / Settings | Esc |
| Settings | ⌘, |
| Quit | ⌘Q |
