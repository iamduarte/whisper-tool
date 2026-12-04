# Whisper Tool — Design Doc

Date: 2026-12-04

## Intent and why

A native macOS menu-bar dictation tool: push a hotkey, speak, get text
pasted into whatever app is focused. Built as a leaner, fully-local
alternative to Superwhisper.

This came out of auditing the installed Superwhisper app
(`com.superduper.superwhisper`, v3.5.2): despite shipping local
whisper.cpp/WhisperKit models, its default behavior uploads audio to
`api.superwhisper.com` for a hosted model, and it idles at roughly
9–12% CPU / 150–180MB RAM in the background on the author's M2/16GB
Mac just from hotkey/accessibility/agent-hook polling. The goal here
is a tool that is both **lighter at idle** and **works with no network
at all**, because offline capability — not privacy — is the actual
motivation.

Secondary goal: once working, share it with the rest of the company as
an internal tool, distributed without any paid Apple Developer account.

## Goals

- Global hotkey, push-to-talk (or toggle) dictation that inserts text
  into whatever macOS app currently has focus, from anywhere in the OS.
- Fully local speech recognition — no network call is ever required for
  core dictation to work.
- Strong multilingual support: **English** (primary), plus
  **Portuguese, Ukrainian, and German** at minimum, with general
  Whisper multilingual capability beyond that.
- Noticeably lighter than Superwhisper at idle: near-zero CPU, modest
  RAM, when the app is sitting in the menu bar and not actively
  transcribing.
- Feels snappy: a typical short dictation should transcribe in a
  handful of seconds at most on Apple Silicon.
- Distributable to colleagues as a simple "drag to Applications" `.app`,
  with no Xcode, no paid Apple Developer ID, and minimal first-run
  friction.

## Non-goals (for this version)

- No second-pass LLM rewrite/cleanup of the transcript (considered and
  explicitly dropped during design — literal Whisper output, including
  its own built-in punctuation, is the target quality bar for v1).
- No cloud ASR fallback or any cloud integration of any kind.
- No meeting/calendar auto-detection, no per-frontmost-app formatting
  table, no speaker diarization, no system-audio "muffle"/ducking, no
  coding-agent (Claude Code/Codex/etc.) hook integration — all real
  Superwhisper features, consciously not being replicated here.
- No Windows or Linux build in this version (see Future direction).
- No dictation history/log database (Superwhisper keeps a SQLite
  history; not required for v1 — see "Left to the builder").

## Anti-goals

These would make this a failure even if it technically runs:

- Ending up heavier or slower at idle than Superwhisper. That defeats
  the entire reason for building it.
- Requiring internet connectivity for core dictation.
- Being hard enough to install that colleagues give up before trying
  it (this is why the distribution/signing workaround matters as much
  as the core feature).

## Constraints

- The author does not write Swift; the builder (Claude, across
  sessions) writes all the code. Code should be clean and
  well-organized since a different agent session will pick this up
  next for refinement and implementation.
- No Apple Developer ID exists today — distribution must work without
  one (see Distribution).
- Primary/target hardware: Apple Silicon (author's machine is an M2,
  16GB RAM). Apple Silicon is the real target; Intel Mac support for
  colleagues is an open question — see "Open question" below.
- macOS only, by design, for this version (see Approaches).
- Minimum macOS version: **14.0 (Sonoma) or later.** Chosen to match
  Superwhisper's own `LSMinimumSystemVersion` floor — anyone in the
  company already able to run Superwhisper already clears this bar.
  This also keeps `SMAppService` (modern login-item API) available if
  auto-launch-at-login is added later, and removes any OS-version
  constraint on choosing WhisperKit over whisper.cpp.

## Open question (blocking — needs an answer before implementation)

**Does the company have any colleagues on Intel Macs who'd need this
to work, or is everyone on Apple Silicon?** This decides whether the
build needs to be a universal binary with a genuinely tested CPU/
Accelerate fallback path (not just whisper.cpp's theoretical
non-Metal support), or can target Apple Silicon only — which is
simpler and faster to build. Getting this wrong risks the stated
anti-goal: colleagues for whom the app doesn't run at all on day one.

## Approaches considered

1. **Electron + Node**, calling a bundled whisper.cpp binary as a
   subprocess, global hotkey via Electron's built-in API, clipboard +
   simulated paste for insertion. Fully within the author's existing
   JS/web skillset. Rejected: Electron ships a full Chromium + Node
   runtime for what should be a lightweight background utility — idle
   RAM alone is typically worse than Superwhisper's measured baseline,
   directly undermining the main goal.

2. **Tauri (Rust) + web UI**, with `whisper-rs` (Rust bindings to the
   same whisper.cpp/Metal engine) for ASR, Rust glue for hotkey/tray/
   paste. Gets close to native weight while keeping the UI in
   React/HTML/CSS. This is also the one real path to Windows/Linux
   later, since Tauri and `whisper-rs` both run cross-platform. Not
   chosen for v1 because the team is Mac-only today — explicitly kept
   as the documented migration path (see Future direction) rather than
   discarded.

3. **Native Swift/SwiftUI/AppKit** + whisper.cpp, the same engine
   family Superwhisper itself bundles. Smallest footprint, deepest
   macOS integration (proper menu-bar item, Accessibility-based paste,
   Metal GPU acceleration), but macOS-only with no path to other OSes
   without a separate rewrite. **Chosen** — since Claude is doing the
   implementation, the author's unfamiliarity with Swift is not a
   blocking factor, and the team is Mac-only right now.

