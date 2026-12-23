# Sotto for Linux

Local voice dictation for NixOS, on niri and Hyprland (aarch64 and x86_64). Same speech engine, text cleanup and settings as the macOS app; speech and text never leave the computer.

## Install

Try it without installing:

```sh
nix run github:chauveaul/Sotto
```

To keep it, add the flake to your configuration. It has a NixOS module and a Home Manager module; use one of them.

```nix
{
  inputs.sotto.url = "github:chauveaul/Sotto";

  outputs = { nixpkgs, home-manager, sotto, ... }: {
    # NixOS
    nixosConfigurations.my-computer = nixpkgs.lib.nixosSystem {
      modules = [
        ./configuration.nix
        sotto.nixosModules.default
        { programs.sotto.enable = true; }
      ];
    };

    # or Home Manager
    homeConfigurations.me = home-manager.lib.homeManagerConfiguration {
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      modules = [
        ./home.nix
        sotto.homeModules.default
        { programs.sotto.enable = true; }
      ];
    };
  };
}
```

Sotto then starts with your graphical session. Log out and in once, or run `systemctl --user start sotto`.

| Option | Default | |
|---|---|---|
| `programs.sotto.enable` | `false` | |
| `programs.sotto.startAtLogin` | `true` | When off, Settings has a switch for it |
| `programs.sotto.vulkan` | `false` | Runs the optional language model on the graphics card |
| `programs.sotto.package` | from this flake | |

Everything else is in the app's own Settings, not in Nix.

- **Requirements:** a systemd user session with `graphical-session.target` (niri and Hyprland both start it, with or without uwsm), PipeWire, and AT-SPI. The NixOS module turns the last two on. With Home Manager alone, set `services.pipewire.enable` and `services.gnome.at-spi2-core.enable` in your system configuration.
- **The first install compiles Sotto and llama.cpp**, because there's no binary cache for them. Everything else comes from cache.nixos.org.
- **`inputs.sotto.inputs.nixpkgs.follows`** saves disk space, but needs a nixos-unstable from December 2026 or later. Older ones lack packages that Sotto needs.

### Speed

Time from the end of the recording to the finished text, for one sentence and for 17 seconds of speech. Linux ran in a virtual machine with 6 cores on an Apple M4, macOS directly on the same Mac.

| | Linux | macOS |
|---|---|---|
| Bundled model | 0.1 s / 0.3 s | 0.1 s / 0.3 s |
| Moonshine Base | 0.1 s / 0.5 s | 0.1 s / 0.4 s |
| Parakeet v2, v3 | 0.3 s / 1.3 s | 0.1 s / 0.7 s |
| *plus* Smart cleanup with Qwen2.5 0.5B | 1.0 s / 1.9 s | 0.1 s / 0.5 s |
| *plus* Smart cleanup with Qwen3 0.6B | 0.4 s / 1.7 s | 0.2 s / 0.8 s |
| *plus* Smart cleanup with Gemma 3 1B | 1.3 s / 3.0 s | 0.2 s / 1.5 s |

In the app, on a virtual machine with 3 cores, the text appeared in the field 0.1 to 0.4 seconds after stopping for one sentence, and 0.8 to 2.0 seconds after 17 seconds of speech.

Smart cleanup runs on the processor on Linux and on the graphics chip on macOS. If it takes longer than 6.5 seconds, you get the normal cleanup instead. On a slow computer, pick Qwen2.5 or try `programs.sotto.vulkan`.

### No network access

The service both modules install, and the one the Settings switch creates, may only open Unix sockets. systemd enforces this, so the running app can't reach the internet. Download buttons still work, because your browser does the downloading. If you start Sotto by hand (`nix run`, or from a launcher while the service is stopped), it doesn't use the network either, but nothing enforces that.

## Use

- Press **Ctrl+Alt+D**, speak, press it again: the text lands at the cursor. **Esc** cancels.
- Hover the pill on the right edge of the screen for the microphone and settings buttons.
- Say "delete that", or click **Undo**, to take back the last dictation.
- Settings has two more recording modes: hold to talk, and hands-free (stops when you stop speaking).

### Commands

`sotto` talks to the running app:

| Command | What it does |
|---|---|
| `sotto` | Starts Sotto, or opens Settings when it already runs |
| `sotto toggle` / `start` / `stop` / `cancel` | Controls a recording |
| `sotto undo` | Takes back the last dictation |
| `sotto transcribe FILE` | Transcribes an audio file |
| `sotto settings` / `status` / `quit` | |

### Your own key binds

