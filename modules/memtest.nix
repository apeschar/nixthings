{
  config,
  lib,
  ...
}: let
  passes = config.nixthings.memtestPasses;
in {
  options.nixthings.memtestPasses = lib.mkOption {
    type = lib.types.ints.unsigned;
    default = 2;
    description = ''
      Early Linux memory test passes on hosts with CONFIG_MEMTEST.
      Two passes test all ones and then zeroes. Set to 0 to disable.
    '';
  };

  config.boot.kernelParams = lib.mkIf (!config.boot.isContainer && passes > 0) [
    "memtest=${toString passes}"
  ];
}
