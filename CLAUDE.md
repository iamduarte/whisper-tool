# CLAUDE.md

Guidance for AI coding agents (Claude Code and others) working in this
repository. Read it fully before changing anything. Also read:

- `BACKLOG.md`: current status, what's next, known limitations. **Start here
  when deciding what to work on**, and update it when you finish an item.
- `README.md`: user and developer docs, plus the "Decisions made during the
  build" table, which explains why things are the way they are.
- `docs/specs/2026-12-04-whisper-tool-design.md`: the original design
  (goals, anti-goals, resource lifecycle).
- `docs/research/2026-12-05-speech-engines.md`: Whisper vs Parakeet vs
  WhisperKit vs Superwhisper, with sources.

## What this is

Whisper Tool is a native macOS menu-bar push-to-talk dictation app. Hold
Right ⌘, speak, release, and the text is pasted where the cursor is.
Transcription is fully local: whisper.cpp on Metal (default
`large-v3-turbo`, beam search, auto language among EN/PT/UK/DE), or
optionally NVIDIA Parakeet via FluidAudio (Core ML). Apple Silicon, macOS
14+. The repo is public and MIT licensed, released as zips on GitHub Releases.

## How development works (important)

- The maintainer's agent sessions usually run on a **Linux server**, and the
  app is tested on an **M2 MacBook Air**, often by a separate agent there
  whose reports the maintainer pastes in.
- On Linux you can build and test `WhisperCore`, `SpeechEngines` (Whisper
  only) and `wt-bench`, including real whisper.cpp inference with the tiny
  model. You **cannot** compile the app target (it builds to a stub off macOS),
  FluidAudio/Parakeet, AppKit/SwiftUI code, `scripts/build-app.sh`, the
  keychain scripts or the release workflow.
- So code under `#if os(macOS)` or `#if canImport(FluidAudio)` is unverified
  until it is built on a Mac. Write it carefully, re-read it, keep it thin,
  and say clearly in your report that it hasn't been compiled. Put logic in
  `WhisperCore`, where it can be tested.
- Steps that need the Mac's GUI, keychain or privacy permissions go to the
  maintainer as exact commands to run.

## Commands

```sh
# Linux: Swift comes from swiftly; load it first in each shell
. ~/.local/share/swiftly/env.sh

scripts/fetch-test-model.sh        # once: models/ggml-tiny.bin (78 MB) for integration tests
scripts/test.sh                    # builds whisper.cpp if needed, then swift test
swift test --filter DictationControllerTests   # one suite
swift build --build-tests 2>&1 | grep -E "error|warning:"   # keep this empty

swift run -c release wt-bench --model models/ggml-tiny.bin --language en vendor/whisper.cpp/samples/jfk.wav
swift run -c release wt-bench --compare <folder> --models a,b   # WER over saved recordings

# macOS only
scripts/build-app.sh [--install]   # build, sign, zip → dist/; --install copies to /Applications
scripts/release.sh 0.2.0           # on clean, synced master: bump plist, tag v0.2.0, push → CI release
python3 scripts/make-icon.py       # regenerate App/AppIcon.icns from App/AppIcon-source.jpg
```

whisper.cpp is a git submodule (`vendor/whisper.cpp`, pinned v1.9.6), built by
`scripts/build-whisper.sh` into `.whisper/<platform>/lib` as static libs.

## Architecture

```
Package.swift (tools 5.10, Swift 5 language mode, macOS 14)
  CWhisper        C shim + headers for whisper.cpp; links the static libs
  WhisperCore     everything platform-independent (tested on Linux)
  SpeechEngines   Engines.providers(): Whisper everywhere, Parakeet if canImport(FluidAudio)
  WhisperTool     the app (all files wrapped in #if os(macOS); stub main elsewhere)
  wt-bench        CLI: time one model on a WAV, or --compare models over clips
  WhisperCoreTests  XCTest
```

The dictation flow:

1. `HotkeyMonitor` (NSEvent) → `ModifierHotkeyTracker` (`Hotkey.swift`) →
   `DictationController.handle(_:)`.
2. `DictationController` is the `@MainActor` state machine. It records with
   `MicrophoneRecorder` and keeps recording 200 ms after release (`releaseTail`).
   It drops taps, silence and recordings that are too short.
3. `AudioProcessing.prepareForWhisper` downmixes and resamples to 16 kHz
   with a Kaiser-windowed sinc filter (`Audio.swift`).
4. `ModelLifecycle` (actor) loads models through
   `ModelProviders.load(CatalogModel)`. It keeps them warm for N minutes or
   "Always", and `prewarm()` loads at launch and on model change.
5. A `LoadedSpeechModel` does the transcription:
   - `WhisperRunner`: `WhisperSpeechModel` on its own serial DispatchQueue,
     because whisper.cpp blocks;
   - `ParakeetRunner`: in `SpeechEngines`.
6. `TranscriptCleaner` strips the text, then `PasteboardInserter` pastes it
   with ⌘V and restores the clipboard.
7. `onProcessed` hands the audio and result to `RecordingArchive` when
   "Save recordings" is on.

Key types:
- `CatalogModel` (+ `SpeechEngine`): the model catalog. Its ids are
  persisted in settings and used by `wt-bench`, so never rename one.
- `AppSettings` (`Settings.swift`): one JSON blob in UserDefaults.
- `TranscriptionOptions`: `LanguageMode` `.fixed`/`.detect(among:)`, plus
  `DecodingStrategy`.
- `AppModel` (app): observable UI state, downloads and permissions.
- `AppDelegate`: the composition root.

