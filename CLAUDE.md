# Less Limitless

A local-first macOS 26 app for the Limitless Pendant: SwiftUI, SwiftPM (no Xcode project), libopus, whisper.cpp, FluidAudio, Sparkle. Keep features local-first and non-destructive, never call Limitless endpoints, and add tests for protocol, storage or processing changes.

## Layout

- `Sources/Domain`: recording, transcript, library, `ClockAnchor`, day timeline and voice print models (pure, tested).
- `Sources/PendantKit`: BLE protocol, page vault (`PendantPageLedger`, `PendantPageIndex`), session assembler, Opus decode, streaming WAV exporter, whisper process engine, transcript cleaner and translator, summarizer, provider clients.
- `Sources/LessLimitlessApp`: SwiftUI shell, Library, Day timeline, Speakers page, Mac capture, speaker diarization, the Apple Intelligence provider. The only target that links FluidAudio and FoundationModels, so the rest builds on Linux. It has no tests.
- `Sources/LessLimitlessCLI`: the `lesslimitless` tool. `skills/lesslimitless`: its Claude Code skill.
- `scripts/build-macos.sh`: bundle, sign, notarize, DMG. `docs/`: product spec, hardware notes, README screenshots.
- `Tests/DomainTests`, `Tests/PendantKitTests`.

## Build, test, run

```sh
swift test                         # what CI runs
./scripts/build-macos.sh --debug   # dist/Less Limitless.app; needs brew install opus pkg-config cmake
```

- The process is named `LessLimitlessApp`, not "Less Limitless". Quit it with `pkill -x LessLimitlessApp` before relaunching. Otherwise `open` just focuses the old copy and you test stale code.
- `LESSLIMITLESS_LIBRARY=/some/dir` runs the app on another library folder (the CLI has `--library DIR`). Use it for demos and screenshots. A `HOME` override does not work, and the app would read the real library.
- The README screenshots show a made-up library (Swedish and English meetings). Do not use real recordings. `screencapture` from an agent terminal is blocked by macOS Screen Recording permission, so capture by hand.

## Releasing

The version comes from the git tag. Keep `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist` and the `--version` example in the README equal to it.

1. Commit, then `git tag -a vX.Y.Z -m "X.Y.Z"`.
2. Push `main` and the tag (ask the user first; never push on your own).
3. `gh workflow run release.yml --ref vX.Y.Z`. The workflow is manual only: a tag push alone does nothing. It tests (`swift test -c release`), builds, signs, notarizes, staples, signs the Sparkle appcast and publishes the GitHub release.
4. `gh run watch <id>`, then check the release has `Less-Limitless.dmg` and `appcast.xml`.

To redo a tag that was not released: cancel the run, `git push origin :refs/tags/vX.Y.Z`, re-tag, push, run the workflow again.

Repository secrets:

| Secret | Purpose |
| --- | --- |
| `BUILD_CERTIFICATE_BASE64` | Base64 Developer ID Application `.p12` |
| `P12_PASSWORD` | Password for the `.p12` |
| `KEYCHAIN_PASSWORD` | Temporary CI keychain password |
| `APPLE_API_KEY_BASE64` | Base64 App Store Connect API `.p8` key |
| `APPLE_API_KEY_ID` | API key ID |
| `APPLE_API_ISSUER_ID` | Issuer ID |
| `SPARKLE_ED_PRIVATE_KEY` | Private key that signs updates |

The DMG window (background, icon positions) comes from `scripts/dmg-settings.py` through `dmgbuild` (`python3 -m venv .build/dmg && .build/dmg/bin/pip install dmgbuild`, put it on `PATH`; CI installs it). The background is `Resources/dmg/background.tiff`, drawn by `scripts/make-dmg-background.sh` (needs ImageMagick); icon positions must match the arrow in it.

Signed local build: `./scripts/build-macos.sh --identity "Developer ID Application: Your Name (TEAMID)" --version X.Y.Z --build 1 --dmg --test`. To notarize, create an `xcrun notarytool` Keychain profile and add `--notary-profile lesslimitless-notary --notarize`. The script embeds `libopus`, rewrites its load path, signs nested code first, verifies the signature and staples the result. It never stores Apple credentials.

Sparkle reads `appcast.xml` from the latest GitHub Release (feed URL and public key are in `Info.plist`). To make the signing key, once:

