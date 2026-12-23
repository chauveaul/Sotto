# A clean NixOS with nothing but `programs.sotto.enable`, no network, a virtual
# microphone and a text field: log in, speak, and check what was typed.
{
  self,
  testers,
  callPackage,
  zenity,
  jq,
  wl-clipboard,
}:
let
  speech = callPackage ./test-speech.nix { };
  say = callPackage ./test-say.nix { };
  hyprlandConfig = ''
    hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })
    hl.config({
      animations = { enabled = false },
      misc = { disable_hyprland_logo = true, disable_splash_rendering = true },
      ecosystem = { no_update_news = true, no_donation_nag = true },
    })
  '';
in
testers.runNixOSTest {
  name = "sotto";

  nodes.machine = { config, pkgs, ... }: {
    imports = [ self.nixosModules.default ];
    programs.sotto.enable = true;

    programs.hyprland.enable = true;
    users.users.alice = {
      isNormalUser = true;
      uid = 1000;
    };
    services.getty.autologinUser = "alice";
    programs.bash.loginShellInit = ''
      if [ "$(tty)" = /dev/tty1 ]; then exec start-hyprland; fi
    '';
    systemd.tmpfiles.rules = [
      "d /home/alice/.config 0755 alice users"
      "d /home/alice/.config/hypr 0755 alice users"
      "L+ /home/alice/.config/hypr/hyprland.lua - - - - ${pkgs.writeText "hyprland.lua" hyprlandConfig}"
    ];
    environment = {
      systemPackages = [
        say
        zenity
        jq
        wl-clipboard
      ];
      # The test machine has no graphics card.
      sessionVariables = {
        LIBGL_ALWAYS_SOFTWARE = "1";
        WLR_RENDERER_ALLOW_SOFTWARE = "1";
      };
    };
    services.pipewire.pulse.enable = true;
    # Real-time threads may use 200 ms at a time. An emulated processor can exceed
    # that, and the kernel then kills PipeWire.
    security.rtkit.enable = pkgs.lib.mkForce false;
    networking = {
      dhcpcd.enable = false;
      interfaces = pkgs.lib.mkForce { };
    };
    virtualisation = {
      cores = 4;
      memorySize = 4096;
      resolution = {
        x = 1280;
        y = 800;
      };
      # aarch64 test machines come with this card.
      qemu.options = pkgs.lib.optionals pkgs.stdenv.hostPlatform.isx86_64 [
        "-vga none"
        "-device virtio-gpu-pci"
      ];
    };
  };

  testScript = ''
    import shlex

    def alice(command):
        # The user's own session, with what the compositor put into it.
        return "su - alice -c " + shlex.quote(
            "export XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus; "
            "set -a; eval \"$(systemctl --user show-environment | grep -E '^(WAYLAND_DISPLAY|HYPRLAND_INSTANCE_SIGNATURE|XDG_DATA_DIRS)=')\"; set +a; "
            + command)

    machine.wait_for_unit("multi-user.target")

    with subtest("Sotto starts by itself at login"):
        machine.wait_until_succeeds(alice("systemctl --user is-active sotto.service"), timeout=600)
        machine.wait_until_succeeds(alice("sotto status | grep -E 'Speech model: +ready'"), timeout=600)
        status = machine.succeed(alice("sotto status"))
        print(status)
        assert "Hyprland" in status, "the compositor wasn't recognized"
        assert "hotkey protocol" in status, "the shortcut isn't active"
        assert "direct" in status, "text insertion isn't available"

    with subtest("It can't reach a network"):
        pid = machine.succeed(alice("systemctl --user show -P MainPID sotto.service")).strip()
        # What systemd made of the restriction: a filter on the running process.
        machine.succeed(f"grep -E '^Seccomp:\\s+2' /proc/{pid}/status")
        families = machine.succeed(alice("systemctl --user show -P RestrictAddressFamilies sotto.service")).strip()
        assert families == "AF_UNIX", f"allowed address families: {families}"
        sockets = machine.succeed(f"ls -l /proc/{pid}/fd | grep -o 'socket:\\[[0-9]*' | tr -dc '0-9\\n'").split()
        internet = machine.succeed("cat /proc/net/{tcp,tcp6,udp,udp6,raw,raw6} | awk '{print $10}'").split()
        assert not set(sockets) & set(internet), "Sotto has an internet socket open"

    with subtest("Speech ends up in the text field"):
        machine.succeed(alice("say --plug-in"))
        machine.succeed(alice("systemd-run --user --unit field --setenv=GSK_RENDERER=cairo sh -c 'zenity --entry --text=Field > /tmp/typed'"))
        machine.wait_until_succeeds(alice("hyprctl activewindow -j | jq -e '.class | test(\"zenity\"; \"i\")'"), timeout=300)
        machine.sleep(2)
        machine.succeed(alice("sotto start"))
        machine.wait_until_succeeds(alice("sotto status | grep -E 'State: +recording'"), timeout=120)
        machine.succeed(alice("say ${speech}"))
        machine.screenshot("listening")
        machine.succeed(alice("sotto stop"))
        machine.wait_until_succeeds(alice("sotto status | grep -E 'State: +idle'"), timeout=300)
        machine.sleep(1)
        machine.screenshot("inserted")
        machine.send_key("ret")
        machine.wait_until_succeeds("test -s /tmp/typed", timeout=120)
        typed = machine.succeed("cat /tmp/typed").strip()
        print("typed:", typed)
        words = "".join(c for c in typed.lower() if c.isalpha() or c == " ")
        assert "ask not what your country can do for you" in words, f"typed: {typed}"

    with subtest("Audio files, without the network"):
        machine.succeed(alice("wl-copy --clear"))
        machine.succeed(alice("sotto transcribe ${speech}"))
        machine.wait_until_succeeds(alice("wl-paste -n | grep 'ask not what your country'"), timeout=300)

    with subtest("It is still the same process"):
        assert pid == machine.succeed(alice("systemctl --user show -P MainPID sotto.service")).strip()
  '';
}
