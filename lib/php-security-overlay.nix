# Re-evaluate nixpkgs' PHP interpreter definitions with newer sources so
# buildEnv and bundled extensions all use the same PHP version.
final: prev: let
  inherit (prev) lib;
  releases = lib.importJSON ../php-security.json;
  newer = version: let
    release = releases.${lib.versions.majorMinor version} or null;
  in
    release != null && lib.versionOlder version release.version;

  # Keep tests that nixpkgs patches itself with substituteInPlace --replace-fail.
  phpPackages = builtins.readFile (prev.path + "/pkgs/top-level/php-packages.nix");
  brokenTests = lib.filter (test: !lib.hasInfix (baseNameOf test) phpPackages) [
    # php-cgi -n does not load the shared filter/session extensions.
    "ext/filter/tests/oom_filter_default_encoded.phpt"
    "ext/filter/tests/oom_filter_input.phpt"
    "ext/filter/tests/oom_filter_input_array.phpt"
    "ext/session/tests/rfc1867_incomplete_class_reserved_props.phpt"
    "ext/session/tests/rfc1867_no_user_code.phpt"
    # Invalid UTF-8 filename warning test fails in standalone fileinfo builds
    # (8.4.29 and 8.5.14). Recheck on the next release.
    "ext/fileinfo/tests/bug68996.phpt"
  ];
  patched = final.callPackage (prev.path + "/pkgs/development/interpreters/php") {
    callPackage = fn: args:
      final.callPackage fn (args
        // lib.optionalAttrs (args ? version && newer args.version) (
          let
            release = releases.${lib.versions.majorMinor args.version};
          in {
            inherit (release) version hash;
            phpSrc = final.applyPatches {
              name = "php-${release.version}-src";
              src = final.fetchurl {
                url = "https://www.php.net/distributions/php-${release.version}.tar.bz2";
                inherit (release) hash;
              };
              postPatch = "rm -f ${lib.escapeShellArgs brokenTests}";
            };
          }
        ));
  };
  # Overlay keys must be independent of prev. Extend only interpreter
  # definitions nixpkgs actually ships, not aliases for removed versions.
  names = map (minor: "php${lib.replaceStrings ["."] [""] minor}") (builtins.attrNames releases);
in
  lib.genAttrs names (name: let
    package = prev.${name};
  in
    if (builtins.tryEval package.version).success && newer package.version
    then patched.${name}
    else package)
