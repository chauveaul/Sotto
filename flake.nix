{
  description = "Sotto: private, fully local voice dictation";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      lib = nixpkgs.lib;
      forAllSystems =
        f: lib.genAttrs [ "aarch64-linux" "x86_64-linux" ] (system: f nixpkgs.legacyPackages.${system});
      sottoFor = pkgs: self.packages.${pkgs.stdenv.hostPlatform.system}.sotto;
    in
    {
      packages = forAllSystems (pkgs: rec {
        sotto = pkgs.callPackage ./nix/package.nix { };
        # Runs the local LLM on the GPU.
        sotto-vulkan = sotto.override { vulkanSupport = true; };
        default = sotto;
      });

      apps = forAllSystems (pkgs: {
        default = {
          type = "app";
          program = lib.getExe (sottoFor pkgs);
          meta.description = "Private, fully local voice dictation";
        };
      });

      overlays.default = final: _: { sotto = final.callPackage ./nix/package.nix { }; };

      nixosModules.default = import ./nix/nixos-module.nix self;
      homeModules.default = import ./nix/home-manager-module.nix self;

      # `swift build $swiftpmFlags` works in linux/Sotto, and `swift test $swiftpmFlags` in shared.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          inputsFrom = [ (sottoFor pkgs) ];
          packages = [
            pkgs.wayland-scanner
            pkgs.ffmpeg-headless
          ];
          inherit (sottoFor pkgs) swiftpmFlags;
          env = {
            inherit (sottoFor pkgs) SOTTO_SHERPA_PREFIX;
            SOTTO_MODELS_DIR = "${(sottoFor pkgs).sotto-models}";
            SOTTO_LLAMA_LIB = "${(sottoFor pkgs).sotto-llama}/lib/libsotto_llama.so";
          };
        };
      });

      checks = forAllSystems (pkgs: {
        sotto = sottoFor pkgs;
        tests = pkgs.callPackage ./nix/tests.nix { sotto = sottoFor pkgs; };
        desktop = pkgs.callPackage ./nix/desktop-test.nix { sotto = sottoFor pkgs; };
        vm = pkgs.callPackage ./nix/vm-test.nix { inherit self; };
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
