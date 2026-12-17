{
  config,
  lib,
  pkgs,
  ...
}: let
  disabledKernelModules = [
    "algif_aead"
    "esp4"
    "esp6"
    "rxrpc"
  ];
in {
  imports = [./memtest.nix];

  systemd.enableEmergencyMode = false;

  # Recover from kernel panics even on hosts without a watchdog device.
  boot.kernel.sysctl."kernel.panic" = lib.mkIf (!config.boot.isContainer) (lib.mkDefault 30);
  systemd.watchdog.runtimeTime = lib.mkIf (!config.boot.isContainer) (lib.mkDefault "120s");

  nix.settings.extra-experimental-features = ["nix-command" "flakes"];

  time.timeZone = "UTC";

  users.mutableUsers = false;

  boot.loader.grub.configurationLimit = 10;
  boot.extraModprobeConfig =
    lib.concatMapStrings
    (module: "install ${module} ${pkgs.coreutils}/bin/false\n")
    disabledKernelModules;
}
