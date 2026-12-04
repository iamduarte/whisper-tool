# Whisper Tool

Local push-to-talk dictation for macOS. Hold a key, speak, and the text is
pasted into whatever app has focus. Speech recognition runs entirely on your
Mac with [whisper.cpp](https://github.com/ggml-org/whisper.cpp) on the GPU
(Metal). After the one-time model download it needs no network.

- Apple Silicon, macOS 14 (Sonoma) or later
- English, Portuguese, Ukrainian and German featured; any Whisper language works
- Menu-bar only, no Dock icon. Near-zero CPU at idle, and the model is unloaded
  from memory after a few idle minutes

Design rationale: [docs/specs/2026-12-04-whisper-tool-design.md](docs/specs/2026-12-04-whisper-tool-design.md).

---

## Installing (for colleagues)

1. Unzip `WhisperTool-<version>.zip` and drag **Whisper Tool.app** to
   **Applications**.
2. The first time, **right-click the app → Open → Open**. macOS warns about
   an "unidentified developer" because the app isn't notarized (no paid Apple
   Developer account). This is needed once per Mac.
   If macOS says the app is "damaged", run this once in Terminal:
   `xattr -cr "/Applications/Whisper Tool.app"`
3. The setup window walks you through three things:
   - **Microphone**: click Allow.
   - **Accessibility**: click Open Settings and switch on *Whisper Tool*.
     It's needed for the global hotkey and for pasting.
   - **Speech model**: click Download (1.6 GB, once).
4. Hold **Right ⌘ Command**, speak, release. The text appears where your
   cursor is.

Change the language from the menu-bar icon (the waveform). Hotkey, mode
(hold vs. toggle), model and more are in **Settings**.

---

## Development

The code is split so that almost everything can be built and tested
without a Mac:

| Target | What | Platforms |
|---|---|---|
| `CWhisper` | C bridge to vendored whisper.cpp (`vendor/whisper.cpp`, pinned v1.9.6) | macOS, Linux |
| `WhisperCore` | Dictation state machine, settings, hotkey logic, audio resampling, model catalog/download, model lifecycle, whisper.cpp wrapper | macOS, Linux |
| `WhisperTool` | The menu-bar app: AppKit/SwiftUI, AVAudioEngine mic, Accessibility paste, HUD | macOS (stub elsewhere) |
| `wt-bench` | CLI: transcribe a WAV and print timings | macOS, Linux |
| `WhisperCoreTests` | Unit tests plus whisper.cpp integration tests | macOS, Linux |

### Prerequisites

- **macOS:** Xcode 15.3+ or the Command Line Tools (`xcode-select --install`),
  and `brew install cmake`.
- **Linux:** a Swift 5.10+ toolchain ([swiftly](https://www.swift.org/install/linux/))
  and `cmake`, `g++`.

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
scripts/build-app.sh             # → dist/Whisper Tool.app and dist/WhisperTool-<ver>.zip
scripts/build-app.sh --install   # …and copy it to /Applications
```

> **Permissions reset after each rebuild.** The app is ad-hoc signed, so
> every build gets a new code identity and macOS drops its Accessibility
> grant (the toggle may still *look* on). After installing a new build, run
> `tccutil reset Accessibility io.github.iamduarte.whispertool`, then grant
> it again from the setup window. Colleagues installing a release zip only
> do this when they upgrade.

### Benchmark models

```sh
swift run -c release wt-bench --download --model large-v3-turbo vendor/whisper.cpp/samples/jfk.wav
swift run -c release wt-bench --model small --greedy my-recording.wav
swift run -c release wt-bench --model large-v3-turbo --language pt portuguese.wav
```

`--download` fetches catalog models into the same folder the app uses
(`~/Library/Application Support/WhisperTool/Models`). Use
`WHISPER_TOOL_VERBOSE=1` to see whisper.cpp's own logs.

### Where things live

```
Sources/WhisperCore/
  DictationController.swift   hotkey events → record → transcribe → paste (state machine)
  Hotkey.swift                modifier-key trigger + chord detection (Right ⌘ + Tab cancels)
  ModelLifecycle.swift        lazy load, keep warm N minutes, unload
  WhisperSpeechModel.swift    whisper.cpp wrapper (decoding params live here)
  WhisperModel.swift          model catalog: URLs, sizes, SHA-256
  ModelDownloader.swift       download + size/SHA-256 verification
  Audio.swift                 downmix, resample to 16 kHz, silence check
  TranscriptCleaner.swift     strips [BLANK_AUDIO]-style tags and whitespace
  Settings.swift              AppSettings + persistence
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
| Default model | **large-v3-turbo** (to be confirmed with `wt-bench` on the M2) | Per the design doc. Smaller alternatives: Turbo q5_0 (574 MB), medium, small, base. |
| Decoding | Beam search, 5 beams (whisper.cpp CLI default), language fixed by setting | Turbo's decoder is small, so beams are cheap. Compare with `wt-bench --greedy`. |
| Model hosting | Hugging Face `ggerganov/whisper.cpp`, verified by size + SHA-256 | To use a company mirror, change `WhisperModel.baseDownloadURL`. |
| Launch at login | Off by default, toggle in Settings (`SMAppService`) | |
| Self-update | None for v1 | Internal tool. Share new zips. |
| Bundle ID | `io.github.iamduarte.whispertool` | Change in `App/Info.plist` (and the `tccutil` line above). |
| Idle footprint | Mic engine created per recording; model unloaded after 5 idle min (configurable); permission polling only while Settings is open | Anti-goal: heavier than Superwhisper at idle. |
