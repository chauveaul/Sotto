# `say FILE` speaks into a virtual microphone called "testmic".
{
  writeShellApplication,
  pipewire,
  pulseaudio,
}:
writeShellApplication {
  name = "say";
  runtimeInputs = [
    pipewire
    pulseaudio
  ];
  text = ''
    if [ "$1" = --plug-in ]; then
      pactl load-module module-null-sink media.class=Audio/Source/Virtual sink_name=testmic channel_map=mono
      # Fails until the session manager runs.
      for _ in $(seq 100); do
        if pactl set-default-source testmic 2>/dev/null; then exit; fi
        sleep .2
      done
      echo "The virtual microphone couldn't be made the default." >&2
      exit 1
    fi
    pw-cat -p --target 0 -P '{ node.name=say node.autoconnect=false }' "$1" & player=$!
    for _ in $(seq 100); do
      if pw-link say:output_MONO testmic:input_MONO 2>/dev/null; then
        wait $player
        exit
      fi
      sleep .05
    done
    kill $player
    echo "The virtual microphone isn't there." >&2
    exit 1
  '';
}
