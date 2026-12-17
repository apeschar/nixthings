{
  config,
  lib,
  ...
}: let
  cfg = config.nixthings.phpSecurity;
  overlay = import ../lib/php-security-overlay.nix;
in {
  options.nixthings.phpSecurity = {
    enable = lib.mkEnableOption "newer PHP security releases on nixpkgs 26.11 or later";
    containers = lib.mkEnableOption "applying the host's PHP security overlay to declarative NixOS containers";
  };

  config.nixpkgs.overlays = lib.mkIf cfg.enable [overlay];

  # Each container evaluates its own package set. Do not depend on the host
  # configuration when declaring options (that would cause recursion).
  options.containers = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule {
      config = lib.mkIf (cfg.enable && cfg.containers) {
        config.nixpkgs.overlays = [overlay];
      };
    });
  };
}