## Conventions

- **The build stays warning-free** on Linux. Check with the grep above.
- **Testability:** inject time (`Sleeper`), network (`DownloadTransport`),
  recorder, inserter, transcriber and settings. Fakes live in
  `Tests/WhisperCoreTests/TestSupport.swift`. New core logic gets tests;
  state-machine changes get `DictationControllerTests`.
- **Settings stay backward compatible:**
  - a new `AppSettings` field needs a default, a `CodingKeys` case and a
    lenient line in `init(from:)` (`try? decodeIfPresent ?? default`);
  - add a test that older JSON still loads.
- **Platform guards:** AppKit/SwiftUI only in `WhisperTool` under
  `#if os(macOS)`; FluidAudio only in `SpeechEngines` under
  `#if canImport(FluidAudio)`. `WhisperCore` must build on Linux. Guard
  Apple-only APIs there with `#if canImport(Accelerate)`, `#if
  canImport(CryptoKit)`, etc., and give them a portable fallback.
- **Concurrency:** UI and controller are `@MainActor`, the lifecycle is an
  actor, and loaded models are `Sendable` and serialize their own work. Use
  `NSLock.withLock` in async code, not `lock()`/`unlock()`.
- **Docs are part of the change:**
  - update the README (user steps, "Where things live", the decisions table)
    when behaviour or structure changes;
  - update `BACKLOG.md` when you start or finish an item.
  The README is for users and outside developers: no internal-only wording.

## Gotchas (learned the hard way)

**Builds**
- **FluidAudio declares `public struct FluidAudio`,** so `FluidAudio.Language`
  doesn't resolve. `SpeechEngines/FluidAudioNames.swift` imports only
  FluidAudio and defines typealiases (`FluidLanguage`, `FluidDownloadProgress`).
  Use those.
- **FluidAudio is pinned `exact: "0.18.5"`,** and its manifest needs Swift
  6.0+. Bump it deliberately, and re-check its API (`AsrModels`,
  `AsrManager`, `TdtDecoderState`).
- **On Linux, whisper.cpp must use `GGML_NATIVE=ON`.** The server's CPU has
  no AVX2/FMA, so a generic build crashes with SIGILL in `ggml_cpu_init`.
  After changing ggml flags, `rm -rf .build` so Swift relinks.
- **On macOS, Metal uses `GGML_METAL_EMBED_LIBRARY=ON`** (the shader source
  is compiled at runtime), so CI doesn't need the `metal` toolchain.
- **Running tests on macOS needs full Xcode,** because the Command Line Tools
  have no XCTest. Stale CLT C++ headers can break builds; the fix is in the
  README's Troubleshooting.

**Models and transcription**
- **Parakeet ignores the language setting:** it detects the language itself,
  and the hint only filters by alphabet. It needs at least 0.3 s of audio;
  `ParakeetRunner` pads to 1 s. Its models live in
  `~/Library/Application Support/FluidAudio/Models`, outside `ModelStore`.
- **A fixed Whisper language translates other speech into it.** That's why
  Auto (detect among EN/PT/UK/DE) is the default. Auto costs one extra
  encoder pass.
- **On an M2, beam (5) and greedy decoding cost about the same,** because
  the encoder dominates. The cold load of large-v3-turbo is about 6.8 s,
  hence preloading.

**Signing and release**
- **macOS ties privacy permissions to the code signature.** Ad-hoc builds
  lose Accessibility on every rebuild. Builds and releases are signed with
  the self-signed **"Whisper Tool Local Signing"** certificate, which lives
  in the maintainer's keychain and in the GitHub `release` environment's
  secrets. **Never replace or regenerate it casually:** a new certificate
  forces every user to grant Accessibility again.
- **Pipes:** scripts use `set -euo pipefail`, so `cmd | head` kills `cmd`
  with SIGPIPE and aborts the script. Avoid that pattern; see
  `create-signing-cert.sh`.
- **Use `/usr/bin/openssl` (LibreSSL) for `.p12` files on macOS.** `security
  import` can't read Homebrew OpenSSL 3's output.
- **`sed -i` differs between GNU and BSD.** Scripts that run on both use
  `perl -0pi -e`; see `release.sh`.

## Releases

- Only pushing a `v*` tag releases. Pushes and merges to `master` don't.
- `scripts/release.sh <x.y.z>` sets `CFBundleShortVersionString`, bumps
  `CFBundleVersion`, commits "Release x.y.z", tags and pushes.
- `.github/workflows/release.yml` (macos-15 runner, `release` environment)
  then:
  1. checks the tag matches the plist and imports the certificate into a
     temporary keychain;
  2. runs the tests;
  3. runs `build-app.sh` with `CODESIGN_IDENTITY` set, and verifies the
     signing authority;
  4. publishes `WhisperTool.zip`. The fixed name keeps
     `releases/latest/download/WhisperTool.zip` stable.

  It refuses to publish anything unsigned or ad-hoc signed.
- `scripts/setup-release-signing.sh` was a one-time step and is already done.

## Git and collaboration

- **Commit, push, merge, tag or release only when the maintainer explicitly
  asks.** Finish the work, summarize it (including what couldn't be verified
  on Linux), then ask.
- `master` is the release branch: work on a branch and open a PR with
  `gh pr create`. Merge only when told to, with `gh pr merge --merge`.
- Commit messages: an imperative subject, then a body that explains why.
- Never commit secrets, `.p12` files, `models/`, `dist/` or `.whisper/`.
  The repo is public.
