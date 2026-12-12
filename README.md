<div align="center">

# 🎙️ Less Limitless

**A private, local-first Mac app for the Limitless Pendant. No account, no cloud.**

![Xcode](https://img.shields.io/badge/Xcode-26.4%2B-orange)
![Platform](https://img.shields.io/badge/platform-macOS%2026%2B-blue)
![Transcription](https://img.shields.io/badge/transcription-whisper.cpp-green)
![Status](https://img.shields.io/badge/status-active%20development-yellow)

<img src="docs/screenshot.png" alt="The Library: recordings in Swedish and English, each with its summary" width="820">

<img src="docs/screenshot-recording.png" alt="A recording: summary, decisions, action items with owners and open questions" width="820">

</div>

Less Limitless talks to the pendant over Bluetooth Low Energy, keeps every recording on your Mac, and transcribes, labels speakers and summarizes it there. It is built with SwiftUI, SwiftPM, libopus, whisper.cpp, FluidAudio and Sparkle. It needs no Limitless account or API.

## Features

- 📡 **Direct pendant sync**: discovery, pairing, battery, and download of stored pages over BLE.
- 🛡️ **Safe storage**: every raw page is hash-verified and kept before anything is parsed. The pendant is never told to delete a page until it is stored. Freeing pendant storage is opt-in.
- 🧱 **Hardened vault**: one shared ledger per folder with an append-only journal, orphan recovery, per-page failure (one bad page costs only itself), and a recording is never replaced by a shorter one.
- 🕒 **Time of day**: pages carry timestamps, so each transcript line shows the 24-hour time it was said (`14:32`), right across the gaps of a whole day.
- 🗓️ **Day timeline**: one zoomable lane from your first to your last recording of the day (⌘5).
- ✂️ **Cut the day into conversations**: split at any transcript line, merge neighbours, or let your summary provider suggest where one ends. Cuts are exact (page by page) and undoable.
- 🌍 **Any language**: whisper detects the spoken language across the whole recording.
- ☁️ **Online transcription (optional)**: choose **Online** in Settings to send audio to ElevenLabs Scribe instead of running whisper on your Mac. It is much faster and returns speaker labels. It stays off until you save a key and agree to the upload.
- ⏩ **Incremental transcription**: when a recording grows, only the new audio is transcribed.
- 🧹 **Hallucination filters**: stock subtitle credits, repeated phrases, wrong-script gibberish and long unvoiced runs are dropped.
- 🗣️ **Speakers**: [FluidAudio](https://github.com/FluidInference/FluidAudio) (CoreML, on your Mac) labels who spoke when. Name speakers in the **Speakers** page (⌘3) or at the top of a recording. The automatic summary waits until every speaker has a name.
- 🔊 **Voice prints**: naming a speaker keeps their voice print on your Mac (also with online transcription: the voice is analysed on your Mac). In later recordings the same voice gets the name guessed, and you confirm it. Older recordings are learned in the background.
- 🙈 **Hide and delete lines**: hide a line, or delete it for real. In **Select** mode, click or shift-click lines and use the right-click menu.
- 📝 **Summaries**: title, decisions, action items (owner and a link to where it was said), open questions. Tasks you add or edit survive summarizing again. Right-click a task to add it to Reminders.
- 📤 **Export**: copy the summary, tasks, transcript or any other part on its own, or save it as Markdown or plain text. Long recordings are summarized in parts and merged.
- ✍️ **Write Cleanly and Translate**: Write Cleanly rewrites a transcript as readable, correct text in the recording's language, as an editable card with a Copy button. **Translate to English** adds an English version next to the original. The transcript stays as it is. They can use a different provider than the summary (Settings), because small models rewrite badly. Use Claude or a larger model for them.
- 🗂️ **Library and search**: notes, tags, tabs per recording (Overview, Transcript, Clean text, Notes), and diacritic-insensitive full-text search. Single-click opens a recording.
- 🗓️ **Day recap**: **Recap** in the Day view sums up that day from its conversation summaries.
- 🎧 **Mac capture**: ScreenCaptureKit system or per-app audio plus optional microphone, as recoverable CAF segments, mixed into one file for playback and transcription. The **Record** page (⌘4) is on by default and can be hidden in Settings.
- 🤖 **LLM-friendly CLI**: `lesslimitless` searches and edits the library as JSON, and ships with a Claude Code skill.
- 🔌 **Summary providers**: **Apple Intelligence** (the model built into macOS: on this Mac, nothing to download, small; the default when the Mac supports it), the `claude` CLI, the `codex` CLI, or any OpenAI-compatible HTTP endpoint (text only). For a bigger model on this Mac, install [Ollama](https://ollama.com) (`brew install ollama`, `ollama pull gemma3:4b`, about 3.4 GB), pick the endpoint provider and set the model to `gemma3:4b`. Start Ollama with `OLLAMA_CONTEXT_LENGTH=16384` so long parts are not cut off. Thinking is switched off for models on this Mac, so Qwen3.5 works too. Apple Intelligence is good enough for summaries. In tests it did Write Cleanly badly (it left the filler in), and Translate rewrites every line the same way, so pick another provider for both.

## How it works

```mermaid
flowchart LR
    P[Pendant] -- BLE pages --> V[Raw page vault<br/>ledger + journal + page facts]
    V --> A[Assembler<br/>encounters by 2 min gap]
    A --> E[Streaming exporter<br/>one WAV per encounter]
    M[Mac audio + mic] --> L[(Library)]
    E --> L
    L --> W[whisper.cpp<br/>words + timestamps]
    L --> D[FluidAudio<br/>speaker per line]
    W --> T[Transcript]
    D --> T
    T --> S[Summary / Write Cleanly<br/>optional LLM]
    T --> C[CLI + search]
```

The pendant stores about 1.5 s Opus pages in flash. Each page header holds the time the page **starts**, which the app sets on connect. The app saves raw pages first, groups pages into encounters when the gap between them is under two minutes, and writes one WAV per encounter. A clock anchor per page maps an audio offset back to wall-clock time. This gives the time of day on every line and exact cut points.

Only the raw pages are the source of truth. Exports, transcripts and summaries can be rebuilt from them. Pages with an unset or future clock are kept, but they lose their time and the recording shows "times are approximate".

## Privacy and safety

- No Limitless API, account, telemetry, analytics or remote logging.
- One destructive pendant command is used: freeing pages already stored locally, and only if you turn on "free pendant storage after a sync". Reset, Wi-Fi, backend and key commands are not exposed.
- By default, transcription and speaker detection run on the Mac. Speaker models download once from Hugging Face on first use. No audio or text is sent.
- If you turn on **Online** transcription, the audio of recordings you transcribe (and, after a sync, new recordings) is uploaded to `api.elevenlabs.io`. The sidebar then says "Audio sent to api.elevenlabs.io". Switch back to **On this Mac** at any time.
- Apple Intelligence and local models (Ollama over loopback) keep the transcript text on your Mac. With the `claude` or `codex` CLI or a remote endpoint, summaries (when automatic summaries are on, as they are by default) and, after asking, Write Cleanly and Translate send transcript text to that provider. The sidebar says where. Remote endpoints need HTTPS. Redirects and Limitless hosts are blocked.
- Voice prints are numbers made from a voice, kept in your library on this Mac. They are used only to guess names for speakers you named before. Deleting a recording removes its prints.
- Provider credentials live only in the macOS Keychain.

## Requirements

- macOS 26+
- Xcode 26.4+ (Swift 5.9+ tools, macOS 26 SDK)
- [libopus](https://opus-codec.org/), pkg-config, and whisper.cpp with its ggml and libomp (the app bundle copies them from Homebrew, and release builds include them):

  ```sh
  brew install opus pkg-config whisper.cpp ggml libomp
  ```

The portable core (everything except `LessLimitlessApp`) also builds and tests on Linux:

```sh
sudo dnf install swift-lang opus-devel   # Debian/Ubuntu: libopus-dev + a Swift toolchain
```

## Build

```sh
git clone https://github.com/Shadester/lesslimitless.git
cd lesslimitless
swift package resolve
swift test
swift test
./scripts/build-macos.sh --debug
open "dist/Less Limitless.app"
```

Signed release DMG:

```sh
./scripts/build-macos.sh \
  --identity "Developer ID Application: Your Name (TEAMID)" \
  --version 0.2.2 --build 1 --dmg --test
```

To notarize, create an `xcrun notarytool` Keychain profile first, then add `--notary-profile lesslimitless-notary --notarize`. The script embeds `libopus`, rewrites its load path, signs nested code first, verifies the signature and staples the result. It never stores Apple credentials.

## First run

1. Open the app and grant Bluetooth access.
2. Press **Sync** next to the pendant. Pages are stored and grouped into recordings.
3. Open **Day** (⌘5) or the Library. Cut the day into conversations, and hide or delete lines you do not want.
4. Transcription starts by itself once a model is downloaded. Speakers and times are added.
5. Name the speakers on the **Speakers** page (⌘3) or in the Transcript tab. Voices you named before are named for you, and you confirm them. The automatic summary waits until every speaker has a name, and you can also press **Summarize** yourself. Turn **Wait until speakers have names** off in Settings to summarize at once. **Write Cleanly** and **Translate** are on request.
6. In **Settings**, choose a summary provider (and another one for Write Cleanly and Translate if you like), turn automatic summaries on or off, show or hide the Record page, and choose whether to free pendant storage after a sync.

## GitHub Actions releases

`CI` runs on pushes and pull requests to `main`. Run **Release macOS app** manually and pick the release tag as the ref. It builds that tag, signs, notarizes, staples, and attaches a DMG to a GitHub Release. Set these repository secrets first:

| Secret | Purpose |
| --- | --- |
| `BUILD_CERTIFICATE_BASE64` | Base64 Developer ID Application `.p12` |
| `P12_PASSWORD` | Password for the `.p12` |
| `KEYCHAIN_PASSWORD` | Temporary CI keychain password |
| `APPLE_API_KEY_BASE64` | Base64 App Store Connect API `.p8` key |
| `APPLE_API_KEY_ID` | API key ID |
| `APPLE_API_ISSUER_ID` | Issuer ID |
| `SPARKLE_ED_PRIVATE_KEY` | Private key that signs updates (see below) |

No Apple ID password or provisioning profile is needed.

## Updates

The app updates itself with [Sparkle](https://sparkle-project.org). It reads `appcast.xml` from the latest GitHub Release. The app asks once whether to check automatically, then checks about once a day. Use **Check for Updates…** in the app menu to check now. Version 0.1.0 cannot update itself, so install the next version by hand.

To make the signing key, one time:

```sh
swift package resolve
.build/artifacts/sparkle/Sparkle/bin/generate_keys             # prints the public key for Resources/Info.plist
.build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle.key
gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle.key && rm sparkle.key
```

## Use the library from an LLM

The app bundle includes `lesslimitless`. Link it into your path:

```sh
ln -s "/Applications/Less Limitless.app/Contents/MacOS/lesslimitless" ~/.local/bin/lesslimitless
```

Let Claude Code use it:

```sh
ln -s "$PWD/skills/lesslimitless" ~/.claude/skills/lesslimitless
```

Commands: `search`, `list`, `show`, `transcript`, `tasks`, `day`, `edit`, `task`. JSON output includes `time`, `decisions`, `openQuestions` and `speakerNames`. `--library DIR` uses another library folder. Run `lesslimitless help` for details. The app and the CLI can run together; the app refreshes when the CLI changes something.

## Pendant hardware

Light colors, reset and pairing: [docs/PENDANT_HARDWARE.md](docs/PENDANT_HARDWARE.md).

## Layout

- `Sources/Domain`: recording, transcript, library, `ClockAnchor`, day timeline and voice print models.
- `Sources/PendantKit`: BLE protocol, page vault (`PendantPageLedger`, `PendantPageIndex`), session assembler, Opus decode, streaming WAV exporter, whisper process engine, transcript cleaner, summarizer, provider clients.
- `Sources/LessLimitlessApp`: SwiftUI shell, Library, Day timeline, Speakers page, Mac capture, speaker diarization, the Apple Intelligence provider. The only target that links FluidAudio, so Linux stays clean.
- `Sources/LessLimitlessCLI`: the `lesslimitless` tool.
- `skills/lesslimitless`: Claude Code skill for the CLI.
- `scripts/build-macos.sh`: bundle, sign, notarize and DMG.
- `docs`: [product spec](docs/PRODUCT_SPEC.md) and hardware notes.
- `Tests`: protocol, vault, decode, export, search, transcription and provider tests.

## Limitations

- Mac capture mixes microphone and system audio without echo cancellation; use headphones to avoid doubled speech.
- Raw Opus without packet boundaries is deliberately not decoded. Guessing can corrupt audio.
- Very quiet background music can still produce junk lines. Hide or delete them.
- Merging across recordings from the Day view is not built yet.
- Apple Intelligence is a small model: its summaries are rougher than Claude's, and Write Cleanly (and so probably Translate) does not work well with it.
- Voice prints are a guess: names they fill in are marked, and you confirm them. They need a speaker named once first.

## Contributing

Keep features local-first and non-destructive. Do not add Limitless endpoint calls. Add tests for protocol, storage or processing changes and run `swift test`.

## License

[MIT](LICENSE). Bundled libraries (libopus, whisper.cpp, FluidAudio, Sparkle) keep their own licenses. The pendant protocol notes in [docs/PRODUCT_SPEC.md](docs/PRODUCT_SPEC.md) say where they came from; review them before commercial use.
