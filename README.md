<p align="center"><img src="./fastlane/metadata/android/en-US/images/icon.png" width="112" alt="Sotto icon"></p>

<h1 align="center">Sotto</h1>

<p align="center">Zero-network, fully local two-stage voice dictation for Android and GrapheneOS.</p>

<p align="center">
  <a href="https://github.com/chauveaul/Sotto/actions/workflows/ci.yml"><img src="https://github.com/chauveaul/Sotto/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/chauveaul/Sotto/releases"><img src="https://img.shields.io/github/v/release/chauveaul/Sotto" alt="Latest release"></a>
  <a href="./LICENSE"><img src="https://img.shields.io/github/license/chauveaul/Sotto" alt="GPL-3.0 license"></a>
  <img src="https://img.shields.io/badge/permissions-RECORD__AUDIO%20only-3ddc84" alt="RECORD_AUDIO only">
  <img src="https://img.shields.io/badge/Android-10%2B%20%7C%2016%20KB%20pages-f5a623" alt="Android 10+ and 16 KB page aligned">
</p>

Sotto (`dev.chauveau.sotto`) is a voice Input Method (`InputMethodService`) built to run 100% on-device with **`RECORD_AUDIO` as its only Android permission**. It pairs fast local speech recognition (`sherpa-onnx` + Silero VAD v5) with a second-stage cleanup layer (instant rules or an optional local `llama.cpp` GGUF model) so you can speak naturally, pause, self-correct, and get clean, punctuated text in any app.

It works out of the box with a bundled English model and supports optional SHA-256-verified upgrades for higher accuracy or multilingual dictation without ever adding network permissions.

## Features

- **Zero network permission.** `INTERNET` and `ACCESS_NETWORK_STATE` are explicitly stripped from the merged Android manifest. Sotto cannot open a socket even in principle.
- **System-wide Voice Input (`RecognitionService` + `ACTION_RECOGNIZE_SPEECH`).** Set Sotto as your default speech recognizer in Android **System -> Languages -> Voice input** so tapping the mic button inside HeliBoard, FlorisBoard, Vanadium, or OsmAnd runs Sotto directly with zero keyboard switching.
- **Offline voice-note transcription & Quick Settings tile.** Share any audio message (`.ogg`, `.m4a`, `.mp3`, `.wav`) from Signal, WhatsApp, Telegram, or Recorder to **Transcribe with Sotto**, or add the **Sotto Dictate** Quick Settings tile to dictate straight to your clipboard.
- **True Casual mode & capitalization controls.** Choose global **Casual / Natural / Formal** tone (Casual drops forced trailing periods) and **Auto / lowercase / Preserve** capitalization, plus per-app tone overrides.
- **Works out of the box.** Bundles **Silero VAD v5** and **Moonshine v2 Tiny EN (quantized)** directly in the APK.
- **Tuned for quiet ("sotto voce") speech & long dictation.** Applies bounded gain normalization (up to +18 dB capped at 0.85 peak without amplifying mic floor noise), lowered Silero VAD threshold (`0.32`), 200 ms onset/offset padding, and automatic <=24 s VAD chunking for multi-minute dictations.
- **Fast IME ergonomics & visual polish.** Live recording timer (`0:04`), amplitude-reactive pulsing mic halo, GrapheneOS mic-silent warning, System / Dark / Light themes, optional auto-listen on keyboard open, subtle haptic feedback, transient `AudioFocus`, automatic Bluetooth/USB/headset mic routing (zero Bluetooth permissions), hold-to-repeat Backspace, quick punctuation/Space bar (`,`, `.`, `?`, `!`, `Space`), hands-free `"delete that"` undo, and a context-aware IME action button (`Send`, `Search`, `Go`, `Next`, `Done`, or `Enter`).
- **Select-to-rewrite & power-user controls.** Highlight text in any app and speak an edit instruction (e.g. *"make this more concise"* or *"translate to French"*) to rewrite in place with your local Smart LLM (with selection-restoring Undo). Add custom apps to Per-App Tone Rules and export/import your Dictionary, Snippets, and Tone Rules as local JSON via SAF.
- **Verified Official Model Upgrades.** Download **Moonshine v2 Base EN**, **NVIDIA Parakeet TDT 0.6B v2/v3**, or quantized **Qwen / Gemma 3 GGUFs** directly from official GitHub Releases and Hugging Face repos in your browser, then import them via Android's file picker with local **pinned SHA-256 verification** and native `libbz2` extraction (`libsotto_bz2.so`).
- **Two-stage cleanup.**
  - **Fast mode (default, ~0 ms):** Filler-word removal, spoken punctuation commands, self-corrections (`"actually wait make it ..."`, `"scratch that"`), personal dictionary, voice snippets, per-app tone presets, and cursor-aware spacing and capitalization.
  - **Smart LLM mode (opt-in):** Local C++17 `llama.cpp` JNI engine (`libsotto_llama.so`, ARMv8.2+ NEON/dotprod) with `/no_think` handling for Qwen3, strict timeout fallback to Fast mode, and automatic 60-second idle unload.
