# The models that ship with Sotto. Same files as scripts/fetch-deps.sh fetches.
{
  lib,
  stdenvNoCC,
  fetchurl,
}:
let
  base = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models";
  moonshine = "sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27";
  vad = fetchurl {
    url = "${base}/silero_vad_v5.onnx";
    hash = "sha256-a5nL/Tkka2cG+Y7BPHxQxrKZGB8kdPoFy8gEaswnQ5Y=";
  };
in
stdenvNoCC.mkDerivation {
  name = "sotto-models";
  src = fetchurl {
    url = "${base}/${moonshine}.tar.bz2";
    hash = "sha256-nsMbNC2PoyQMO4G4+C4c9+OsRnyTylqZm3QdWIcWT40=";
  };
  dontFixup = true;
  installPhase = ''
    mkdir -p $out/${moonshine}
    find . -mindepth 1 -maxdepth 1 ! -name test_wavs -exec cp -r {} $out/${moonshine}/ \;
    cp ${vad} $out/silero_vad_v5.onnx
  '';
  meta = {
    description = "Speech model and voice activity detector bundled with Sotto";
    platforms = lib.platforms.all;
  };
}
