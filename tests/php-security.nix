# Test with the consumer's nixpkgs (26.11+), not nixthings' older flake pin:
# nix-build tests/php-security.nix --arg nixpkgs /path/to/nixpkgs --no-out-link
{nixpkgs, system ? builtins.currentSystem}: let
  lib = import (nixpkgs + "/lib");
  pins = lib.importJSON ../php-security.json;
  base = import nixpkgs {inherit system;};
  machine = enable: containers: import (nixpkgs + "/nixos/lib/eval-config.nix") {
    inherit system;
    modules = [
      ../modules/php-security.nix
      {
        nixthings.phpSecurity = {inherit enable containers;};
        containers.guest.config = {pkgs, ...}: {
          environment.variables.TEST_PHP = pkgs.php.version;
        };
      }
    ];
  };
  guest = host: host.config.containers.guest.config.environment.variables.TEST_PHP;
  enabled = machine true true;
  pkgs = enabled.pkgs;
in
  assert (machine false false).pkgs.php.drvPath == base.php.drvPath;
  assert guest (machine false true) == base.php.version;
  assert guest (machine true false) == base.php.version;
  assert guest enabled == pkgs.php.version;
    lib.mapAttrs' (minor: pin: let
      name = "php${lib.replaceStrings ["."] [""] minor}";
      php = pkgs.${name};
      expected = if lib.versionOlder base.${name}.version pin.version then pin.version else base.${name}.version;
    in
      assert php.version == expected;
        lib.nameValuePair name (pkgs.runCommand "check-${name}" {} ''
          test "$(${php}/bin/php -r 'echo PHP_VERSION;')" = '${expected}'
          ${php}/bin/php -r 'exit(extension_loaded("fileinfo") ? 0 : 1);'
          touch "$out"
        '')) pins
