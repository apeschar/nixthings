{
  config,
  lib,
  pkgs,
  ...
}: {
  imports = [./memtest.nix ./kernel-modules.nix];

  systemd.enableEmergencyMode = false;

  # Recover from kernel panics even on hosts without a watchdog device.
  boot.kernel.sysctl."kernel.panic" = lib.mkIf (!config.boot.isContainer) (lib.mkDefault 30);
  systemd.watchdog.runtimeTime = lib.mkIf (!config.boot.isContainer) (lib.mkDefault "120s");

  nix.settings.extra-experimental-features = ["nix-command" "flakes"];

  time.timeZone = "UTC";

  users.mutableUsers = false;

  boot.loader.grub.configurationLimit = 10;}
