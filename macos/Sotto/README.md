# Sotto for macOS (preview)

Fully local dictation that lives in the MacBook notch, with the same engine,
bundled model and transcript cleanup as the Android app.

- Hover the dot next to the notch and click **Dictate**, or press **⌃⌥D** anywhere.
- Speak. The waveform shows your voice; press the red stop button (or ⌃⌥D again).
- Sotto transcribes on your Mac and pastes the cleaned text into the app you were using.

On a Mac without a notch, Sotto sits at the top centre of the screen.

## Build

Needs macOS 14 or later and Xcode 15.3+ (Swift 5.10).

```sh
scripts/fetch-macos-deps.sh          # sherpa-onnx 2.0.3, Silero VAD, Moonshine v2 Tiny EN
cd macos/Sotto
swift test                           # cleanup, chunking and waveform tests
./build-app.sh --install             # builds build/Sotto.app and copies it to ~/Applications
open ~/Applications/Sotto.app
```

## Permissions

| Permission | Why | Without it |
| --- | --- | --- |
| **Microphone** | To record. macOS asks the first time you dictate. | Sotto can't dictate. |
| **Accessibility** | To paste the text into the app you were using (it posts ⌘V). Click **Allow pasting** in the notch menu, then turn Sotto on in System Settings > Privacy & Security > Accessibility. | The text is left on the clipboard for you to paste. |

The hotkey and the hover need no permission (Sotto uses a Carbon hotkey, not
an event tap), so there is no Input Monitoring or Screen Recording prompt.
Sotto makes no network connections.

An ad-hoc signed build gets a new code identity every time you rebuild, and
macOS forgets both permissions. Set `SOTTO_SIGN_IDENTITY` to a stable
signing identity (a self-signed one is enough) to keep them.

## Not there yet

- Settings: tone, dictionary, snippets, model upgrades (Parakeet) and a custom hotkey.
- Hold-to-talk and auto-stop on silence.
- Smart cleanup with a local LLM.
- Developer ID signing and notarization for downloadable releases.
