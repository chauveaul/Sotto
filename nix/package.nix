# Sotto for Linux.
{
  lib,
  stdenv,
  callPackage,
  swift,
  swiftpm,
  swiftPackages,
  pkg-config,
  wrapGAppsHook4,
  desktop-file-utils,
  adwaita-icon-theme,
  at-spi2-core,
  bzip2,
  ffmpeg-headless,
  glib,
  gnutar,
  gtk4,
  gtk4-layer-shell,
  libadwaita,
  libxkbcommon,
  pipewire,
  sherpa-onnx,
  wayland,
  # Smart cleanup and Select-to-Rewrite. Without it everything else still works.
  llmSupport ? true,
  vulkanSupport ? false,
  sotto-llama ? callPackage ./llama.nix { inherit vulkanSupport; },
  sotto-models ? callPackage ./models.nix { },
}:
let
  # The Android build names the version for all platforms.
  gradle = builtins.readFile ../app/build.gradle.kts;
  version = builtins.head (builtins.match ".*versionName = \"([^\"]+)\".*" gradle);
  asn1 = "${lib.getLib swiftPackages.swift-asn1}/lib";
in
stdenv.mkDerivation (finalAttrs: {
  pname = "sotto";
  inherit version;

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../linux/Sotto/Package.swift
      ../linux/Sotto/Sources
      ../linux/Sotto/data
      ../shared/Package.swift
      ../shared/Sources
      ../shared/Tests
      ../fastlane/metadata/android/en-US/images/icon.png
      ../LICENSE
    ];
  };
  sourceRoot = "${finalAttrs.src.name}/linux/Sotto";
  # SwiftPM writes next to the shared package too.
  postUnpack = "chmod -R u+w ${finalAttrs.src.name}";

  strictDeps = true;
  nativeBuildInputs = [
    swift
    swiftpm
    pkg-config
    wrapGAppsHook4
    desktop-file-utils
  ];
  buildInputs = [
    swiftPackages.swift-crypto
    swiftPackages.swift-asn1
    adwaita-icon-theme
    at-spi2-core
    glib
    gtk4
    gtk4-layer-shell
    libadwaita
    libxkbcommon
    pipewire
    sherpa-onnx
    wayland
  ];

  env.SOTTO_SHERPA_PREFIX = "${sherpa-onnx}";
  # swift-crypto needs swift-asn1 but doesn't link it itself.
  swiftpmFlags = [
    "-Xlinker"
    "--no-as-needed"
    "-Xlinker"
    "-L${asn1}"
    "-Xlinker"
    "-rpath"
    "-Xlinker"
    asn1
    "-Xlinker"
    "-lSwiftASN1"
    "-Xlinker"
    "--as-needed"
  ];

  installPhase = ''
    runHook preInstall
    install -Dm755 "$(swiftpmBinPath)/sotto" $out/bin/sotto
    install -Dm644 data/dev.chauveau.sotto.desktop -t $out/share/applications
    install -Dm644 data/dev.chauveau.sotto.xml -t $out/share/mime/packages
    install -Dm644 ../../fastlane/metadata/android/en-US/images/icon.png \
      $out/share/icons/hicolor/512x512/apps/dev.chauveau.sotto.png
    install -Dm644 ../../LICENSE -t $out/share/licenses/sotto
    runHook postInstall
  '';

  preFixup = ''
    gappsWrapperArgs+=(
      --prefix XDG_DATA_DIRS : ${adwaita-icon-theme}/share
      --set-default SOTTO_MODELS_DIR ${sotto-models}
      --set SOTTO_FFMPEG ${lib.getExe ffmpeg-headless}
      --set SOTTO_VERSION ${version}
      --set SOTTO_EXECUTABLE $out/bin/sotto
      --suffix PATH : ${
        lib.makeBinPath [
          gnutar
          bzip2
        ]
      }
      ${lib.optionalString llmSupport "--set-default SOTTO_LLAMA_LIB ${sotto-llama}/lib/libsotto_llama.so"}
    )
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    desktop-file-validate $out/share/applications/*.desktop
    [ "$($out/bin/sotto --version)" = "sotto ${version}" ]
    runHook postInstallCheck
  '';

  passthru = { inherit sotto-llama sotto-models; };
  meta = {
    description = "Private, fully local voice dictation";
    homepage = "https://github.com/chauveaul/Sotto";
    license = lib.licenses.gpl3Only;
    mainProgram = "sotto";
    platforms = [
      "aarch64-linux"
      "x86_64-linux"
    ];
  };
})
