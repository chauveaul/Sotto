<p align="center"><img src="./fastlane/metadata/android/en-US/images/icon.png" width="112" alt="Sotto icon"></p>

<h1 align="center">Sotto</h1>

<p align="center">Zero-network, fully local voice dictation for Android and GrapheneOS, macOS and NixOS.</p>

<p align="center">
  <a href="https://github.com/chauveaul/Sotto/releases"><img src="https://img.shields.io/github/v/release/chauveaul/Sotto" alt="Latest release"></a>
  <a href="./LICENSE"><img src="https://img.shields.io/github/license/chauveaul/Sotto" alt="GPL-3.0 license"></a>
  <img src="https://img.shields.io/badge/permissions-RECORD__AUDIO%20only-3ddc84" alt="RECORD_AUDIO only">
  <img src="https://img.shields.io/badge/Android-10%2B-f5a623" alt="Android 10+">
</p>

Sotto is a private voice keyboard and system-wide speech recognizer that runs 100% on your device with **Microphone as its only Android permission**. Speak naturally, pause, or self-correct, and Sotto inserts clean, punctuated text in any app without ever touching the internet.

It works out of the box for English and supports optional verified model upgrades for higher accuracy, 25 European languages, and AI-powered rewriting.

## Install

Requires **Android 10 or later** (64-bit ARM).

- **Obtainium (recommended):** Add `https://github.com/chauveaul/Sotto` in Obtainium to install and receive signed updates automatically.
- **Direct APK:** Download `sotto-v*-arm64-v8a.apk` from [Releases](https://github.com/chauveaul/Sotto/releases).

Signing certificate SHA-256 fingerprint:

```text
3E:A2:5F:99:E3:6D:3A:DA:54:4A:3A:36:CF:48:13:DE:A1:4F:57:83:A2:97:B7:4F:BC:A6:1F:76:39:CE:C5:52
```

## Getting started

1. Open **Sotto** and grant **Microphone** permission in the **Setup** tab.
2. Enable **Sotto Voice** in Android **System -> Keyboard -> On-screen keyboard**.
3. *(Optional)* Set **Sotto** as your default speech recognizer in **System -> Languages -> Voice input** to tap the mic button directly inside keyboards like HeliBoard and FlorisBoard or browsers like Vanadium.
4. Tap the mic button for **hands-free dictation** (auto-stops when you finish speaking) or **press and hold** for push-to-talk.

## Features

- **No network permission.** Sotto cannot access the internet, even in principle.
- **Works out of the box.** Ships with a fast, compact English speech model built in.
- **Tuned for quiet speech and long dictation.** Picks up soft voices without boosting background noise and handles multi-minute dictations automatically.
- **System-wide voice input.** Use Sotto as a standalone voice keyboard or behind your existing keyboard's mic button.
- **Offline voice-note transcription.** Share any audio message (`.ogg`, `.m4a`, `.mp3`, `.wav`) from Signal, WhatsApp, Telegram, or Recorder to **Transcribe with Sotto**.
- **Quick Settings tile.** Add **Sotto Dictate** to your notification shade to dictate straight to your clipboard from anywhere.
- **Fast cleanup (default, instant).** Removes filler words, applies spoken punctuation, handles self-corrections (*"actually wait make it ..."*, *"scratch that"*), and applies your personal dictionary and voice snippets.
- **Tone and capitalization controls.** Choose **Casual** (no forced trailing periods), **Natural**, or **Formal** globally or per app, plus **Auto / lowercase / Preserve** capitalization.
- **Optional local Smart LLM.** Enable an on-device language model for smarter punctuation, tone polish, and **Select-to-Rewrite** (highlight text in any app and speak an edit like *"make this shorter"* or *"translate to French"*).
- **Thoughtful keyboard ergonomics.** Live recording timer, GrapheneOS muted-mic warning, Bluetooth and USB headset mic support (with zero Bluetooth permissions), System / Dark / Light themes, optional auto-listen and haptics, hold-to-repeat Backspace, quick punctuation bar, hands-free *"delete that"* undo, and automatic password-field protection.
- **Local backup.** Export and import your dictionary, snippets, and per-app tone rules as a local JSON file.

## Optional model upgrades

Because Sotto has no network permission, tapping **Download** in the **Models** tab opens the official file in your browser. Once saved, tap **Import & Use** to select it. Sotto verifies the file's SHA-256 checksum locally before activating it.

### Speech recognition

| Model | Size | Languages | Source | Notes |
| --- | --- | --- | --- | --- |
| **Moonshine v2 Tiny EN** | 42 MB | English | Built in | Fastest, ready immediately |
| **Moonshine v2 Base EN** | 106 MB | English | GitHub Releases (`k2-fsa/sherpa-onnx`) | Stronger on quiet speech |
| **NVIDIA Parakeet TDT 0.6B v2** | 460 MB | English | GitHub Releases (`k2-fsa/sherpa-onnx`) | Highest English accuracy, native punctuation |
| **NVIDIA Parakeet TDT 0.6B v3** | 464 MB | 25 European languages | GitHub Releases (`k2-fsa/sherpa-onnx`) | English, French, German, Spanish, Italian, and 20 more |

### Smart cleanup LLMs (optional)

| Model | Size | Source | Notes |
| --- | --- | --- | --- |
| **Qwen2.5 0.5B Instruct** | 468 MB | Hugging Face (`Qwen`) | Fastest local rewrite model |
| **Qwen3 0.6B** | 610 MB | Hugging Face (`Qwen`) | Higher precision |
| **Gemma 3 1B Instruct** | 769 MB | Hugging Face (`ggml-org`) | Best punctuation and tone polish |

## Privacy

Sotto collects no data and cannot access the internet. There is no telemetry, analytics, crash reporting, or server.

| Party | What they see | When |
| --- | --- | --- |
| **Sotto** | **Nothing.** No network access, no telemetry. | Never |
| **Your browser** | Standard HTTPS download from GitHub Releases or Hugging Face. | Only if you download an optional model |
| **Target app** | Only the final text inserted into the active text box. | When you finish dictating |

- **Audio is never saved to disk.** Recordings stay in memory and are discarded immediately after transcription.
- **No dictation history.** Past transcripts are never stored.
- **Everything stays on-device.** Settings, dictionary, snippets, tone rules, and imported models stay in private app storage and are excluded from cloud backups.

## macOS

A full macOS 14+ universal (`arm64` + `x86_64`) right-edge & menu bar dictation app is in [`macos/Sotto`](./macos/Sotto), featuring toggle / hold-to-talk / hands-free VAD auto-stop, Settings UI, Parakeet TDT & local Metal `llama.cpp` Smart LLM upgrades, Select-to-Rewrite, offline audio file transcription, and Android-compatible JSON vocabulary backups. See [`macos/Sotto/README.md`](./macos/Sotto/README.md) for build and signing details.

## NixOS

Sotto also runs on NixOS with niri or Hyprland (`x86_64` and `aarch64`), with the same features as the macOS app:

```sh
nix run github:chauveaul/Sotto
```

The flake has NixOS and Home Manager modules (`programs.sotto.enable = true;`) that start Sotto at login and cut it off from the network. See [`linux/Sotto/README.md`](./linux/Sotto/README.md).

## License

[GNU General Public License v3.0](./LICENSE)
