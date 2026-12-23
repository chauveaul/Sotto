self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.sotto;
in
{
  options.programs.sotto = {
    enable = lib.mkEnableOption "Sotto, private and fully local voice dictation";
    vulkan = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Run Smart cleanup and Select-to-Rewrite on the graphics card, through Vulkan.";
    };
    package = lib.mkOption {
      type = lib.types.package;
      default =
        self.packages.${pkgs.stdenv.hostPlatform.system}.${if cfg.vulkan then "sotto-vulkan" else "sotto"};
      defaultText = lib.literalExpression "sotto.packages.\${system}.sotto";
      description = "The Sotto package to use. Replaces the choice made by `vulkan`.";
    };
    startAtLogin = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Start Sotto with the graphical session, cut off from the network.
        When off, it can still be turned on in Sotto's Settings.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];
    systemd.user.services.sotto = lib.mkIf cfg.startAtLogin (import ./service.nix cfg.package);
  };
}