- **Password field guard.** Detects `EditorInfo.inputType` password fields and disables Smart LLM rewriting and filler stripping automatically.
- **GrapheneOS & Pixel ready.** All native libraries (`libsotto_llama.so`, `libsotto_bz2.so`, `sherpa-onnx`) are 16 KB ELF page-size aligned (`0x4000`) and verified with `zipalign -c -P 16`.

## Requirements

- Android 10 (API 29) or later (`arm64-v8a`; `x86_64` supported for emulators). Tested on Pixel 8 Pro running GrapheneOS.
- To build from source: JDK 17, Android SDK 35, Android NDK `27.1.12297006`, CMake `3.22.1`, `curl`, `tar`, and `git`.

## Install

**Obtainium (recommended on GrapheneOS):** Add `https://github.com/chauveaul/Sotto` in Obtainium to install and receive signed release updates automatically from GitHub Releases.

**Direct APK:** Download `sotto-v*-arm64-v8a.apk` from [Releases](https://github.com/chauveaul/Sotto/releases) and verify its signing certificate SHA-256 fingerprint:

```text
3E:A2:5F:99:E3:6D:3A:DA:54:4A:3A:36:CF:48:13:DE:A1:4F:57:83:A2:97:B7:4F:BC:A6:1F:76:39:CE:C5:52
```

**Accrescent & F-Droid / IzzyOnDroid:** Each tagged release also publishes a signed split APK set (`sotto-v*.apks`) built via Accrescent's `bundletool` Gradle plugin, omits Google's encrypted `DependencyInfoBlock`, and includes complete Fastlane metadata in `fastlane/metadata/android/en-US/`.

## Build from source

Fetch the pinned upstream dependencies (`sherpa-onnx` AAR, `llama.cpp`, bundled Moonshine v2 Tiny EN, and Silero VAD v5):

```bash
git clone https://github.com/chauveaul/Sotto.git
cd Sotto
./scripts/fetch-deps.sh
```

Run unit tests and build the APK:

```bash
./gradlew testDebugUnitTest assembleDebug
```

Install over USB:

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Audit permissions and 16 KB page alignment on the built APK:

```bash
aapt2 dump permissions app/build/outputs/apk/debug/app-debug.apk
zipalign -c -P 16 4 app/build/outputs/apk/debug/app-debug.apk
```

## Getting started

1. Open **Sotto** on your phone.
2. In the **Setup** tab, grant **Microphone** permission.
3. Tap **Open** to enable **Sotto Voice** in Android **System -> Keyboard -> On-screen keyboard**.
4. Test dictation in the built-in **Dictation Sandbox**, or switch to **Sotto Voice** from any app's keyboard switcher (or your keyboard's mic/globe key).
5. Tap the mic button for **hands-free dictation** (auto-stops after silence) or **press and hold** for push-to-talk.

## Models & verified upgrades

Sotto does not self-host model weights and holds no network permission. In the **Models** tab, tapping **Download** opens the official upstream HTTPS file in your browser (`Intent.ACTION_VIEW`). Once saved, tapping **Import & Use** opens Android's Storage Access Framework picker, extracts/copies the file with live progress, verifies its pinned **SHA-256** digest locally, and activates it. Mismatched or corrupted files are rejected.

### Stage 1: Speech recognition (ASR)

| Model | Size | Languages | Source | Notes |
| --- | --- | --- | --- | --- |
| **Moonshine v2 Tiny EN** | 42 MB | English | Bundled in APK | Fastest, ready immediately |
| **Moonshine v2 Base EN** | 106 MB | English | `k2-fsa/sherpa-onnx` (GitHub Releases) | 2.5x larger than Tiny, strong on quiet speech |
| **NVIDIA Parakeet TDT 0.6B v2** | 460 MB | English | `k2-fsa/sherpa-onnx` (GitHub Releases) | Top English accuracy, native punctuation |
| **NVIDIA Parakeet TDT 0.6B v3** | 464 MB | 25 European languages | `k2-fsa/sherpa-onnx` (GitHub Releases) | English, French, German, Spanish, Italian, and 20 more |

