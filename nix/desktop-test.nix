# The installed app on a headless desktop, without a virtual machine: the speech
# model loads, the app stays up, and speech from a virtual microphone ends up in
# a text field.
{
  runCommand,
  callPackage,
  sotto,
  dbus,
  pipewire,
  pulseaudio,
  sway,
  wireplumber,
  wtype,
  zenity,
  dejavu_fonts,
  makeFontsConf,
}:
let
  speech = callPackage ./test-speech.nix { };
  say = callPackage ./test-say.nix { };
in
runCommand "sotto-desktop-test"
  {
    nativeBuildInputs = [
      sotto
      say
      dbus
      pipewire
      pulseaudio
      sway
      wireplumber
      wtype
      zenity
    ];
    env.FONTCONFIG_FILE = makeFontsConf { fontDirectories = [ dejavu_fonts ]; };
    session = ''
      set -eu
      wait_for() { # SECONDS WHAT COMMAND...
        local seconds=$1 what=$2; shift 2
        for ((i = 0; i < seconds * 5; i++)); do "$@" && return; sleep .2; done
        echo "Timed out: $what"; exit 1
      }
      status() { sotto status 2>/dev/null | grep -qE "$1"; }

      pipewire &
      wait_for 20 "PipeWire" test -S "$XDG_RUNTIME_DIR/pipewire-0"
      wireplumber & pipewire-pulse &
      wait_for 20 "sound server" eval 'pactl info >/dev/null 2>&1'
      say --plug-in

      echo "output * mode 1280x800" > sway.conf
      sway -c "$PWD/sway.conf" > sway.log 2>&1 &
      wait_for 30 "compositor" eval 'ls "$XDG_RUNTIME_DIR"/wayland-[0-9] >/dev/null 2>&1'
      export WAYLAND_DISPLAY=$(cd "$XDG_RUNTIME_DIR"; ls -d wayland-[0-9])

      # Windows only get the focus when there is a keyboard; this one stays plugged in.
      wtype -s 600000 &

      echo "== The speech model loads"
      SOTTO_DEBUG=1 sotto --background > sotto.log 2>&1 & app=$!
      wait_for 90 "speech model" status 'Speech model: +ready'
      sotto status 2>/dev/null
      status 'Local LLM: +yes'
      status 'Microphones: +.*testmic'

      echo "== Speech ends up in a text field"
      zenity --entry --text=Field > typed &
      sleep 4
      sotto start
      wait_for 10 "recording" status 'State: +recording'
      say ${speech}
      sotto stop
      wait_for 60 "transcription" status 'State: +idle'
      sleep 1
      wtype -k Return
      wait_for 10 "typed text" test -s typed
      echo "typed: $(cat typed)"
      tr 'A-Z' 'a-z' < typed | tr -d ',.' | grep "ask not what your country can do for you"

      echo "== The app stayed up"
      kill -0 $app
      sotto quit
      wait $app
    '';
    passAsFile = [ "session" ];
  }
  ''
    export HOME=$TMPDIR XDG_RUNTIME_DIR=$TMPDIR/run
    export WLR_BACKENDS=headless WLR_LIBINPUT_NO_DEVICES=1 WLR_RENDERER=pixman GSK_RENDERER=cairo
    # pactl and the sound server would otherwise race to create the second one.
    mkdir -m 700 $XDG_RUNTIME_DIR $XDG_RUNTIME_DIR/pulse
    if ! timeout 400 dbus-run-session --config-file=${dbus}/share/dbus-1/session.conf -- bash $sessionPath; then
      tail -n 40 sway.log sotto.log || true
      exit 1
    fi
    touch $out
  ''