```sh
.build/artifacts/sparkle/Sparkle/bin/generate_keys             # prints the public key for Resources/Info.plist
.build/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle.key
gh secret set SPARKLE_ED_PRIVATE_KEY < sparkle.key && rm sparkle.key
```

## Things that are not obvious

- **Summary providers** implement `SummaryBackend`. `MeetingSummarizer` cuts input by `maximumInputCharacters` and merges parts in groups that fit. Apple Intelligence (4K to 8K tokens, read at runtime) uses guided generation for summaries (`completeSummary`), because freehand JSON from the small model was often broken. Unreadable summary JSON from any provider throws and is never saved.
- Codex runs without `--output-schema`: its strict mode cannot take one schema for the summary, clean text and translation replies.
- Local endpoints get `reasoning_effort: none` (a thinking model otherwise takes minutes), a 10 minute timeout, and a retry without JSON mode on 400, 404, 422 and 501.
- Small models rewrite badly, so Write Cleanly and Translate have their own provider setting (`rewriteProviderKind`).
- Names for speakers come only from the user and from voice prints (a guess marked in `guessedSpeakerLabels`, never used to train). Summaries do not suggest names. The automatic summary waits until every speaker has a name.
- The FluidAudio diarizer runs on every transcription, also with online transcription, to make the voice prints. Prints map to labels by time overlap (`labels(for:)`).
- Action items have no due dates.
- **whisper.cpp is built from source** by `scripts/build-macos.sh` (tag in `WHISPER_TAG`, cached in `.build/`), with Core ML and `WHISPER_COREML_ALLOW_FALLBACK`. Homebrew's build has no Core ML. When `ggml-<model>-encoder.mlmodelc` sits next to the model the encoder runs on the Neural Engine (about twice as fast); without it the GPU is used. Without the fallback flag whisper-cli refuses to start when the folder is missing. The encoder is opt-in (the Speed Up button in Settings), never downloaded automatically; the default is the GPU (Metal). macOS compiles the encoder the first time it is used (about 25 s, cached per macOS build), so `AppSettingsController.warmUpEncoderIfNeeded` does that in the background.
- **whisper-cli runs with default context (no `-mc 0`).** Measured against ElevenLabs transcripts it is more accurate on most recordings, 25-45% slower, and brings back repeat loops, which `collapsingHallucinatedRepeats` removes. `-nth`, `-nf`, `-lpt`, `-et` and `--prompt` made no gain or made it worse (a prompt is ignored with `-mc 0`); `-sns` and short contexts (`-mc 64/112/128`) were worse. A custom vocabulary would go through `--prompt` with `--carry-initial-prompt`.
- **Shared library (several Macs, one folder, for example in iCloud Drive).** The folder is set per Mac: `LESSLIMITLESS_LIBRARY`, else the path in `Application Support/LessLimitless/library-path.txt`, else the default (`LibraryLocation`). Recordings are one `Recordings/<uuid>.json` each, so Macs only collide when they edit the same recording (last writer wins). Names that are not `<uuid>.json` (a sync tool's "conflicted copy") are ignored. A 0.2 `library.json` is split on first open and kept as `library.json.migrated`. `flock` still only covers processes on one Mac.
- **One Mac syncs the pendant.** The pendant has one Bluetooth pairing, and CoreBluetooth gives every Mac a different ID for it, so `pendant.json` in the library holds the pendant's own ID (`pendantID`, used in every page identity instead of the peripheral UUID) and the owner Mac. Only the owner stores pages, imports and removes unowned pages. Other Macs open the vault read-only (`PendantPageLedger.forVault`: no writes, no orphan recovery, fresh snapshot each time), and deleting a pendant recording there only records the key in `deleted-pendant-encounters.json`; the owner removes the pages on its next sync. Moving the role is manual: forget the pendant on the old Mac, pair on the new one, press "Use This Mac for the Pendant".
- **Pendant audio is a cache.** It lives in `~/Library/Caches/LessLimitless/PendantAudio` (inside the library only with `LESSLIMITLESS_LIBRARY`), mapped through `LocalLibraryStore(relocated:)`; recordings still say `PendantAudio/…`. `RawPageVault` (Opus pages) is the source; `PendantAudio/<id>.wav.export` is decoded from it. Sync (`describeForLibrary`) decodes nothing. `LibraryController.mediaURL(for:)` rebuilds a missing WAV (`exportEncounter`), and `prunePendantAudio` keeps the folder under 200 MB, deleting only audio the vault can rebuild. Never read a WAV path without going through `mediaURL`.
