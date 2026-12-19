{
  config,
  pkgs,
  lib,
  ...
}:
with lib; {
  options = {
    kibo.restic = {
      enable = mkOption {
        type = types.bool;
        default = false;
      };

      package = mkOption {
        type = types.package;
        default = pkgs.restic.overrideAttrs (old: {
          patches =
            (old.patches or [])
            ++ lib.optional (builtins.compareVersions old.version "0.17" < 0) (builtins.fetchurl {
              url = "https://github.com/apeschar/restic/commit/c049490ce1d83c6c7c9e579a3ad8668e408d5a30.patch";
              sha256 = "0klb6vzw95awar65hprw4i298ka521sgr0vsa28lddzjq04kh2c8";
            });
        });
      };

      pool = mkOption {
        type = types.str;
        default = "rpool/state";
        description = ''
          ZFS pool to back up
        '';
      };

      secrets = mkOption {
        type = types.path;
        description = ''
          A file which contains environment variable definitions which Restic
          needs to do its magic. Required variables are:

          - RESTIC_REPOSITORY
          - RESTIC_PASSWORD
          - CHECK_UUID
        '';
      };

      excludeFilesystems = mkOption {
        type = types.listOf types.str;
        default = [];
      };

      cacheDataset = mkOption {
        type = types.str;
        default = "rpool/local/restic";
      };

      cacheDirectory = mkOption {
        type = types.path;
        default = "/var/cache/restic";
      };

      excludePatterns = mkOption {
        type = types.listOf types.str;
        default = [];
      };

      retention = {
        enable = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Schedule snapshot removal and repository pruning. Use a dedicated
            repository with recoverable deletes; never grant the host permission
            to permanently delete object versions.
          '';
        };

        keepHourly = mkOption {
          type = types.ints.unsigned;
          default = 48;
          description = "Keep hourly snapshots within this many hours of the latest snapshot. Zero disables hourly retention.";
        };
        keepDaily = mkOption {
          type = types.ints.unsigned;
          default = 14;
        };
        keepWeekly = mkOption {
          type = types.ints.unsigned;
          default = 8;
        };
        keepMonthly = mkOption {
          type = types.ints.unsigned;
          default = 6;
        };
        forgetAt = mkOption {
          type = types.str;
          default = "*-*-* 02:15:00";
        };
        pruneAt = mkOption {
          type = types.str;
          default = "Sun *-*-* 04:15:00";
        };
      };

      startAt = mkOption {
        type = types.str;
        default = "hourly";
      };
    };
  };

  config = let
    cfg = config.kibo.restic;
    excludeFilesystems = [cfg.cacheDataset] ++ cfg.excludeFilesystems;
    inherit (cfg) retention;
    # Lock the shared mount, not PrivateTmp. Wait before creating ZFS clones
    # if a long prune is still running at the next backup interval.
    lock = optionalString retention.enable ''
      exec 9<${escapeShellArg cfg.cacheDirectory}
      ${pkgs.util-linux}/bin/flock 9
    '';
    maintenance = command: args:
      mkIf retention.enable {
        script = ''
          ${lock}
          exec ${lib.escapeShellArgs (["${cfg.package}/bin/restic" "--cache-dir=${cfg.cacheDirectory}" command] ++ args)}
        '';
        after =
          ["restic.service" "restic-prune-cache.service"]
          ++ optional (command == "prune") "restic-forget.service";
        unitConfig.RequiresMountsFor = [cfg.cacheDirectory];
        environment.GOGC = "20";
        serviceConfig = {
          Type = "oneshot";
          EnvironmentFile = cfg.secrets;
          PrivateTmp = true;
          CPUWeight = 50;
        };
        stopIfChanged = false;
        restartIfChanged = false;
      };
    maintenanceTimer = schedule:
      mkIf retention.enable {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = schedule;
          RandomizedDelaySec = "30m";
          Persistent = true;
        };
      };
  in
    mkIf cfg.enable {
      fileSystems.${cfg.cacheDirectory} = {
        fsType = "zfs";
        device = cfg.cacheDataset;
        options = ["noauto" "x-systemd.requires=restic-create-cache.service"];
      };

      systemd.services.restic = let
        inherit (cfg) pool;
        snapshotName = "restic";
        destroySnapshotsScript = pkgs.writeShellScript "restic-destroy-snapshots" ''
          set -euo pipefail
          root=${lib.escapeShellArg pool}
          snapshots=$(zfs list -t snapshot -Ho name "$root")
          while IFS= read -r snapshot; do
            [[ $snapshot =~ @${snapshotName}-[0-9a-f]{16}$ ]] || continue
            # An interrupted pre-upgrade backup can leave clones behind. Only
            # remove exact legacy names with a matching origin in this subtree.
            tag=''${snapshot#*@}
            zpool=''${root%%/*}
            datasets=$(zfs list -H -d 1 -o name,origin "$zpool")
            while IFS=$'\t' read -r clone origin; do
              [[ $origin == "$snapshot" || $origin == "$root/"*"@$tag" ]] || continue
              dataset=''${origin%@*}
              if [[ $clone == "$zpool/restic-clone--''${dataset//\//-}--$tag" ]]; then
                zfs destroy "$clone"
              fi
            done <<< "$datasets"

            # The service namespace releases mounts on exit. Never recursively
            # destroy dependent clones; a busy snapshot may need a short retry.
            tries=30
            until zfs destroy -r "$snapshot"; do
              ((--tries)) || exit 1
              sleep 10
            done
          done <<< "$snapshots"
        '';
        script = pkgs.writeShellScript "restic" ''
          set -euo pipefail

          ${lock}
          ${destroySnapshotsScript}

          snapshotName=${lib.escapeShellArg snapshotName}-$(xxd -l 8 -p /dev/urandom)

          zfs snapshot -r ${lib.escapeShellArg pool}"@$snapshotName"

          ${pkgs.python3}/bin/python3 ${./restic-mount.py} \
            ${lib.escapeShellArg pool} "$snapshotName" ${lib.escapeShellArgs excludeFilesystems}

          cd /tmp

          ${lib.escapeShellArgs ([
              "restic"
              "backup"
              "--host"
              config.networking.hostName
              "--cache-dir=${cfg.cacheDirectory}"
              "--verbose"
              pool
            ]
            ++ builtins.map (path: "--exclude=${lib.optionalString (lib.hasPrefix "/" path) "/tmp"}${path}") cfg.excludePatterns)}
        '';
      in {
        path = with pkgs; [zfs mount util-linux cfg.package unixtools.xxd];
        environment = {
          GOGC = "20";
          # This can be removed at some point in the future
          # when this feature flag is removed from restic.
          RESTIC_FEATURES = "device-id-for-hardlinks=true";
        };
        unitConfig = {
          RequiresMountsFor = [cfg.cacheDirectory];
        };
        serviceConfig = {
          Type = "oneshot";
          PrivateMounts = true;
          PrivateTmp = true;
          EnvironmentFile = cfg.secrets;
          ExecStart = lib.escapeShellArgs ["${pkgs.runitor}/bin/runitor" script];
          ExecStopPost = destroySnapshotsScript;
          MemoryHigh = "8G";
          MemoryMax = "12G";
          MemorySwapMax = 0;
          CPUWeight = 50;
        };
        inherit (cfg) startAt;
        stopIfChanged = false;
        restartIfChanged = false;
      };

      assertions = [
        {
          assertion = config.networking.hostName != "";
          message = "kibo.restic requires a non-empty networking.hostName";
        }
        {
          assertion =
            !retention.enable
            || any (n: n > 0) [
              retention.keepHourly
              retention.keepDaily
              retention.keepWeekly
              retention.keepMonthly
            ];
          message = "kibo.restic.retention requires at least one positive keep count";
        }
      ];

      systemd.timers.restic-forget = maintenanceTimer retention.forgetAt;
      systemd.timers.restic-prune = maintenanceTimer retention.pruneAt;
      systemd.services.restic-forget = maintenance "forget" ([
          "--host"
          config.networking.hostName
          "--path"
          "/tmp/${cfg.pool}"
          "--keep-daily"
          (toString retention.keepDaily)
          "--keep-weekly"
          (toString retention.keepWeekly)
          "--keep-monthly"
          (toString retention.keepMonthly)
        ]
        ++ optionals (retention.keepHourly > 0) ["--keep-within-hourly" "${toString retention.keepHourly}h"]);
      systemd.services.restic-prune = maintenance "prune" [];

      systemd.services.restic-init = {
        unitConfig = {
          RequiresMountsFor = [cfg.cacheDirectory];
        };
        serviceConfig = {
          Type = "oneshot";
          EnvironmentFile = cfg.secrets;
          ExecStart = lib.escapeShellArgs ["${cfg.package}/bin/restic" "init"];
        };
      };

      systemd.services.restic-create-cache = {
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.zfs}/bin/zfs create -pv -o mountpoint=legacy -o refquota=50G ${lib.escapeShellArg cfg.cacheDataset}";
        };
      };

      systemd.services.restic-prune-cache = {
        unitConfig = {
          RequiresMountsFor = [cfg.cacheDirectory];
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.escapeShellArgs ["${pkgs.findutils}/bin/find" cfg.cacheDirectory "-xdev" "-atime" "+7" "-type" "f" "-not" "-name" "*.TAG" "-delete"];
          ProtectSystem = true;
          ReadWritePaths = [cfg.cacheDirectory];
        };
        startAt = "daily";
      };

      environment.systemPackages = [
        cfg.package
        (pkgs.writeShellScriptBin "restic-authenticated" ''
          set -euo pipefail

          set -a
          source /run/secrets/restic
          set +a

          exec ${cfg.package}/bin/restic "$@"
        '')
      ];
    };
}
