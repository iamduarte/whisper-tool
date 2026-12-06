# Backlog

Where the project stands and what's next. Newest decisions at the top of
each section; move items to "Done" with the release that shipped them.

## Status (2026-12-06)

- **v0.1.0 released**: https://github.com/iamduarte/whisper-tool/releases/tag/v0.1.0
  (share https://github.com/iamduarte/whisper-tool/releases/latest/download/WhisperTool.zip).
- Repo is public, MIT licensed. Issues are open.
- Releases: `scripts/release.sh <version>` on master → tag `v<version>` →
  `.github/workflows/release.yml` tests, builds, signs and publishes. Only
  `v*` tags release; pushes and merges to master don't.
- Signing: self-signed "Whisper Tool Local Signing" certificate, in the
  maintainer's login keychain and in the `release` environment's secrets
  (v* tags only). Same certificate everywhere = permissions survive upgrades.
  Losing it means every user re-grants Accessibility once.
- Engines: Whisper (large-v3-turbo default, beam 5, auto language among
  EN/PT/UK/DE) and Parakeet v3 / Ultra (FluidAudio, macOS only).
- Measured on an M2 Air: Whisper turbo ~3–4 s from release to paste, ~1 GB
  RAM loaded; Parakeet near-instant, 100–200 MB, but less accurate,
  especially in Portuguese.

## Next

1. **Check the release as a user would.** Download the latest zip in a
   browser, replace the installed app, and confirm:
   - the first-launch "Open Anyway" steps in the README match what macOS shows;
   - Accessibility and Microphone permissions are kept (same certificate).
   Then share the link with the team.
2. **Pick the default engine/model from real speech.** Turn on Settings →
   Save recordings, dictate 10–20 typical clips each in PT and EN, write
   `<clip>.ref.txt` files, then:
   `swift run -c release wt-bench --compare ~/Library/Application\ Support/WhisperTool/Recordings --models large-v3-turbo,large-v3-turbo-q5_0,parakeet-tdt-0.6b-v3,parakeet-ultra`.
   Decide whether large-v3-turbo stays the default (README's decisions table
   still says "to be confirmed") and whether Parakeet stays in the app.
   The resampler fix and 200 ms release tail (v0.1.0) may already have
   improved Parakeet's PT results; compare on the new recordings.
3. **Bump `actions/checkout@v4` to `@v5`** in `release.yml`: GitHub warns
   that v4 runs on the deprecated Node.js 20.
4. **CI on every push and pull request**: build and test on Linux and macOS
   (`scripts/test.sh`), and fetch the tiny model (cached) so the whisper.cpp
   integration tests run there too (they're skipped in the release job).
   Today problems only show up when a release tag is built.

## Later

- **Faster Whisper on short clips**: use `audio_ctx` sized to the clip in the
  app (`wt-bench --audio-ctx fit` exists). Measure speed and WER with
  `--compare` first: on CPU with the tiny model, beam search with a reduced
  context was slower, not faster.
- **Custom vocabulary**: let users list names and jargon, passed to Whisper
  as an initial prompt.
- **Update check**: "a new version is available" from the GitHub latest
  release API (works anonymously now that the repo is public).
- **Notarization**: an Apple Developer ID ($99/year) would remove the
  first-launch Gatekeeper prompt. Add signing with it and `notarytool` to the
  release workflow. Switching certificates resets users' permissions once.
- **Recordings housekeeping**: show the folder's size in Settings, or offer
  to delete old recordings. Nothing is deleted automatically today.
- **Swift Testing**: port the XCTest suites.

## Known limitations

- Parakeet can't be restricted to EN/PT/UK/DE: it picks the language
  itself. The app's language hint only filters the alphabet.
- Apple Silicon and macOS 14+ only, by design.
- `WhisperSpeechModel.timings()` leaks a tiny struct per call (only
  wt-bench uses it).
- Release zips have a fixed name (`WhisperTool.zip`) so the "latest" link
  works; the version is in the release title.

## Done

- v0.1.0 (2026-12-06): menu-bar push-to-talk app; whisper.cpp on Metal;
  auto language among EN/PT/UK/DE; Fast/Accurate decoding; keep-loaded
  "Always" and preloading; Parakeet engine; anti-aliased resampler; 200 ms
  release tail; Save recordings and `wt-bench --compare` with WER; stable
  signing certificate; app icon; MIT license; release workflow.
