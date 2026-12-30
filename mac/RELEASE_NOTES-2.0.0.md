Apple Silicon DMG — download `Transcriber-2.0.0.dmg` below (the file name no longer ends in `-arm64`). No separate ffmpeg or yt-dlp install needed.

**Now requires macOS 15 (Sequoia) or later.** If you're on macOS 13.3–14, keep using [1.16.3](https://github.com/iykcir/transcriber/releases/tag/v1.16.3), which stays available.

**First launch:** the app isn't notarized by Apple yet, so macOS shows "Apple could not verify 'Transcriber'…". Click **Done**, then open System Settings → Privacy & Security, scroll down and click **Open Anyway**. You only need to do this once.

## What's new in 2.0.0

- **A native Mac app**: Transcriber has been rebuilt in Swift instead of Electron. It has the same features and a similar layout, now with native Mac controls and windows, and the download is about 21 MB instead of 150 MB
  - Your recent transcripts, summaries and settings carry over, and downloaded models aren't downloaded again
- **Enter your API key once more**: if you use summaries, add your Anthropic API key again in Settings (⌘,) after updating. It's now kept in your macOS Keychain, and 2.0 can't read the key earlier versions saved. Saved summaries stay readable in the meantime
- **Translation stays on your Mac**: **Translate to English** after transcribing now uses macOS's on-device translation instead of Google Translate, so the transcript is no longer sent online. The first time you translate from a language, macOS may ask to download it
- **Settings apply as you change them**: there are no Save or Cancel buttons any more. Esc or ⌘W closes the Settings window
- **Word export uses Letter pages**: DOCX files are now US Letter with 1-inch margins (they were A4)