The built-in shortcut needs no configuration. To bind keys yourself, choose **Turn Off** next to the shortcut in Settings, then:

niri (`config.kdl`):

```kdl
binds {
    Ctrl+Alt+D repeat=false { spawn "sotto" "toggle"; }
    Ctrl+Alt+X { spawn "sotto" "cancel"; }
}
```

Hyprland (`hyprland.lua`), here with hold to talk on Ctrl+Alt+H:

```lua
hl.bind("CTRL + ALT + D", hl.dsp.exec_cmd("sotto toggle"))
hl.bind("CTRL + ALT + H", hl.dsp.exec_cmd("sotto start"))
hl.bind("CTRL + ALT + H", hl.dsp.exec_cmd("sotto stop"), { release = true })
```

niri 26.04 has no binds for key release, so hold to talk there needs the built-in shortcut (Settings > Recording Mode).

## How it works with Wayland

| Need | niri | Hyprland |
|---|---|---|
| Shortcut, with key release | `org.freedesktop.a11y.KeyboardMonitor` key grabs | `xx-hotkey-v1` |
| Esc, only while recording | same | temporary bind over Hyprland's socket; expires by itself if Sotto stops |
| Text, context, selection | `input-method-v2`, plus AT-SPI for selections in Qt and Firefox | same |
| Apps without text input, such as X11 ones | paste, then the old clipboard comes back | same |
| Focused app | niri socket | Hyprland socket |
| Pill | layer shell overlay | same |

Sotto is only connected as an input method while it records or inserts, so an on-screen keyboard works the rest of the time.

### What works in which app

Tested on niri 26.04 and Hyprland 0.57.2, with the same results on both.

| | GTK 4 | Qt 6 | Firefox | Electron | kitty |
|---|---|---|---|---|---|
| Insert | yes | yes | yes | yes | yes |
| Undo, and "delete that" | exact | exact | exact | exact | single line only |
| Focused app (tone rules) | yes | yes | yes | yes | yes |
| Text before the cursor | yes | yes | yes | yes | no |
| Selected text | yes | yes | yes | yes | no |
| Password fields recognized | yes | yes | yes, see below | yes | no |
| Preview at the text cursor | yes | yes | yes | yes | yes |

Electron and Chromium apps need no extra flags when they run on Wayland (`NIXOS_OZONE_WL=1`). As X11 apps they get pasted text and no context.

In password fields Sotto shows no preview, doesn't keep their text, and never uses the language model.

### Different from macOS

- The live preview appears below the text cursor rather than above it: the compositor places it.
- **Firefox:** an *empty* password field is only recognized if Firefox was started after Sotto. Restart Firefox once if Sotto wasn't running yet.
- **Terminals:** undo is refused after several lines, because Ctrl+Z would suspend the running program. Password prompts can't be recognized.
- The shortcut follows the letter on your keyboard layout, not the position of the key.
- On **niri**, Sotto's shortcut wins over a bind for the same keys in your niri config, and niri can't report the clash. If one of your binds stops working, pick another shortcut in Settings. Hyprland does report it, and Settings shows a warning.
- **fcitx5 or ibus:** only one input method can be connected at a time. While one of them runs, Sotto pastes instead.
- If no window is focused, the text goes to the clipboard and Sotto says so.
- `xterm` and other terminals that don't paste with Ctrl+Shift+V only get single lines when they run on Wayland.

### macOS settings that don't apply

Every other macOS setting is here, with the same default. Backups move freely between Linux, macOS and Android.

| macOS | On Linux |
|---|---|
| Permissions: Grant Microphone, Allow Pasting | Nothing to grant. **System** in Settings shows whether PipeWire, the shortcut, the tray and text insertion work. |
| Refresh microphones | The list updates by itself. |
| Excluded from iCloud and Time Machine | There's no common way to ask backup programs for this. To skip the large files, exclude `~/.local/share/sotto`. |

GNOME and KDE aren't supported yet.

## Develop

```sh
nix develop
(cd shared && swift test $swiftpmFlags)
(cd linux/Sotto && swift build $swiftpmFlags)
```

| Check | What it covers |
|---|---|
| `nix build .#checks.x86_64-linux.tests` | Unit tests of the shared code, with the real speech model |
| `nix build .#checks.x86_64-linux.desktop` | The app on a headless desktop: speech from a virtual microphone into a text field |
| `nix build .#checks.x86_64-linux.vm` | A clean NixOS with the module: starts at login, has no network access, types what it hears. Works without KVM, but slowly |

`nix flake check` runs them all.
