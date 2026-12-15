# Whisper Tool

Local push-to-talk dictation for macOS. Hold a key, speak, and the text is
pasted into whatever app has focus. Speech recognition runs entirely on your
Mac with [whisper.cpp](https://github.com/ggml-org/whisper.cpp) on the GPU
(Metal), or optionally NVIDIA's Parakeet on the Neural Engine through
[FluidAudio](https://github.com/FluidInference/FluidAudio). After the
one-time model download it needs no network.

- Apple Silicon, macOS 14 (Sonoma) or later
- Auto-detects English, Portuguese, Ukrainian or German, or set any Whisper
  language by hand
- Menu-bar only, no Dock icon. Near-zero CPU at idle. The model loads at
  launch and is freed after a few idle minutes, or kept loaded ("Always")
- Free and open source ([MIT](LICENSE)). No account, no telemetry: audio
  never leaves your Mac

Design rationale: [docs/specs/2026-12-04-whisper-tool-design.md](docs/specs/2026-12-04-whisper-tool-design.md).
Status and roadmap: [BACKLOG.md](BACKLOG.md).

---

## Installing

1. Download **WhisperTool.zip** from the
   [latest release](https://github.com/iamduarte/whisper-tool/releases/latest),
   unzip it and drag **Whisper Tool.app** to **Applications**.
2. Open it. The first time, macOS blocks it because the app isn't notarized
   (no paid Apple Developer account). Allow it once per Mac:
   - **macOS 15 (Sequoia) or later:** click **Done** in the warning, then go to
     **System Settings → Privacy & Security**, scroll down and click
     **Open Anyway** next to "Whisper Tool", then **Open Anyway** again.
   - **macOS 14 (Sonoma):** right-click the app → **Open** → **Open**.

   If macOS says the app is "damaged", or the steps above don't work, run
   this once in Terminal instead:
   `xattr -cr "/Applications/Whisper Tool.app"`
3. The setup window walks you through three things:
   - **Microphone**: click Allow.
   - **Accessibility**: click Open Settings and switch on *Whisper Tool*.
     It's needed for the global hotkey and for pasting.
   - **Speech model**: click Download (1.6 GB, once).
4. Hold **Right ⌘ Command**, speak, release. The text appears where your
   cursor is.

The language is detected automatically among English, Portuguese, Ukrainian
and German. If it guesses wrong, pick the language from the menu-bar icon
(the waveform). Hotkey, mode (hold vs. toggle), model, decoding and how long
the model stays loaded are in **Settings**.

---

## Development

The code is split so that almost everything can be built and tested
without a Mac:

| Target | What | Platforms |
|---|---|---|
| `CWhisper` | C bridge to vendored whisper.cpp (`vendor/whisper.cpp`, pinned v1.9.6) | macOS, Linux |
| `WhisperCore` | Dictation state machine, settings, hotkey logic, audio resampling, model catalog/download, model lifecycle, whisper.cpp wrapper | macOS, Linux |
| `SpeechEngines` | Plugs the engines in: Whisper, plus Parakeet through FluidAudio | macOS (Whisper only on Linux) |
| `WhisperTool` | The menu-bar app: AppKit/SwiftUI, AVAudioEngine mic, Accessibility paste, HUD | macOS (stub elsewhere) |
| `wt-bench` | CLI: time a model on a WAV, or compare models over saved recordings | macOS, Linux |
| `WhisperCoreTests` | Unit tests plus whisper.cpp integration tests | macOS, Linux |

### Prerequisites

- **macOS:** Xcode 16+ or its Command Line Tools (`xcode-select --install`),
  i.e. Swift 6.0 or later (FluidAudio needs it), and `brew install cmake`.
  Running the tests on macOS needs full Xcode: the Command Line Tools have no
  XCTest. Building the app works with either.
- **Linux:** a Swift 6.0+ toolchain ([swiftly](https://www.swift.org/install/linux/))
  and `cmake`, `g++`. Parakeet is macOS-only, so Linux builds run Whisper only.

```sh
git clone --recursive https://github.com/iamduarte/whisper-tool.git
# or, in an existing clone:
git submodule update --init
```

### Test

```sh
scripts/fetch-test-model.sh   # once: 78 MB tiny model for integration tests
scripts/test.sh               # builds whisper.cpp if needed, runs swift test
```

Without the tiny model, the integration tests are skipped and everything
else still runs.

### Build and run the app (macOS)

```sh
scripts/build-app.sh             # → dist/WhisperTool-<ver>.zip (app in dist/app.noindex/)
scripts/build-app.sh --install   # …and copy it to /Applications
```

> **Keep permissions across rebuilds.** macOS ties the Accessibility grant
> to the app's code signature. Ad-hoc signatures change on every build, so
> macOS drops the grant (the toggle may still *look* on). Fix it once per
> Mac:
>
> ```sh
> scripts/create-signing-cert.sh       # self-signed cert in your login keychain
> scripts/build-app.sh --install       # now signed with it; "Always Allow" if asked
> tccutil reset Accessibility io.github.iamduarte.whispertool   # last time
> ```
>
> Then grant Accessibility from the setup window. Later rebuilds keep it.
> Without the certificate, run the `tccutil` line after every install.
> Zips signed with the same certificate also keep users' permissions
> across upgrades.

The app icon is `App/AppIcon.icns`, made from `App/AppIcon-source.jpg` by
`scripts/make-icon.py` (needs Pillow and NumPy). Rerun it after changing the
source art.

### Releasing

Releases are built on GitHub, not on your Mac:

```sh
scripts/release.sh 0.2.0   # on an up-to-date master: bumps App/Info.plist, commits, tags v0.2.0, pushes
```

The tag starts `.github/workflows/release.yml`. It runs the tests, builds the
app, signs it and publishes `WhisperTool.zip` with generated release notes.
`…/releases/latest/download/WhisperTool.zip` always points at the newest.

Releases are signed with the same self-signed certificate as local builds,
so users keep their permissions across upgrades. Set that up once, after the
repo is public (GitHub environments need a public repo on free plans):

1. Keychain Access → login → My Certificates → right-click
   **Whisper Tool Local Signing** → Export… → save a `.p12` with a password.
2. `scripts/setup-release-signing.sh path/to/exported.p12`, then delete the
   `.p12`.

The certificate is stored in a `release` environment that only `v*` tags
can use, so other branches, pull requests and forks can't read it. Anyone
holding its private key can sign apps that macOS treats as this one, which
inherit its Accessibility permission. Keep the exported file off disk and
out of git.

### Benchmark models

```sh
swift run -c release wt-bench --download --model large-v3-turbo vendor/whisper.cpp/samples/jfk.wav
swift run -c release wt-bench --model small --greedy my-recording.wav
swift run -c release wt-bench --model large-v3-turbo --language pt portuguese.wav
swift run -c release wt-bench --greedy --audio-ctx fit my-recording.wav
swift run -c release wt-bench --download --model parakeet-tdt-0.6b-v3 my-recording.wav   # macOS
swift run -c release wt-bench --download --model parakeet-ultra my-recording.wav         # macOS
```

The language defaults to `auto` (detect among EN/PT/UK/DE, like the app).
Each run prints the time per encoder pass and decoder step.
`--audio-ctx fit` makes the encoder process only the clip's length instead
of a full 30 s window. It isn't used by the app yet: check that the text
stays right before relying on it.

`--download` fetches catalog models into the same folder the app uses
(`~/Library/Application Support/WhisperTool/Models`). Use
`WHISPER_TOOL_VERBOSE=1` to see whisper.cpp's own logs.

### Compare models on your own speech

1. In **Settings → General**, turn on **Save recordings for testing**. Each
   dictation is then kept in
   `~/Library/Application Support/WhisperTool/Recordings` as
   `<time>.wav` (the microphone audio at its original rate), `<time>.txt`
   (what was transcribed) and `<time>.json` (model, language, timings).
   **Show Recordings** opens the folder.
2. Dictate a mix of what you normally say, in each language.
3. For each clip you want scored, copy `<time>.txt` to `<time>.ref.txt` and
   correct it to exactly what you said.
4. Run every clip through several models:

```sh
R=~/Library/Application\ Support/WhisperTool/Recordings
swift run -c release wt-bench --compare "$R" --models large-v3-turbo,parakeet-ultra
swift run -c release wt-bench --compare "$R" --models large-v3-turbo,large-v3-turbo-q5_0,small --language pt
```

It prints each clip's transcript per model, then a summary per model: load
time, average time per clip, speed, and the word error rate (WER) over all
clips that have a `.ref.txt`. WER counts substituted, missing and extra words
against the reference, ignoring case and punctuation but not accents (so "é"
vs "e" counts as an error). Lower is better. `--models` also takes paths to
ggml `.bin` files. Turn the setting off again when done: recordings are never
deleted automatically.

### Troubleshooting

| Symptom | Fix |
|---|---|
| macOS build fails inside C++ standard headers after installing Xcode | Stale Command Line Tools headers shadow Xcode's: `sudo rm -rf /Library/Developer/CommandLineTools/usr/include/c++`, then rebuild. |
| The hotkey or pasting stops working after a rebuild, though the Accessibility toggle looks on | The signature changed (ad-hoc build). Run `scripts/create-signing-cert.sh` once, rebuild, then `tccutil reset Accessibility io.github.iamduarte.whispertool` and grant it again. |
| Finder or Launchpad still shows an old or blank icon | `killall Finder Dock` |
| Linux: tests crash with SIGILL in `ggml_cpu_init` | whisper.cpp was built for a newer CPU. `scripts/build-whisper.sh` uses `GGML_NATIVE=ON` on Linux; after changing its flags, `rm -rf .build` so Swift relinks. |

### Where things live

```
Sources/WhisperCore/
  DictationController.swift   hotkey events → record → transcribe → paste (state machine)
  Hotkey.swift                modifier-key trigger + chord detection (Right ⌘ + Tab cancels)
  ModelLifecycle.swift        load ahead or on use, keep warm N minutes or always, unload
  WhisperSpeechModel.swift    whisper.cpp wrapper (decoding params live here)
  CatalogModel.swift          model catalog: URLs, sizes, SHA-256
  ModelDownloader.swift       download + size/SHA-256 verification
  Audio.swift                 downmix, anti-aliased resample to 16 kHz, silence check
  RecordingArchive.swift      "Save recordings": clips + transcripts for wt-bench --compare
  WordErrorRate.swift         word error rate for --compare
  TranscriptCleaner.swift     strips [BLANK_AUDIO]-style tags and whitespace
  Settings.swift              AppSettings + persistence
Sources/SpeechEngines/
  Engines.swift               which engines this build has (Whisper; Parakeet on macOS)
  ParakeetModelProvider.swift Parakeet via FluidAudio
Sources/WhisperTool/
  AppDelegate.swift           wires everything together
  AppModel.swift              observable state for UI; downloads; permissions
  HotkeyMonitor.swift         NSEvent monitors → ModifierHotkeyTracker
  MicrophoneRecorder.swift    AVAudioEngine capture (engine exists only while recording)
  PasteboardInserter.swift    clipboard + Cmd+V + clipboard restore
  StatusItemController.swift  menu-bar icon and menu
  SettingsView.swift          settings / first-run setup window
  HUD.swift                   floating "Listening" pill
```

---

## Decisions made during the build

The design doc left these to the builder:

| Question | Decision | Why |
|---|---|---|
| Default hotkey & interaction | **Hold Right ⌘** (push-to-talk). Toggle mode and Right ⌥ / Right ⌃ / fn are in Settings. | Modifier-only keys are cheap to watch (no polling) and type nothing. Right ⌘ isn't used for accented characters on PT/DE/UK layouts, unlike Right ⌥. Pressing another key while holding it (⌘+Tab) cancels the recording. |
| whisper.cpp vs WhisperKit | **whisper.cpp** (Metal, static libs) | It also builds on Linux, so the transcription path is tested off-Mac. No Core ML compile step on first launch. |
| Parakeet | **Optional engine** next to Whisper: Parakeet v3 and Ultra via FluidAudio 0.18.5 (Core ML, Neural Engine), picked like any other model in Settings | Much faster in vendor benchmarks, but it picks the language itself, so Auto can't be limited to EN/PT/UK/DE. Shipped to compare on real dictation; see `docs/research/2026-12-05-speech-engines.md`. Models download to `~/Library/Application Support/FluidAudio/Models`. Weights are CC-BY-4.0 (NVIDIA). |
| Default model | **large-v3-turbo** (to be confirmed with `wt-bench` on the M2) | Per the design doc. Smaller alternatives: Turbo q5_0 (574 MB), medium, small, base. |
| Decoding | Beam search, 5 beams ("Accurate", default) or greedy ("Fast") in Settings | On an M2 with turbo, both took ~1.5 s for the 11 s JFK sample: the encoder dominates, so beams are nearly free. |
| Language | **Auto**, restricted to EN/PT/UK/DE (default); or a fixed language | Whisper scores every language, and the app takes the best of the four. Restricting avoids short-clip mix-ups (UK→RU, PT→ES). Costs one extra encoder pass. A fixed language makes Whisper translate other speech into it. |
| Model hosting | Hugging Face `ggerganov/whisper.cpp`, verified by size + SHA-256 | To use your own mirror, change `CatalogModel.baseDownloadURL`. |
| Launch at login | Off by default, toggle in Settings (`SMAppService`) | |
| Releases | GitHub Releases, built and signed by GitHub Actions on each `v*` tag. No in-app updates yet. | See "Releasing" above. |
| Bundle ID | `io.github.iamduarte.whispertool` | Change in `App/Info.plist` (and the `tccutil` line above). |
| Model loading | Loaded at launch and when switching models; freed after 5 idle min by default. "Always" keeps it loaded. | A cold load took 6.8 s on the M2, so loading on the first dictation felt slow. "Always" trades ~1.6 GB of memory for no waits. |
| End of recording | Keeps recording **200 ms** after the hotkey is released | People let go of the key while saying the last word, which clipped it. Too short to notice. |
| Resampling | Kaiser-windowed sinc low-pass (80 dB stopband, flat to 7.5 kHz), Accelerate on macOS | The first version averaged neighbouring samples, which dulled consonants (−5 dB at 7 kHz) and let aliasing through at only −9 dB. Most Macs record at 48 kHz, so every dictation goes through it. |
| Idle footprint | Mic engine created per recording; model freed after idle time unless "Always"; permission polling only while Settings is open | Anti-goal: heavier than Superwhisper at idle. |

---

## License

[MIT](LICENSE). Third-party code and models keep their own licenses:
[whisper.cpp](https://github.com/ggml-org/whisper.cpp) (MIT, vendored in
`vendor/whisper.cpp`), [FluidAudio](https://github.com/FluidInference/FluidAudio)
(Apache-2.0), OpenAI's Whisper weights (MIT) and NVIDIA's Parakeet weights
(CC-BY-4.0). The app downloads the model weights on first use; they aren't
distributed with it.
