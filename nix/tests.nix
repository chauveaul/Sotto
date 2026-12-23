# The tests of the shared code, with the real speech model.
{ sotto, callPackage }:
sotto.overrideAttrs (old: {
  pname = "sotto-tests";
  sourceRoot = "${old.src.name}/shared";
  dontBuild = true;
  doCheck = true;
  env = old.env // {
    SOTTO_MODELS_DIR = "${sotto.sotto-models}";
    SOTTO_TEST_WAV = callPackage ./test-speech.nix { };
    SOTTO_TEST_TEXT = "ask not what your country can do for you";
  };
  checkPhase = ''
    runHook preCheck
    export HOME=$TMPDIR
    swift test $swiftpmFlags 2>&1 | tee test.log
    # Skipped model tests would otherwise pass unnoticed.
    if grep -i "skipped" test.log; then exit 1; fi
    runHook postCheck
  '';
  installPhase = "touch $out";
  preFixup = "";
  dontWrapGApps = true;
  doInstallCheck = false;
})