## Chosen architecture

- **Language/UI**: Swift. SwiftUI for the settings window and the
  minimal "recording in progress" HUD; AppKit (`NSStatusItem`) for the
  menu-bar presence, since SwiftUI doesn't cleanly own that on macOS.
  No Dock icon — menu-bar-only app, to stay unobtrusive.

- **ASR engine**: whisper.cpp built with its Metal backend, linked into
  the app (vendored source or a Swift Package wrapping its C API).
  WhisperKit (Argmax's Core ML/Swift package, also used by
  Superwhisper) is a credible alternative worth evaluating for
  speed/quality — left to the builder to pick or swap (see "Left to
  the builder"); whisper.cpp is the safer, more-documented default to
  start from.

- **Model**: a **multilingual** Whisper model — never the `.en`-only
  variants, since English-only models can't do Portuguese/Ukrainian/
  German at all. Default to `large-v3-turbo`: multilingual, and fast
  enough on Apple Silicon GPU (ballpark a few seconds for a typical
  dictation) to still feel snappy. Offer `small`/`medium` as
  lighter/faster alternatives in settings for anyone who prioritizes
  speed over the better non-English accuracy of the larger model.

- **Model distribution**: do not bundle multi-gigabyte model files
  inside the `.app`. Download the chosen `ggml-*.bin` on first launch
  (from a public mirror — see "Left to the builder" for exactly where,
  given there's no company CDN like Superwhisper's), with a simple
  first-run progress UI.

- **Resource lifecycle**: load the model lazily on first dictation,
  keep it warm in memory for a configurable idle window (e.g. a few
  minutes) for instant repeat use, then unload it if the app goes
  untouched — balances "instant on repeat use" against "truly idle
  means truly near-zero RAM/CPU" when left alone.

- **Hotkey**: global, system-wide push-to-talk (hold to record,
  release to transcribe), captured via a global event tap
  (`NSEvent` global monitor or Carbon `RegisterEventHotKey`),
  user-configurable in settings.

- **Audio capture**: `AVAudioEngine` tapping the default input device,
  buffering raw PCM while recording, handed to whisper.cpp on release.

- **Text insertion**: recognized text goes onto a dedicated pasteboard
  item, then a simulated Cmd+V (`CGEvent`) inserts it into whatever has
  focus — the same mechanism Superwhisper uses. Requires the user to
  grant the Accessibility permission once, same as Superwhisper does.

- **Settings persistence**: `UserDefaults` or a simple local JSON file
  — no database needed for v1, since there's no history feature yet.

- **Language selection**: manual, not per-recording auto-detection.
  A global "primary language" setting, quick-switchable from the menu
  bar, rather than relying on Whisper's built-in language auto-detect —
  auto-detect is known to be unreliable on short clips, which is
  exactly this tool's typical push-to-talk use case. Auto-detect can
  be revisited later as an optional mode once the core experience
  works.

## Quality validation (multilingual)

No automated test suite for transcription quality in v1 — acceptance
is informal: the author validates English and Portuguese output
directly; German and Ukrainian are spot-checked by native-speaking
colleagues before any wider rollout. This is a process note for
whoever drives the rollout, not a build blocker.

## Distribution (no Apple Developer ID)

- Build a Release `.app`, ad-hoc sign it (`codesign --sign -`) so it
  runs without entitlement errors, zip it for handing out.
- Document, for every colleague's first launch: Gatekeeper will say
  "unidentified developer" — right-click → Open gets past this (or
  `xattr -cr` the unzipped `.app`). One-time, per person, per machine.
- Note for later, not required now: a $99/year Apple Developer ID
  would allow real notarization and remove that friction entirely —
  worth it if/when the company wants a polished rollout.

## Future direction (explicitly deferred, not built now)

- **Cross-platform**: Tauri + Rust + `whisper-rs`, if Windows/Linux
  interest actually shows up. Architecture is already scouted above
  (approach 2) so a future rebuild isn't starting from zero.
- **Optional local LLM cleanup pass**: considered and dropped for this
  version (added latency/RAM for a quality gain that wasn't the
  priority). If revisited, the transcript + minimal context (frontmost
  app, etc.) should be kept available as separate pipeline stages so
  this can bolt on later without a rewrite.
- **Code signing/notarization**, once/if a Developer ID exists.

## What's left to the builder

Intentionally not pinned down here — for the next session's grilling
pass and/or implementation to decide:

- Exact default hotkey combination, and whether push-to-talk vs.
  toggle-to-record is the default interaction.
- Visual design/layout of the settings window and recording HUD.
- Final call between whisper.cpp and WhisperKit as the concrete ASR
  binding — both are valid; pick based on whichever gives a smoother
  build, or prototype both briefly.
- Confirm `large-v3-turbo` as the real default once actually benchmarked
  on the author's M2 — the ballpark figures in this doc are estimates,
  not measurements.
- Where the model file(s) get hosted for download (a public mirror
  like Hugging Face directly, vs. a copy the company controls).
- Whether the app should auto-launch at login, and whether it needs
  any self-update mechanism at all for an internal tool (Superwhisper
  uses Sparkle; this may not need an equivalent for v1).
- Repo/package naming, bundle identifier, and app icon/branding.
