# Sotto

**Zero-network, fully local voice dictation for Android and GrapheneOS.**

Sotto (`dev.chauveau.sotto`) is a GPL-3.0 Android Voice Input Method (`InputMethodService`) inspired by Wispr Flow's two-stage dictation workflow, built to run 100% on-device with **`RECORD_AUDIO` as its only permission**.

- **Zero network permission:** `INTERNET` and `ACCESS_NETWORK_STATE` are explicitly stripped from the merged manifest.
- **No Accessibility service, no screen overlay:** Integrates cleanly with Android keyboards (HeliBoard, FlorisBoard, AOSP) via `InputMethodService` and `InputConnection`.
- **Works out of the box:** Bundles **Silero VAD v5** + **Moonshine v2 Tiny EN (quantized)** inside the APK.
- **Upgrade models offline via SAF:** Import **NVIDIA Parakeet TDT 0.6B v2/v3** (`.tar.bz2`) for near-cloud accuracy and/or a quantized **`.gguf` LLM** (e.g. Qwen3-0.6B or Gemma 3 270M/1B Q4_K_M) for Wispr-style smart rewriting using Android's file picker.

## Architecture

Two-stage local pipeline:

1. **Stage 1: Audio Capture + VAD + ASR (`:core-audio`, `:core-asr`)**
   - 16 kHz mono PCM16 capture via `VOICE_RECOGNITION` with live RMS waveform.
   - `Silero VAD v5` trims leading/trailing silence and handles hands-free auto-endpointing.
   - `sherpa-onnx` runs bundled Moonshine v2 Tiny EN or user-imported Moonshine v1 / Parakeet TDT 0.6B (`nemo_transducer`).
2. **Stage 2: Smart Cleanup (`:core-cleanup`)**
   - **Fast mode (default, ~0 ms):** Filler-word removal, spoken punctuation commands, simple self-corrections (`"actually wait make it ..."` / `"scratch that"`), personal dictionary, voice snippets, per-app tone presets, and cursor-aware spacing/capitalization.
   - **Smart mode (opt-in):** Native C++17 JNI bridge (`libsotto_llama.so`) running `llama.cpp` (ARMv8.2+ NEON/dotprod) with strict timeout fallback and automatic 60-second idle unload.
   - **Password field guard:** Automatically disables Smart LLM cleanup and filler rewriting when `EditorInfo.inputType` is a password field.

## Modules

- `:app`: `SottoImeService`, Compose Voice IME sheet, Setup Wizard, Model Manager, Vocabulary editors, Dictation Sandbox.
- `:core-audio`: `AudioCaptureController` + `SileroVadProcessor`.
- `:core-asr`: `SherpaAsrEngine` (Moonshine v2, Moonshine v1, Parakeet TDT).
- `:core-cleanup`: `FastCleanupEngine`, `SmartCleanupEngine`, and `llama.cpp` CMake/NDK JNI bridge.
- `:core-storage`: DataStore settings, personal dictionary/snippets, and offline SAF `.tar.bz2`/`.gguf` importer with SHA-256 hashing and path-traversal protection.
- `:sherpa-onnx`: Local wrapper for `libs/sherpa-onnx-2.0.3.aar`.

## Building from source

```bash
./scripts/fetch-deps.sh
./gradlew testDebugUnitTest assembleDebug
```

Install on your GrapheneOS device over USB:

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

Verify zero network permissions on the built APK:

```bash
aapt2 dump permissions app/build/outputs/apk/debug/app-debug.apk
```

## Importing Parakeet TDT or a Local GGUF LLM (Offline)

1. Download a `sherpa-onnx` archive (e.g. `sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2`) or a quantized `.gguf` model in your browser on your phone (or push via `adb push`).
2. Open **Sotto -> Models -> Import .tar.bz2 (ASR) or .gguf (LLM)**.
3. Select the file in Android's file picker; Sotto verifies the format, unpacks into app-private storage, and activates it.

## License

GNU General Public License v3.0. See [LICENSE](./LICENSE).
