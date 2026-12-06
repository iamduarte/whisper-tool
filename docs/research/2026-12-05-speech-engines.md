# Research: local speech engines for Whisper Tool (Parakeet v3 / FluidAudio, WhisperKit, Superwhisper, whisper.cpp)

Date: 2026-12-05
Question: should Whisper Tool (Swift/SPM menu-bar push-to-talk app, Apple Silicon, macOS 14+, EN/PT/UK/DE, currently whisper.cpp v1.9.6 + Metal + `large-v3-turbo` f16, beam 5) switch to or add another engine?

Conventions: every factual claim links to its source. **Vendor benchmark** marks numbers measured by the party that sells or ships the thing. **Inference** marks my own reasoning. **Unverified** means I looked and found no primary source.

---

## TL;DR

- **Parakeet TDT 0.6B v3 covers all four of our languages** (en, pt, uk, de among 25 European languages), adds punctuation and capitalization, and is roughly an order of magnitude faster than Whisper on Apple Silicon. Superwhisper's benchmark on an M4 gives a median response of **0.07 s for Parakeet v3 vs 1.23 s for whisper.cpp large-v3-turbo**. That is a vendor benchmark on English data ([Superwhisper Parakeet v3](https://superwhisper.com/benchmarks/parakeet-v3), [Superwhisper turbo](https://superwhisper.com/benchmarks/whisper-large-v3-turbo)). The model is about 480 MB on disk vs our 1.6 GB ([FluidAudio Benchmarks](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md)).
- **On clean read speech, Parakeet v3 is slightly less accurate than Whisper large-v3 in all four of our languages.** NVIDIA's own paper reports FLEURS WER for Whisper large-v3 vs Parakeet v3 as en 4.25/4.85, de 4.30/5.04, pt 3.65/4.76, uk 6.51/6.79. On CoVoST2, Parakeet wins for en, de and uk ([arXiv 2509.14128, Tables 11–13](https://arxiv.org/html/2509.14128v2)). These comparisons use large-v3, not the turbo model we ship. OpenAI says turbo performs "similar to large-v2", so it is a little worse than large-v3 ([openai/whisper#2363](https://github.com/openai/whisper/discussions/2363)).
- **Parakeet v3 cannot be told which language to use.** It identifies the language implicitly and has no language-conditioning token. FluidAudio's `language:` hint only restricts the alphabet (Latin vs Cyrillic), so it cannot stop English words appearing in Portuguese or German speech. Nor can it tell Ukrainian from Russian, since both are Cyrillic ([FluidAudio TokenLanguageFilter.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/TokenLanguageFilter.md)). That makes the "restrict auto-detect to our four languages" idea impossible with Parakeet. With Whisper it is easy, because `whisper_lang_auto_detect` returns probabilities for every language.
- **FluidAudio is the practical way to run Parakeet in Swift.** It is Apache-2.0, a pure SPM package with no package dependencies (one prebuilt binary target), supports macOS 14+, runs on the ANE, and is very active (v0.18.5 released 2026-11-29). The model weights are CC-BY-4.0, which requires attribution. Argmax's Parakeet build is **Pro-SDK only** (paid).
- **WhisperKit (open source) gives us little over what we have.** It runs the same turbo model on the ANE, and has a compressed 626 MB variant. But its open-source decode path is **greedy only**: a beam-search sampler class exists but is never used. Its first-load Core ML "specialization" for turbo has user reports of **19 s to 560 s** on M2/M4-class Macs, and the cache is evicted after every macOS update ([WhisperKit `Configurations.swift`](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Configurations.swift), [issue #309](https://github.com/argmaxinc/argmax-oss-swift/issues/309)). I found no primary head-to-head between WhisperKit and whisper.cpp on large-v3-turbo.
- **Superwhisper** runs local Whisper through whisper.cpp and local Parakeet through Argmax's SDK on the Neural Engine (ParakeetKit). It runs Cohere Transcribe through MLX and optional local LLM cleanup through llama.cpp. It also offers many cloud models. It has a **"Voice model active duration"** setting (10 s to 1 h) for how long the model stays in memory, the same idea as our keep-warm window ([Superwhisper docs](https://superwhisper.com/docs/models/voice), [performance tips](https://superwhisper.com/docs/common-issues/performance-tips)).
- **Recommendation:** keep whisper.cpp + turbo as the default engine. It has the best accuracy on our languages, a forceable language, and no Core ML compile cliff. Prototype **Parakeet v3, and its post-trained variant "Ultra", via FluidAudio** as an opt-in "Fast" engine behind the existing engine seam. Decide only after measuring our own EN/PT/UK/DE dictation clips on the M2 (benchmark plan below). Do not adopt open-source WhisperKit.

---

## Comparison table

| | **Current: whisper.cpp v1.9.6 + Metal, large-v3-turbo f16, beam 5** | **WhisperKit (Argmax OSS), large-v3-turbo Core ML** | **Parakeet TDT 0.6B v3 via FluidAudio (Core ML/ANE)** |
|---|---|---|---|
| Languages incl. PT/UK/DE | ~100 Whisper languages; all four included ([openai/whisper#2363](https://github.com/openai/whisper/discussions/2363)) | Same model, same ~100 languages | 25 European languages; **en, pt, uk, de all included** ([model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)) |
| Auto language ID | Yes. `whisper_lang_auto_detect` returns probabilities for all languages, so restricting to EN/PT/UK/DE is trivial (vendored `whisper.h`). Language can be forced. | Yes: `detectLanguage` returns the top language and its log-prob only; language can be forced via `DecodingOptions.language` ([source](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/WhisperKit.swift)) | Implicit only. No language token, so it **cannot be forced or restricted**. The hint filters the alphabet (Latin/Cyrillic) only, and the result has no detected-language field ([TokenLanguageFilter.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/TokenLanguageFilter.md)) |
| Accuracy (FLEURS WER, en/de/pt/uk) | large-v3: 4.25 / 4.30 / 3.65 / 6.51 (NVIDIA paper). Turbo is a bit worse, "similar to large-v2" (OpenAI). | Same weights as ours. The compressed 626 MB variant adds +0.03 to +0.9 WER on English sets ([WhisperKit paper](https://arxiv.org/html/2507.10860v1)). Greedy decoding only. | v3: 4.85 / 5.04 / 4.76 / 6.79 ([paper](https://arxiv.org/html/2509.14128v2)). The post-trained "Ultra" variant reports 3.55 / 3.61 / 3.96 / 4.75 against moondream's own v3 baseline of 4.25 / 4.13 / 4.65 / 5.94 ([moondream](https://huggingface.co/moondream/parakeet-ultra)) |
| Speed on M-series | Superwhisper's whisper.cpp turbo: 1.23 s median response on M4, 0.34 s on M4 Max (8–15 s clips; vendor) | No primary M-series latency for turbo vs whisper.cpp found (**unverified**). The paper reports a 612 ms encoder on the M3 Max ANE ([paper](https://arxiv.org/html/2507.10860v1)) | ~110–220× real time on M4 Pro, M5 Pro (vendor). Superwhisper: 0.07 s median response on M4 (vendor, Argmax build) |
| Size on disk / memory | 1.6 GB on disk. RAM not measured for turbo; whisper.cpp README lists ~3.9 GB for large (non-turbo) ([README](https://github.com/ggml-org/whisper.cpp#memory-usage)) | 1.64 GB (turbo) or 627 MB (626MB variant) (HF API). The paper targets <2 GB peak. | ~480 MB download (v3), ~630 MB (Ultra). **RAM not published (unverified).** |
| Cold start | ggml file load + Metal init. No device-specific compile. Our number: measure with `wt-bench`. | Core ML specialization on first load: user reports of 19 s (M2, macOS 14.6.1), 440 s (M4 Pro) and 560 s (M2 Pro) on macOS 15.3.1; later loads take 3–5 s. The cache is evicted after OS updates ([#309](https://github.com/argmaxinc/argmax-oss-swift/issues/309)). | Core ML compile on first use, then cached ([README](https://github.com/FluidInference/FluidAudio)). The encoder cold load is 3.4 s on iPhone 16 Pro Max and 162 ms warm. **Mac number unverified.** |
| Punctuation / caps | Yes (Whisper native) | Yes | Yes ([model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)). Superwhisper notes it "can struggle with punctuation" ([docs](https://superwhisper.com/docs/models/voice)) |
| Integration effort (SPM, no Xcode) | Done (vendored C, static libs) | Low to medium. SPM package `argmax-oss-swift`, tools 5.10, only `swift-argument-parser` by default. We would add a model download/compile UX. | Medium. SPM package with no package dependencies, but tools 6.0 and a 49 MB prebuilt `NemoTextProcessing.xcframework` binary target ([Package.swift](https://github.com/FluidInference/FluidAudio/blob/main/Package.swift), [PostProcessing.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/PostProcessing.md)). We would need a second engine behind our seam and a second model catalog. |
| License | whisper.cpp MIT ([repo](https://github.com/ggml-org/whisper.cpp)); Whisper weights MIT ([openai/whisper](https://github.com/openai/whisper)) | MIT (SDK and Core ML models) ([repo](https://github.com/argmaxinc/argmax-oss-swift), [HF](https://huggingface.co/argmaxinc/whisperkit-coreml)) | FluidAudio Apache-2.0; weights CC-BY-4.0 (attribution required) ([HF](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)) |
| Maturity | v1.9.6 released 2026-11-23 | v1.1.1 released 2026-10-08; 6.5k stars; 157 open issues; last push 2026-10-27 | v0.18.5 released 2026-11-29; 3.4k stars; 19 open issues; very active (GitHub API, 2026-12-05) |
| Min macOS | Ours: 14 | README: macOS 14 (Package.swift declares 13) | Package.swift: macOS 14; some other models need 15 |

---

## 1. NVIDIA Parakeet TDT 0.6B v3

### Model facts (primary: NVIDIA)

- **What it is.** A 600M-parameter FastConformer encoder with a TDT (token-and-duration transducer) decoder. Released 2025-08-14. Licensed CC-BY-4.0, "ready for commercial/non-commercial use" ([nvidia/parakeet-tdt-0.6b-v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)). Paper: *Canary-1B-v2 & Parakeet-TDT-0.6B-v3*, submitted 2025-09-17 ([arXiv 2509.14128](https://arxiv.org/abs/2509.14128)).
- **Languages (25).** bg, hr, cs, da, nl, **en**, et, fi, fr, **de**, el, hu, it, lv, lt, mt, pl, **pt**, ro, sk, sl, es, sv, ru, **uk** ([model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)). The card notes that its Portuguese training data is European Portuguese, while most benchmarks use Brazilian Portuguese. Superwhisper's docs say the model "covers 24" languages ([docs](https://superwhisper.com/docs/models/voice)). FluidAudio's FLEURS table also has 24 rows, and Portuguese is the one missing ([Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md)). Why the count is 24 rather than 25 is **unverified**. NVIDIA's own tables do include pt.
- **Language identification.** The card says the model "automatically detects the language of the audio and transcribes it without requiring additional prompting". It does not describe a mechanism ([model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)).
  - FluidAudio, which has read the decoder in depth, says that "Parakeet v3 has no language-conditioning token, so a hint cannot stop it from emitting English words inside Spanish (or Italian, German, …) speech". Its `language:` parameter "constrains the script, not the language" ([TokenLanguageFilter.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/TokenLanguageFilter.md), [issue #1063](https://github.com/FluidInference/FluidAudio/issues/1063)).
  - On 508 FLEURS Spanish clips, 6 contained English function words. In 2 of them v3 "rendered most of the sentence in English" (same doc).
  - The filter exists because v3 emitted Cyrillic tokens while transcribing Polish ([#512](https://github.com/FluidInference/FluidAudio/issues/512)).
  - `ASRResult` has no detected-language field ([AsrTypes.swift](https://github.com/FluidInference/FluidAudio/blob/main/Sources/FluidAudio/ASR/Parakeet/AsrTypes.swift)).
  - **Inference:** for us this means:
    1. We cannot restrict detection to EN/PT/UK/DE.
    2. Ukrainian audio could come out with Russian spellings, and the script filter cannot catch it (**unverified how often**).
    3. Short, ambiguous utterances risk being transcribed in the wrong language. That is exactly the push-to-talk case.
- **Punctuation and capitalization.** Included in the output ([model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)).
- **Maximum audio length.** Up to 24 minutes with full attention (on an A100 80 GB), or 3 hours with local attention ([model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3)). FluidAudio's Core ML export uses a 15 s encoder window and stitches longer audio with silence-aligned windows ([ParakeetUltra.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/ParakeetUltra.md)). Our 2–30 s clips are therefore 1–2 windows.
- **Streaming.** The TDT v3 model is offline (batch). FluidAudio wraps it in a `SlidingWindowAsrManager`, and offers separate English-only streaming models (Parakeet EOU, Nemotron streaming). It also has a "Nemotron Speech Streaming Multilingual 0.6B" (en/es/fr/it/pt/de/zh/ja, no uk) ([README](https://github.com/FluidInference/FluidAudio), [Models.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Models.md)).

### Accuracy (WER, %, lower is better)

From NVIDIA's paper, Appendix B ([Tables 11–13, arXiv 2509.14128v2](https://arxiv.org/html/2509.14128v2)). The WERs exclude punctuation and capitalization (model card note).

| Benchmark | Model | en | de | pt | uk |
|---|---|---|---|---|---|
| FLEURS | Whisper large-v3 | **4.25** | **4.30** | **3.65** | **6.51** |
| FLEURS | Parakeet-TDT-0.6B-v3 | 4.85 | 5.04 | 4.76 | 6.79 |
| FLEURS | Canary-1B-v2 | 4.50 | 4.40 | 4.39 | 10.50 |
| MLS | Whisper large-v3 | – | – | **5.96** | – |
| MLS | Parakeet v3 | – | – | 7.50 | – |
| CoVoST2 | Whisper large-v3 | 8.52 | 5.94 | **3.72** | 12.52 |
| CoVoST2 | Parakeet v3 | **6.80** | **4.84** | 3.96 | **5.10** |

- **Averages.** The paper puts Parakeet v3 at a 9.7 average over 24 languages, against 9.9 for Whisper large-v3. On the "common-6" set (en, fr, de, it, pt, es) the averages are 5.3 vs 5.8. On the English Open ASR Leaderboard they are 6.32 vs 7.44 ([paper §6](https://arxiv.org/html/2509.14128v2)). These are NVIDIA's own evaluations.
- **Reading for our languages (inference).** Whisper large-v3 wins on FLEURS (read speech) for all four languages. Parakeet wins on CoVoST2 (crowd-sourced Common Voice read speech, noisier) for en, de and uk, by a large margin for uk (5.10 vs 12.52). Our model is turbo, not large-v3. OpenAI describes turbo as similar to large-v2, with "larger degradation on some languages like Thai and Cantonese" ([openai/whisper#2363](https://github.com/openai/whisper/discussions/2363)). No primary per-language FLEURS numbers for turbo were found (**unverified**).
- **FluidAudio's own Core ML re-run** (M4 Pro, FLEURS, 350 clips per language; vendor) gives en 5.4, de 5.9, uk 7.2. Portuguese is not in the table ([Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md)). This is about 0.5 points worse than NVIDIA's numbers. The cause could be the quantized 6-bit encoder or a different text normalization (**inference**).
- **Parakeet "Ultra"** is moondream's post-training of v3, with the same architecture and CC-BY-4.0 license. moondream's FLEURS numbers are:

  | | en | de | pt | uk |
  |---|---|---|---|---|
  | v3 (moondream's baseline) | 4.25 | 4.13 | 4.65 | 5.94 |
  | Ultra | 3.55 | 3.61 | 3.96 | 4.75 |

  Source: [moondream/parakeet-ultra](https://huggingface.co/moondream/parakeet-ultra). moondream's v3 baseline differs from NVIDIA's, so the two sources' columns are not directly comparable. FluidAudio ships Ultra as `AsrModelVersion.ultra`, and calls it the "default choice for new integrations" at the same speed as v3. It reports a mean over 24 FLEURS languages of 11.67 for Ultra vs 14.81 for v3 ([ParakeetUltra.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/ParakeetUltra.md)). If its uk/pt gains hold up, Ultra would be roughly at Whisper large-v3's FLEURS level. That is **inference from different-source numbers. Benchmark it.**

### Running it on Apple Silicon

- **FluidAudio (FluidInference).** Swift SDK; Core ML models "optimized for running inference on the ANE" ([README](https://github.com/FluidInference/FluidAudio)).
  - **License and package.** Apache-2.0. SPM: `.package(url: "https://github.com/FluidInference/FluidAudio.git", from: …)`, product `FluidAudio`. `Package.swift` uses swift-tools 6.0, declares macOS 14 / iOS 17, has **no package dependencies**, and has a prebuilt `NemoTextProcessing.xcframework` binary target (~49 MB download) ([Package.swift](https://github.com/FluidInference/FluidAudio/blob/main/Package.swift), [PostProcessing.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/PostProcessing.md)).
  - **Model downloads.** Models download from Hugging Face on first use. The registry URL can be overridden, and there is an offline mode ([README](https://github.com/FluidInference/FluidAudio)).
  - **Repository activity.** Created 2025-06-21; v0.18.5 released 2026-11-29; ~3.4k stars; 19 open issues. Apps listed as using it include VoiceInk, Spokenly and Hex (GitHub API, [README](https://github.com/FluidInference/FluidAudio)).
- **Speed.** All numbers in this list are vendor-measured:
  - "~190x on M4 Pro" (README).
  - FLEURS run on M4 Pro: average RTFx 209.8.
  - LibriSpeech test-clean on M4 Pro: RTFx 155.6.
  - M5 Pro ANE: RTFx 149–152 ([Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md)).
  - The HF Core ML card says "~110× on M4 Pro", and "1 min audio ≈ 0.5 s" ([HF card](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml)).
  - Encoder latency for one 15 s window: 23.5 ms on the ANE, 17.8 ms on the GPU, 85.4 ms CPU-only. The GPU encoder is opt-in and about 8% faster end-to-end with no WER change ([EncoderComputePlacement.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/EncoderComputePlacement.md)).
  - **No M2 numbers for TDT v3 were published.** M2 figures exist only for other models, e.g. TDT-CTC-110M at 96.5× ([Models.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Models.md)).
  - **Inference:** even at 10× slower than M4 Pro, a 30 s clip would finish in well under a second on an M2.
- **Size.** The v3 encoder is 445 MB (6-bit palettized), plus decoder and joint networks of about 25 + 13 MB. FluidAudio quotes a ~480 MB download for v3 and ~630 MB for Ultra ([HF file list](https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/tree/main), [Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md)).
- **Memory.** Not published for Parakeet TDT (**unverified**). For comparison, FluidAudio measured a separate model, Cohere Transcribe on the ANE, at a process footprint under 100 MB. ANE-resident weights are not counted in the app's footprint the way GPU/CPU weights are ([Cohere.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/Cohere.md)). It is an **inference** that Parakeet behaves similarly.
- **Cold load / compile.** "Models compile/cache on first use" ([README](https://github.com/FluidInference/FluidAudio)). Published cold-vs-warm load times exist only for iPhones: on iPhone 16 Pro Max the encoder takes 3361 ms cold and 162 ms warm ([Benchmarks.md](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md)). **The Mac first-compile time is unverified.**
  - **Inference:** FluidAudio says some other models (Phonon-2, Redux, Nemotron, Cohere) take about a minute to several minutes to compile for the ANE. Parakeet v3 shows no such warning and has the iPhone number above, so its compile is probably seconds, not minutes. Core ML's specialization cache is evicted on OS updates (Argmax's note below applies to any Core ML model).
- **Other Mac ports.**
  - `parakeet-mlx` is a Python/MLX implementation (Apache-2.0, ~1k stars) that defaults to `mlx-community/parakeet-tdt-0.6b-v3`. It is not usable from Swift without embedding Python ([repo](https://github.com/senstella/parakeet-mlx)).
  - Argmax's Parakeet ("ParakeetKit Pro") is "only compatible with Argmax Pro SDK" ([HF](https://huggingface.co/argmaxinc/parakeetkit-pro)). Argmax says v3 is supported in real-time mode and quotes Parakeet v2 as "more than an order of magnitude faster" than Whisper large-v3/turbo on its SDK (vendor; [Argmax blog](https://www.argmaxinc.com/blog/nvidia-frontier-speech-models-on-argmax-sdk)).
- **Known rough edges.**
  - Custom vocabulary is English-only and misbehaves on Cyrillic ([#1193](https://github.com/FluidInference/FluidAudio/issues/1193)).
  - Superwhisper, which ships Parakeet, says it "can struggle with punctuation and occasionally hallucinate on single-word recordings" ([docs](https://superwhisper.com/docs/models/voice)).
  - Cohere Transcribe, also in FluidAudio, does **not** support Ukrainian (14 languages), so it is not an option for us ([CohereAsrConfig.swift](https://github.com/FluidInference/FluidAudio/blob/main/Sources/FluidAudio/ASR/Cohere/CohereAsrConfig.swift)).

---

## 2. WhisperKit (Argmax)

- **Repository and license.** The repo was renamed: `argmaxinc/WhisperKit` now redirects to **`argmaxinc/argmax-oss-swift`**, which ships WhisperKit, TTSKit and SpeakerKit as products of one package (GitHub API; [README](https://github.com/argmaxinc/argmax-oss-swift)). MIT license.
  - SPM: `.package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", from: …)`, product `WhisperKit`.
  - The README says macOS 14+ / Xcode 16+, while `Package.swift` declares macOS 13. Tools version 5.10. The only default dependency is swift-argument-parser; Vapor is opt-in for the local server ([Package.swift](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Package.swift)).
  - Latest release v1.1.1 (2026-10-08). v1.0.0 came out 2026-05-01. ~6.5k stars, 157 open issues (GitHub API).
- **Models.** The README recommends two variants (both MIT, [HF](https://huggingface.co/argmaxinc/whisperkit-coreml)):
  - `large-v3-v20240930_626MB`, "Large v3 Turbo (compressed)", recommended for maximum multilingual accuracy. 627 MB on disk.
  - `large-v3-v20240930_turbo`, recommended on macOS for speed and accuracy. 1.64 GB on disk.
  - Also: base, small and tiny ([README](https://github.com/argmaxinc/argmax-oss-swift)).
- **Compression cost.** The compression method (OD-MBP) shrinks turbo from 1.6 GB to 0.6 GB. On English benchmarks the WER change is LibriSpeech +0.03, earnings22 +0.80 and CommonVoice17-en +0.90 ([WhisperKit paper, arXiv 2507.10860](https://arxiv.org/html/2507.10860v1)). **No PT/UK/DE numbers were found for the compressed model (unverified).**
- **ANE vs GPU.** Defaults are mel spectrogram on `.cpuAndGPU`, audio encoder on `.cpuAndNeuralEngine` (macOS 14+), and text decoder on `.cpuAndNeuralEngine`; all are configurable ([Models.swift](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Models.swift)).
- **Decoding.** The open-source transcription path always uses `GreedyTokenSampler`, with temperature fallback. A `BeamSearchTokenSampler` class exists but is never instantiated ([TranscribeTask.swift](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/TranscribeTask.swift), [TokenSampler.swift](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Text/TokenSampler.swift)). **Inference:** moving to WhisperKit would mean giving up our beam-5 decoding.
- **Language detection.** `detectLanguage(audioArray:)` returns `(language, langProbs)`, built from the first 30 s. In the current code `langProbs` holds only the sampled (top) language's log-prob ([WhisperKit.swift](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/WhisperKit.swift), [TextDecoder.swift](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/TextDecoder.swift)). Restricting detection to four languages would need a custom logits filter (**inference**).
- **Specialization / first load.** Argmax's own code comment explains it: Core ML "specializes" models for the chip on first load. The cache "is maintained by Apple and is evicted after every OS update and if the models are not used for extended periods". The optional `prewarm` lowers peak memory at the cost of about 2× load time when the cache is already warm ([Configurations.swift](https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Configurations.swift)). Reported times for turbo:
  - 440 s on M4 Pro and 560 s on M2 Pro (macOS 15.3.1); ~19 s on M2 (macOS 14.6.1); "subsequent loads are quick, only 3-5 seconds" ([issue #309](https://github.com/argmaxinc/argmax-oss-swift/issues/309), user report).
  - On M6, 20+ minutes plus tens of GB of swap, an Apple ANE compiler bug. On M4 the same encoder loaded in 80 s using 1.3 GB. Argmax co-founder Atila Orhon advised using `openai_whisper-large-v3-v20240930`, "the exact same model with a single optimization disabled for faster specialization/load time" ([issue #560](https://github.com/argmaxinc/argmax-oss-swift/issues/560)).
- **Published speed and accuracy.** All numbers in this list are vendor-measured.
  - Paper ([arXiv 2507.10860](https://arxiv.org/html/2507.10860v1)): turbo audio encoder on the M3 Max ANE takes 612 ms; the text decoder forward pass takes 4.6 ms with stateful models; streaming hypothesis latency is 0.46 s at 2.2% WER (an English streaming benchmark against cloud APIs). The paper targets a peak memory below 2 GB and does not compare with whisper.cpp.
  - Older Argmax eval table (~2024, English only): LibriSpeech WER 2.44 for WhisperKit large-v3_turbo vs 2.35 for whisper.cpp large-v3 ([HF README rev 49ff53d](https://huggingface.co/argmaxinc/whisperkit-coreml/blob/49ff53dfe561f4556c6279bfa23ac39d01e2e833/README.md)).
  - The live benchmark Space did not render for me ([Space](https://huggingface.co/spaces/argmaxinc/whisperkit-benchmarks)).
  - **No primary like-for-like M-series latency comparison of WhisperKit vs whisper.cpp on turbo was found (unverified).**
- **Open source vs Pro.**
  - Argmax's comparison: Pro file transcription is "~9x faster"; Pro adds custom vocabulary and real-time transcription. Language detection is in both ([Argmax docs](https://app.argmaxinc.com/docs/wiki/open-source-vs-pro-sdk)).
  - Parakeet models are Pro-only ([HF](https://huggingface.co/argmaxinc/parakeetkit-pro)).
  - Pricing page: Basic is free (MIT). Pro is $1.00 per device per month (the page also shows $1.33), with a 1,000-license minimum, a 14-day trial, and a required online license check every 30 days ([pricing](https://www.argmaxinc.com/pricing)).
  - **Inference:** the online check every 30 days conflicts with our "no network ever required" goal, and the 1,000-license minimum is far above our internal headcount.

---

## 3. Superwhisper (commercial macOS app)

All claims in this section are from Superwhisper's own docs, changelog and benchmark pages unless labeled.

- **Local voice models (macOS)** ([Voice models docs](https://superwhisper.com/docs/models/voice)):
  - **Whisper** (tiny through large-v3, plus large-v3-turbo at 1.6 GB) runs "locally through whisper.cpp". All Whisper models have been free since v2.18.2 (2026-08-26).
  - **Nvidia Parakeet** (English, 476 MB) and **Parakeet Multilanguage** (v3, 494 MB, "24 languages") run "through Argmax's WhisperKit SDK" on macOS and through ONNX on Windows. The benchmark page specifies "Neural Engine via Argmax ParakeetKit" ([benchmark](https://superwhisper.com/benchmarks/parakeet-v3)). ParakeetKit is a Pro-SDK product, so **inference:** Superwhisper licenses Argmax's commercial SDK.
  - **Cohere Transcribe** (1.3 GB, 14 languages, no Ukrainian) runs "through MLX at 4-bit precision" on the GPU. Superwhisper calls it its most accurate local model (8.4% WER on its suite).
- **Cloud voice models.** S1-Voice (Superwhisper's own; 6.6% WER on its suite), Deepgram Nova 2/3/Medical, and ElevenLabs Scribe v2. Pro tier ([docs](https://superwhisper.com/docs/models/voice), [models](https://superwhisper.com/models)).
- **LLM post-processing ("Super Mode" etc.).**
  - Cloud: Claude, GPT-5 variants, Gemini, Grok, S1-Language, and Llama via Groq.
  - Local: through llama.cpp. Options include S1-mini, GPT-OSS 20B, Llama 3 8B, Mistral 7B and others ([models page](https://superwhisper.com/models), [changelog](https://superwhisper.com/changelog)).
  - Most language models run in the cloud even when the voice model is local ([docs llms-full](https://superwhisper.com/docs/llms-full.txt)).
- **Local and offline.** Local models work offline, and "Audio never leaves the device" ([models page](https://superwhisper.com/models)). Its "Our picks" list puts the cloud S1-Voice first ("the most accurate model we ship"), with Cohere Transcribe and Parakeet Multilanguage as the local picks ([docs](https://superwhisper.com/docs/get-started/choose-your-model)). That is consistent with our audit in the design doc, which found cloud upload as the default behavior.
- **Keeping the model loaded.**
  - The setting is **"Voice model active duration"** (Settings → Configuration → Advanced settings → Voice model), which "controls how long the voice model stays loaded in memory". The range is 10 s to 1 h ([advanced settings](https://superwhisper.com/docs/get-started/settings-advanced), [performance tips](https://superwhisper.com/docs/common-issues/performance-tips)).
  - Changelog history:
    - v1.28.0 (2024-03-01): "Unload local voice model after 1 minute of no use, time delay is configurable". The current default is **unverified**.
    - v1.45.14 (2025-04-29): "Offline voice models now load in background when recording starts".
    - v3.0.2 (2026-10-20): fixed unexpected unloads.
    - v3.4.0 (2026-11-19): "Significantly lower memory use… while local models are loaded" ([changelog](https://superwhisper.com/changelog)).
- **Secondary sources (feedback board, lower confidence).** Users have asked for an option to never unload, and report that S1-mini (the local LLM) does not unload with the timer ([feedback board](https://feedback.superwhisper.com/board/p/let-s1-mini-unload-when-superwhisper-is-idle)). There is also a feature request for MLX acceleration of Parakeet ([userjot](https://superwhisper.userjot.com/board/p/mlx-acceleration-for-local-parakeet-models)).
- **Their benchmark, useful as a same-harness comparison.** Driven through the shipping app; English datasets only; updated 2026-09-03 ([leaderboard](https://superwhisper.com/benchmarks)). Vendor numbers.

  | Model (Superwhisper runtime) | Chip | Macro WER (8 English sets) | Median response (8–15 s clips) | Speed |
  |---|---|---|---|---|
  | Whisper large-v3-turbo (whisper.cpp) | M4 | 10.9% | 1.23 s | 2.6–15× RT |
  | Whisper large-v3-turbo (whisper.cpp) | M4 Max | 11.1% (3 sets) | 0.34 s | — |
  | Parakeet v3 (Argmax ParakeetKit, ANE) | M4 | 10.7% | 0.07 s | 46–167× RT |
  | Parakeet v3 | M4 Max | 10.6% (3 sets) | 0.06 s | — |

  Sources: [turbo page](https://superwhisper.com/benchmarks/whisper-large-v3-turbo), [Parakeet v3 page](https://superwhisper.com/benchmarks/parakeet-v3). Superwhisper's whisper.cpp decode settings (beam vs greedy, flash attention) are not stated.

---

## 4. whisper.cpp + Metal anchor numbers

- **Official bench file** ([`scripts/bench-all-gg.txt`](https://github.com/ggml-org/whisper.cpp/blob/master/scripts/bench-all-gg.txt)). Columns are ms per 30 s encoder pass ("Enc."), ms per decoded token ("Dec."), ms per token in a 5-wide batch ("Bch5"), and prompt processing. FA means flash attention. Units are per-run ms as parsed by [`bench-all.sh`](https://github.com/ggml-org/whisper.cpp/blob/master/scripts/bench-all.sh).

  | Chip | large-v3-turbo Enc. (FA off / on) | Dec. | Bch5 |
  |---|---|---|---|
  | M2 Ultra | 222 / 149 ms | 1.49 / 1.29 | 0.45 / 0.34 |
  | M4 Max | 307 / 256 ms (older commit) | 1.82 / 1.61 | 0.49 / 0.38 |
  | M5 Max | 119 / 98 ms | 1.30 / 1.19 | 0.32 / 0.27 |

- **No plain M2 (10-core GPU) row exists in the official file.** **Inference:** expect several times the M2 Ultra encoder time, probably around 0.5–1 s per encode. Superwhisper's M4 (10-core GPU) median of 1.23 s on 8–15 s clips agrees in order of magnitude. Measure this with our own `wt-bench` (`swift run -c release wt-bench --model large-v3-turbo --language pt clip.wav`, with and without `--greedy`).
- **Core ML encoder option.** whisper.cpp can also run its encoder on the ANE via Core ML ("first run on a device may take a while"), or via ANEForge ([README](https://github.com/ggml-org/whisper.cpp#core-ml-support)). Either would bring the same Core ML compile and cache-eviction behavior described above.
- **Memory.** The whisper.cpp README lists only "large" at ~3.9 GB, not turbo ([README](https://github.com/ggml-org/whisper.cpp#memory-usage)). **Our turbo footprint: measure.**

---

## Cost / benefit for Whisper Tool

**Parakeet v3 / Ultra via FluidAudio**

Benefits:
- 10–20× lower latency. Inference from vendor numbers: sub-100 ms vs about 1 s on M-series for a typical clip.
- About ⅓ the disk, and the model runs on the ANE, which frees the GPU and is likely kinder to battery and heat.
- Native punctuation.
- Swift API, Apache-2.0 SDK.
- Ultra might match Whisper's accuracy on our languages (unverified).

Costs and risks:
1. **No forced or restricted language.** This conflicts with our manual language selection and with the "restrict auto-ID to 4 languages" idea. We would have to drop language selection for this engine, or keep it as a cosmetic script hint.
2. Measurably lower FLEURS accuracy than Whisper large-v3 for v3 in all four languages.
3. Wrong-language and English-leakage risk on short clips, and UK/RU confusion risk (frequency unverified).
4. A second engine, model catalog and download flow, a CC-BY attribution line, and Core ML first-compile behavior to handle (prewarm at launch, re-prewarm after macOS updates).
5. FluidAudio is pre-1.0 and moves fast.

**WhisperKit (open source)**

Benefits:
- Same model on the ANE; a smaller 626 MB option; Swift-native.

Costs:
- Loses beam search.
- First-load specialization of 19 s to 10 min, recurring after every OS update. This directly contradicts our "feels snappy" goal unless we prewarm.
- No demonstrated speed or accuracy win over our setup.
- Parakeet requires the paid Pro SDK, whose licensing model (1,000-device minimum, online check every 30 days) does not fit an internal tool.

Net: **not worth it.**

**Stay on whisper.cpp**

Best accuracy for PT/UK/DE among these options, a forceable and restrictable language, no compile cliff, and it already works. Its weak point is latency (about 1 s range) and 1.6 GB of RAM while warm. A cheap win to test first: `large-v3-turbo-q5_0` or q8_0. In the official bench these are about as fast as f16 on Metal, but they shrink the memory footprint.

## Suggested next step

Run a small, honest bake-off on the developer's M2 (macOS version noted) before writing any engine code.

1. **Corpus.** 20–30 real push-to-talk clips per language (EN, PT, UK, DE), 2–30 s, recorded with the app's own capture path at 16 kHz mono. Hand-correct reference transcripts. Include a few 1–3 word clips and a few code-switched clips (English terms in PT/DE/UK speech).
2. **Engines and configurations.**
   - whisper.cpp turbo f16, beam 5 vs `--greedy`; and turbo q5_0, via our `wt-bench`. Once with forced language, and once with auto-detect restricted to the 4 languages, which needs a small `wt-bench` flag using `whisper_lang_auto_detect` probabilities.
   - FluidAudio v3 and Ultra: `swift run -c release fluidaudiocli transcribe clip.wav --model-version v3|ultra` ([ParakeetUltra.md usage](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/ParakeetUltra.md)), plus `--encoder-compute-units gpu` once for asr-benchmark.
   - Optional sanity check: `whisperkit-cli transcribe --model large-v3-v20240930_626MB --audio-path clip.wav` (from `brew install whisperkit-cli`, [README](https://github.com/argmaxinc/argmax-oss-swift)).
3. **Metrics.**
   - WER per language, both normalized (no punctuation or case) and raw, since we paste raw text.
   - Wrong-language or wrong-script rate.
   - Warm latency (release of key → text).
   - Cold load: first run after install, and after `sudo killall ANECompilerService` plus a reboot if needed. **Unverified** whether that reliably clears the cache; a macOS point update definitely does, per Argmax.
   - Process memory (`footprint`/`vmmap --summary`) warm and idle.
4. **Decision rule (proposal).** Adopt Parakeet Ultra as the default only if it is within ~1 WER point of whisper.cpp turbo on PT, UK and DE in our clips, and its wrong-language rate is acceptable. Otherwise offer it as an opt-in "Fast (Parakeet)" engine, or skip it. Keep whisper.cpp regardless, for the forced-language path.

---

## Sources

NVIDIA / Parakeet
- https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3
- https://arxiv.org/abs/2509.14128 and https://arxiv.org/html/2509.14128v2 (Appendix B, Tables 11–13)
- https://huggingface.co/moondream/parakeet-ultra
- https://github.com/senstella/parakeet-mlx

FluidAudio
- https://github.com/FluidInference/FluidAudio (README, releases)
- https://github.com/FluidInference/FluidAudio/blob/main/Package.swift
- https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md
- https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Models.md
- https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/TokenLanguageFilter.md
- https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/EncoderComputePlacement.md
- https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/ParakeetUltra.md
- https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/PostProcessing.md
- https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ASR/Cohere.md
- https://github.com/FluidInference/FluidAudio/blob/main/Sources/FluidAudio/ASR/Parakeet/AsrTypes.swift
- https://github.com/FluidInference/FluidAudio/blob/main/Sources/FluidAudio/ASR/Cohere/CohereAsrConfig.swift
- https://github.com/FluidInference/FluidAudio/issues/512, /1063, /1193
- https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml

Argmax / WhisperKit
- https://github.com/argmaxinc/argmax-oss-swift (README, Package.swift, releases)
- https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Configurations.swift
- https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Models.swift
- https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/WhisperKit.swift
- https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/TranscribeTask.swift
- https://github.com/argmaxinc/argmax-oss-swift/blob/main/Sources/WhisperKit/Core/Text/TokenSampler.swift
- https://github.com/argmaxinc/argmax-oss-swift/issues/309, /560
- https://arxiv.org/abs/2507.10860 and https://arxiv.org/html/2507.10860v1
- https://huggingface.co/argmaxinc/whisperkit-coreml (and rev 49ff53d README)
- https://huggingface.co/argmaxinc/parakeetkit-pro
- https://huggingface.co/spaces/argmaxinc/whisperkit-benchmarks
- https://app.argmaxinc.com/docs/wiki/open-source-vs-pro-sdk
- https://www.argmaxinc.com/pricing
- https://www.argmaxinc.com/blog/nvidia-frontier-speech-models-on-argmax-sdk

OpenAI / whisper.cpp
- https://github.com/openai/whisper/discussions/2363
- https://github.com/ggml-org/whisper.cpp (README: memory usage, Core ML support; releases)
- https://github.com/ggml-org/whisper.cpp/blob/master/scripts/bench-all-gg.txt
- https://github.com/ggml-org/whisper.cpp/blob/master/scripts/bench-all.sh

Superwhisper
- https://superwhisper.com/docs/models/voice
- https://superwhisper.com/models
- https://superwhisper.com/docs/get-started/settings-advanced
- https://superwhisper.com/docs/common-issues/performance-tips
- https://superwhisper.com/docs/get-started/choose-your-model
- https://superwhisper.com/docs/llms-full.txt
- https://superwhisper.com/changelog
- https://superwhisper.com/benchmarks, /benchmarks/parakeet-v3, /benchmarks/whisper-large-v3-turbo
- Secondary: https://feedback.superwhisper.com/board/p/let-s1-mini-unload-when-superwhisper-is-idle, https://superwhisper.userjot.com/board/p/mlx-acceleration-for-local-parakeet-models
