{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.nixthings;
  disabled = lib.subtractLists cfg.allowedKernelModules cfg.disabledKernelModules;
in {
  options.nixthings = {
    disabledKernelModules = lib.mkOption {
      type = with lib.types; listOf str;
      description = ''
        Kernel modules that can never be loaded (`install <module> false` in
        modprobe.d; a blacklist alone does not stop explicit or alias-based
        loads such as TCP_ULP "tls"). These are rarely needed, often reachable
        by unprivileged users through on-demand loading, and have a history of
        local privilege escalations. Unused ones that are already loaded are
        unloaded on activation. Use allowedKernelModules to re-enable one.
      '';
      default = [
        # Crypto/IPsec/AFS modules blocked after earlier CVEs.
        "algif_aead"
        "esp4"
        "esp6"
        "rxrpc"
        # kTLS (CVE-2026-145930 "Dirty Wrap"). OpenSSL falls back to userspace TLS.
        "tls"
        # Rare network protocols, loadable on demand with socket().
        "dccp"
        "sctp"
        "rds"
        "tipc"
        "ax25"
        "netrom"
        "rose"
        "x25"
        "appletalk"
        "atm"
        "can"
        "ieee802154"
        "phonet"
        "llc2"
        # Line discipline with past exploits.
        "n_hdlc"
        # Filesystems we never mount.
        "cramfs"
        "freevxfs"
        "jffs2"
        "hfs"
        "hfsplus"
        "udf"
        # In-kernel SMB server.
        "ksmbd"
      ];
    };
    allowedKernelModules = lib.mkOption {
      type = with lib.types; listOf str;
      default = [];
      example = ["sctp"];
      description = "Modules to remove from disabledKernelModules on this host.";
    };
  };

  config = lib.mkIf (!config.boot.isContainer) {
    boot.extraModprobeConfig =
      lib.concatMapStrings (module: "install ${module} ${pkgs.coreutils}/bin/false\n") disabled;

    # Unload disabled modules that are loaded but unused (refcount 0), e.g. tls
    # loaded before this was deployed. Modules in use stay until reboot.
    system.activationScripts.unloadDisabledKernelModules = lib.stringAfter ["etc"] ''
      while read -r name _ refs _; do
        case " ${lib.concatStringsSep " " disabled} " in
          *" $name "*)
            if [ "$refs" = 0 ]; then
              ${pkgs.kmod}/bin/rmmod "$name" 2>/dev/null && echo "unloaded disabled kernel module $name"
            fi
            ;;
        esac
      done < /proc/modules || true
    '';
  };
}
