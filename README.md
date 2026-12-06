# Less Limitless

A private, local-first macOS app for the Limitless Pendant and Mac audio capture.

Less Limitless connects to the pendant directly over Bluetooth Low Energy, stores recordings on your Mac, and is designed to work without a Limitless account or any Limitless API endpoint.

> **Project status:** active development. The app runs on macOS 26+ with pendant sync, optional Mac capture, local transcription, summaries and tasks. The portable core is tested on Linux. Export, library filters, onboarding and a notarized release are still to come. See `docs/PRODUCT_SPEC.md`.

## Highlights

- **Direct pendant BLE access** — discovery, pairing trigger, battery reading, status/info requests, and stored-page download.
- **Safe local sync** — raw flash pages are hash-verified, stored atomically, and the pendant is never told to delete anything until they are safely stored. Freeing pendant storage after a sync is an opt-in setting and is off by default.
- **Pendant audio pipeline** — bounded protobuf parsing, session grouping, Opus packet provenance, libopus decode, and WAV export.
- **Mac capture** — ScreenCaptureKit system or per-app audio plus optional microphone input, written as recoverable CAF segments with a manifest.
- **Cut the day into conversations** — split a recording at any transcript line, merge neighbours, or let your summary provider suggest where one conversation ends. Cuts are exact (page by page, about 1.4 s) and undoable.
- **Local library and search** — durable recording metadata, notes, tags, transcript segments, generated artifacts, and diacritic-insensitive full-text search.
- **Local transcription** — runs a user-supplied whisper.cpp-compatible executable through `Process`; no shell or network calls. The spoken language is detected across the whole recording and can be any language whisper knows, not only Swedish and English.
- **Engine choice** — Settings lets you pick whisper.cpp (99 languages, the default) or FluidAudio's Parakeet (much faster, 25 European languages, finds the language itself). On one noisy Swedish test recording Parakeet made more mistakes than whisper, so try both on your own audio.
- **Speakers** — [FluidAudio](https://github.com/FluidInference/FluidAudio) (CoreML, on the Mac) works out who spoke when. With the whisper engine, whisper writes the words and FluidAudio only adds the "Speaker 1", "Speaker 2" labels. Right-click a transcript line to rename a speaker; the names are used in the summary and the export.
- **Time of day** — every transcript line shows the 24-hour time it was said (14:32:05), kept right across the gaps in a pendant day. The summary and the clean text use it too.
- **Write Cleanly** — Actions > Write Cleanly… rewrites a transcript as readable, correctly written text in the recording's language (no filler, clear mis-hearings fixed, speaker names kept) and shows it as its own card with a Copy button. The transcript stays as it is. It sends the transcript text to your summary provider, and asks first.
- **Summaries** — decisions, action items (with owner and due date), open questions and a title, from a transcript that carries timestamps and speakers. Long recordings are summarized in parts and merged.
- **Optional LLM providers** — explicit OpenAI-compatible, text-only requests. HTTP is limited to loopback; remote providers require HTTPS; redirects and Limitless hosts are blocked.

## Privacy and safety

- No Limitless API, account, ingestion, or cloud dependency.
- No telemetry, analytics, or remote logging.
- Only one destructive pendant command is used: freeing pages already stored locally, and only if you turn on "free pendant storage after a sync". Reset, Wi-Fi, backend, and key-injection commands are not exposed.
- Raw pendant data is preserved before parsing or decoding.
- Speaker detection runs on the Mac. Its models download once from Hugging Face on first use; no audio or text is sent.
- Local LLMs can run over loopback. External providers are opt-in and receive transcript text only.
- Provider credentials are stored only in macOS Keychain; local settings persist endpoint/model paths but not the secret.

## Requirements

### macOS app

- macOS 26+
- Xcode 15+ / Swift 5.9+
- [libopus](https://opus-codec.org/):

```sh
brew install opus
```

### Linux core tests

```sh
sudo dnf install swift-lang opus-devel
```

For Debian/Ubuntu, install `libopus-dev` plus a Swift toolchain.

## Build and run

Clone the repository and resolve dependencies:

```sh
git clone https://github.com/Shadester/lesslimitless.git
cd lesslimitless
swift package resolve
```

Run the portable test suite:

```sh
swift test
swift test -c release
```

Build the macOS executable:

```sh
swift build -c debug --product LessLimitlessApp
swift build -c release --product LessLimitlessApp
```

Create a local development app bundle:

```sh
./scripts/build-macos.sh --debug
open "dist/Less Limitless.app"
```

Create a signed release DMG:

```sh
./scripts/build-macos.sh \
  --identity "Developer ID Application: Your Name (TEAMID)" \
  --version 0.1.0 --build 1 --dmg --test
```

To notarize, first create an `xcrun notarytool` Keychain profile on the Mac, then run:

```sh
./scripts/build-macos.sh \
  --identity "Developer ID Application: Your Name (TEAMID)" \
  --notary-profile lesslimitless-notary --notarize --dmg
```

The script embeds Homebrew's `libopus`, rewrites its load path to the app bundle, signs nested code before the app, verifies the signature, and staples notarized output. It never stores Apple credentials in the repository.

## GitHub Actions releases

`CI` runs on pushes and pull requests to `main`. Run **Release macOS app** manually from GitHub Actions after selecting a release tag/ref; it signs, notarizes, staples, and attaches a DMG to a GitHub Release.

Configure these repository secrets before dispatching a release:

| Secret | Purpose |
| --- | --- |
| `BUILD_CERTIFICATE_BASE64` | Base64-encoded Developer ID Application `.p12` |
| `P12_PASSWORD` | Password for the `.p12` |
| `KEYCHAIN_PASSWORD` | Temporary CI keychain password |
| `APPLE_API_KEY_BASE64` | Base64-encoded App Store Connect API `.p8` key |
| `APPLE_API_KEY_ID` | App Store Connect API key ID |
| `APPLE_API_ISSUER_ID` | App Store Connect issuer ID |

The workflow does not need Apple ID passwords or provisioning profiles because it uses Developer ID signing and an App Store Connect API key for notarization.

## Use the library from an LLM

The app bundle includes `lesslimitless`, a command-line tool that searches and edits the library (JSON output). Link it into your path:

```sh
ln -s "/Applications/Less Limitless.app/Contents/MacOS/lesslimitless" ~/.local/bin/lesslimitless
```

To let Claude Code use it, install the skill from this repo:

```sh
ln -s "$PWD/skills/lesslimitless" ~/.claude/skills/lesslimitless
```

Commands: `search`, `list`, `show`, `transcript`, `tasks`, `day`, `edit`, `task`. Run `lesslimitless help` for the details. The app and the CLI can run at the same time; the app refreshes when the CLI changes something.

## Pendant hardware

Light colors, how to reset the pendant, and how to pair it: [docs/PENDANT_HARDWARE.md](docs/PENDANT_HARDWARE.md).

## Architecture

```text
Pendant BLE ──> raw page vault ──> parser/session assembly ──> packet stream/WAV
                                                               └─> durable library/search

Mac system/app audio + microphone ──> recoverable CAF segments ──> durable library

WAV/audio ──> local whisper.cpp process ──> timestamped transcript ──> local search
         └──> FluidAudio diarization ──────────> speaker per line ──┘└─> optional configured LLM
```

Key modules:

- `Sources/PendantKit` — BLE protocol, vault, parsing, Opus/WAV, library, transcription, optional provider client.
- `Sources/Domain` — durable recording, transcript, library, transcription, and provider models.
- `Sources/LessLimitlessApp` — SwiftUI shell, Mac capture service, Record and Library views, speaker diarization (the only module that links FluidAudio, so the Linux build stays clean).
- `Tests` — protocol, storage, decode, export, search, transcription, and provider tests.

## Current limitations

- Mac capture segments are finalized into a single local M4A asset and registered in the library; microphone and screen tracks are still not mixed into one combined track.
- Playback controls exist for finalized local assets; waveform/detail enhancements and a unified pendant/Mac playback experience remain to be validated on macOS hardware.
- Pendant session export and Mac capture are not yet unified into a playback/detail screen.
- macOS hardware validation, Developer ID credentials, notarization execution, updater, and a production release DMG still need to be performed on a Mac.
- Raw Opus bytes without explicit packet boundaries are deliberately not decoded; guessing packet boundaries can silently corrupt audio.

## Contributing

Please keep new features local-first and non-destructive. Do not add Limitless endpoint calls. Add tests for protocol, storage, or processing changes, and run:

```sh
swift test
```

See [`docs/PRODUCT_SPEC.md`](docs/PRODUCT_SPEC.md) for the architecture and longer-term roadmap.

## License

This repository does not currently include a release license. Review the reverse-engineered protocol provenance in [`docs/PRODUCT_SPEC.md`](docs/PRODUCT_SPEC.md) before redistribution or commercial use.
