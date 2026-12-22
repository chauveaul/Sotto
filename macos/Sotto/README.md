# Sotto for macOS

Fully local, zero-network voice dictation for macOS 14+ (Apple Silicon & Intel) that docks to the middle of the right edge of your screen and menu bar, powered by the same `sherpa-onnx` ASR engine, Silero VAD, `FastCleanupEngine`, and optional local `llama.cpp` Smart LLM as the Android app.

## Features

- **Right-Edge Pill & Menu Bar UI:** Hover the slim pill docked flush to the middle of the right edge of your screen for the mic & settings controls, or press your global hotkey (**⌃⌥D** by default). While dictating, the tab stretches vertically into a live amber waveform; optional **live transcription preview** floats right above your text cursor with amber highlights for new words and strikethroughs for self-corrections.
- **Three recording modes:** **Toggle**, **Hold to talk**, and **Hands-free (auto-stop)** powered by live Silero VAD silence detection. Press **Esc** anytime while recording to cancel.
- **Works out of the box + verified model upgrades:** Ships with Moonshine v2 Tiny EN built in. Upgrade to Moonshine v2 Base EN or NVIDIA Parakeet TDT 0.6B v2 / v3 (25 European languages) via browser download + local SHA-256 verification.
- **Fast cleanup + optional Smart LLM & Select-to-Rewrite:** Filler removal, spoken punctuation, self-corrections, personal dictionary, voice snippets, per-app tone rules (`Casual` / `Natural` / `Formal`), capitalization modes (`Auto` / `lowercase` / `Preserve`), cursor-aware spacing, password-field bypass (`AXSecureTextField`), and hands-free *"delete that"* undo. Import a local GGUF model (Qwen2.5, Qwen3, Gemma 3) for Metal-accelerated Smart LLM polish and **Select-to-Rewrite** (highlight text in any app and speak an edit instruction).
- **Offline audio file transcription:** Drag an audio file onto the notch, pick one from the menu bar / Settings, or use Finder **Open With → Sotto** (`.m4a`, `.mp3`, `.wav`, `.aac`, `.flac`, `.ogg`, `.mp4`).
- **Clipboard-manager friendly pasting:** Uses keyboard-layout-aware `⌘V` with `TransientType` / `ConcealedType` pasteboard flags so Raycast, Maccy, Paste, and Alfred don't log your dictations, then restores your previous clipboard.
- **Audio resilience:** CoreAudio microphone picker, live recovery on AirPods/USB mic switches, muted-mic warning, and automatic clean finish at the 2-minute recording cap.
- **Cross-platform JSON backups:** Export/import your dictionary, voice snippets, and per-app tone rules seamlessly with Sotto for Android.

## Build & Install

Requires **macOS 14+**, **Xcode 15.3+** (Swift 5.10+), and **CMake** (optional, for building Metal-accelerated `libsotto_llama.dylib`).

```sh
scripts/fetch-macos-deps.sh                # sherpa-onnx 2.0.3, Silero VAD, Moonshine v2 Tiny EN, libsotto_llama.dylib
cd macos/Sotto
swift test                                 # SottoCore cleanup, catalog, backup, audio & waveform tests
./build-app.sh --self-sign --install       # creates a local signing cert once, builds universal Sotto.app & installs to ~/Applications
open ~/Applications/Sotto.app
```

### Packaging, Self-Signing & Notarization

An ad-hoc signed build (`-`) gets a new code identity on every rebuild, which makes macOS forget Microphone and Accessibility permissions.

- **Local self-signing (recommended for daily use):**
  ```sh
  ./sign.sh setup                          # creates & trusts "Sotto Local Signing" in your login keychain (one-time)
  ./build-app.sh --install                 # auto-detects "Sotto Local Signing" on every future rebuild
  ./sign.sh status                         # verify certificate & ~/Applications/Sotto.app signature
  ./sign.sh ~/Applications/Sotto.app       # re-sign an existing bundle in place
  ```
  You can also pass `--self-sign` directly to `./build-app.sh`, or remove the certificate later with `./sign.sh remove`.
- **Public release (Developer ID + Notarization + DMG):**
  ```sh
  export SOTTO_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
  export NOTARY_KEYCHAIN_PROFILE="sotto-notary" # or APPLE_ID / APPLE_TEAM_ID / APPLE_APP_PASSWORD
  ./build-app.sh --dmg --notarize
  ```
  When `SOTTO_SIGN_IDENTITY` starts with `Developer ID Application:`, `build-app.sh` automatically enables Hardened Runtime, secure timestamps, and `Sotto.entitlements` (`com.apple.security.device.audio-input`).

## Permissions

| Permission | Why | Without it |
| --- | --- | --- |
| **Microphone** | To record speech locally. macOS prompts on first dictation. | Sotto can't record. |
| **Accessibility** | To paste text (`⌘V`), detect password fields, read cursor context & selected text (Select-to-Rewrite), and undo. | Dictated text is copied to your clipboard for manual pasting. |

Global hotkeys (including Hold-to-Talk and Esc-to-cancel) use Carbon `RegisterEventHotKey`, so **Input Monitoring** and **Screen Recording** permissions are never requested. Sotto makes **zero network connections** and excludes its Application Support directory from iCloud and Time Machine backups.