### Stage 2: Smart cleanup LLMs (optional)

| Model | Size | Source | Notes |
| --- | --- | --- | --- |
| **Qwen2.5 0.5B Instruct (Q4_K_M)** | 468 MB | `Qwen` official (Hugging Face) | Fastest local rewrite model |
| **Qwen3 0.6B (Q8_0)** | 610 MB | `Qwen` official (Hugging Face) | High precision, runs with `/no_think` |
| **Gemma 3 1B Instruct (Q4_K_M)** | 769 MB | `ggml-org` official (Hugging Face) | Best punctuation and tone polish |

You can also sideload any compatible `sherpa-onnx` `.tar.bz2`/`.tar.gz` archive or `.gguf` model via **Import custom .tar.bz2 or .gguf file**.

## Pipeline & architecture

1. **Audio capture & VAD (`:core-audio`):** Records 16 kHz mono PCM16 via `AudioSource.VOICE_RECOGNITION`, streams frames through bundled **Silero VAD v5** for silence trimming and auto-endpointing, pads speech edges by 200 ms, and applies capped quiet-speech gain normalization.
2. **On-device ASR (`:core-asr`):** Runs `sherpa-onnx` (`OfflineRecognizer`) on CPU with Moonshine v2, Moonshine v1, or NVIDIA NeMo Parakeet TDT (`nemo_transducer`).
3. **Cleanup (`:core-cleanup`):** Always runs deterministic `FastCleanupEngine` (dictionary, snippets, fillers, punctuation, cursor spacing). When **Smart LLM** is enabled and the target field is not a password field, `SmartCleanupEngine` invokes `libsotto_llama.so` (`llama.cpp`) with per-app tone hints and a 4.5-second timeout fallback.
4. **IME commit (`:app`):** `SottoImeService` commits text directly via `InputConnection.commitText`, tracks the last utterance for one-tap **Undo**, and optionally returns to your previous keyboard.

## Privacy

**Sotto itself collects no data and cannot access the internet.** There is no telemetry, no analytics, no crash reporting, and no backend server.

### Who collects what

| Party | What they see / collect | When |
| --- | --- | --- |
| **Sotto (this app)** | **Nothing.** No `INTERNET` permission, no telemetry, no cloud calls. | Never |
| **Your browser (Vanadium / Firefox)** | Standard HTTPS download request to GitHub Releases (`k2-fsa/sherpa-onnx`) or Hugging Face (`Qwen`, `ggml-org`). | Only if you tap **Download** on an optional model upgrade |
| **Target app you dictate into** | Only the final cleaned text committed to the active text field via `InputConnection`. | When you finish dictating |

### What stays local and what is never stored

- **Audio is never written to disk.** PCM frames live only in RAM during recording and are discarded as soon as transcription completes or is cancelled.
- **No dictation history is logged.** Sotto does not persist past transcripts.
- **Local app-private files only.** Settings, personal dictionary, voice snippets, per-app tone rules, and imported model weights live inside Sotto's private storage with `android:allowBackup="false"`.

## Contributing

Bug reports and pull requests are welcome.

```bash
./gradlew testDebugUnitTest assembleDebug
```

Where things live:

| Path | Contents |
| --- | --- |
| `app/` | `SottoImeService`, Compose Voice IME sheet, Setup Wizard, Models tab, Vocabulary, Settings |
| `core-audio/` | `AudioCaptureController` (16 kHz PCM + quiet-speech normalization) and `SileroVadProcessor` |
| `core-asr/` | `SherpaAsrEngine` (Moonshine v2, Moonshine v1, Parakeet TDT 0.6B v2/v3) |
| `core-cleanup/` | `FastCleanupEngine`, `SmartCleanupEngine`, and native `llama.cpp` JNI bridge (`libsotto_llama.so`) |
| `core-storage/` | DataStore settings, `OfficialModelCatalog` (pinned SHA-256s), `SafModelImporter`, native `libbz2` JNI (`libsotto_bz2.so`) |
| `sherpa-onnx/` | Local AAR wrapper for `sherpa-onnx` |
| `scripts/` | `fetch-deps.sh` for reproducible third-party dependency setup |

## License

[GNU General Public License v3.0](./LICENSE)
