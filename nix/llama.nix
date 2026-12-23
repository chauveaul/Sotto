# libsotto_llama: the local LLM for Smart cleanup and Select-to-Rewrite.
{
  lib,
  stdenv,
  fetchFromGitHub,
  cmake,
  ninja,
  shaderc,
  spirv-headers,
  vulkan-headers,
  vulkan-loader,
  # GPU acceleration. The processor is used when there is no usable GPU.
  vulkanSupport ? false,
}:
stdenv.mkDerivation {
  pname = "sotto-llama";
  version = "0-unstable-2026-12-04";

  # Also in scripts/fetch-deps.sh and scripts/fetch-macos-deps.sh. CI checks that they match.
  llama = fetchFromGitHub {
    owner = "ggml-org";
    repo = "llama.cpp";
    rev = "66f43d51f11f5e5300e3195a4e96add8fd359e2e";
    hash = "sha256-b6slZ7GcAy4kkyrP1JfAhiBuUIvExqgK7j2ZiVC9jQg=";
  };
  src = ../shared/Native;

  nativeBuildInputs = [
    cmake
    ninja
  ]
  ++ lib.optional vulkanSupport shaderc;
  buildInputs = lib.optionals vulkanSupport [
    spirv-headers
    vulkan-headers
    vulkan-loader
  ];

  # The build writes next to its sources.
  preConfigure = ''
    cp -r $llama llama.cpp
    chmod -R u+w llama.cpp
    cmakeFlagsArray+=("-DLLAMA_DIR=$PWD/llama.cpp")
  '';
  cmakeFlags = [
    (lib.cmakeBool "SOTTO_VULKAN" vulkanSupport)
    (lib.cmakeFeature "LLAMA_BUILD_NUMBER" "0")
    (lib.cmakeFeature "LLAMA_BUILD_COMMIT" "66f43d5")
  ];
  # The backends get installed as programs, but have to be next to the library.
  postInstall = ''
    mv $out/bin/libggml-*.so $out/lib/
    rm -r "''${out:?}"/bin "''${out:?}"/include "''${out:?}"/lib/cmake "''${out:?}"/lib/pkgconfig
  '';
  doInstallCheck = true;
  installCheckPhase = ''
    ls $out/lib/libggml-cpu-*.so
    if ldd $out/lib/*.so | grep "not found"; then exit 1; fi
  '';

  meta = {
    description = "llama.cpp behind the small interface Sotto uses";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
