self:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.sotto;
  service = import ./service.nix cfg.package;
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
        When off, users can still turn it on in Sotto's Settings.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];

    systemd.user.services.sotto = lib.mkIf cfg.startAtLogin {
      description = service.Unit.Description;
      partOf = service.Unit.PartOf;
      after = service.Unit.After;
      wantedBy = service.Install.WantedBy;
      serviceConfig = service.Service;
      # Changing the configuration shouldn't cut off a dictation.
      restartIfChanged = false;
      # The unit's own short PATH would hide the user's programs.
      enableDefaultPath = false;
    };

    # The microphone.
    services.pipewire.enable = lib.mkDefault true;
    # Password fields and selected text in Qt apps and Firefox.
    services.gnome.at-spi2-core.enable = lib.mkDefault true;
  };
}
