{
  pkgs,
  nixpkgs,
  system,
}: let
  evaluate = settings:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        ../modules/restic.nix
        {
          networking.hostName = "backup-test";
          kibo.restic =
            {
              enable = true;
              secrets = "/run/secrets/restic";
              cacheDirectory = "/tmp/cache";
            }
            // settings;
        }
      ];
    }).config;
  disabled = evaluate {retention.enable = false;};
  hourly = evaluate {};
  daily = evaluate {startAt = "daily";};
  inherit (hourly.systemd) services timers;
in
  assert !(disabled.systemd.timers ? restic-forget) && !(disabled.systemd.services ? restic-prune);
  assert hourly.kibo.restic.retention.keepHourly == 48;
  assert daily.systemd.services.restic-forget.script == services.restic-forget.script;
  assert pkgs.lib.hasInfix (pkgs.lib.escapeShellArgs ["--keep-within-hourly" "48h"]) services.restic-forget.script;
  assert timers.restic-forget.timerConfig.Persistent && timers.restic-prune.timerConfig.Persistent;
  assert builtins.elem "restic.service" services.restic-forget.after;
  assert builtins.elem "restic.service" services.restic-prune.after;
  assert builtins.elem "restic-forget.service" services.restic-prune.after;
    pkgs.runCommand "restic-retention" {nativeBuildInputs = [hourly.kibo.restic.package pkgs.jq];} ''
      export RESTIC_REPOSITORY=$PWD/repo RESTIC_PASSWORD=test RESTIC_CACHE_DIR=/tmp/cache
      restic init
      mkdir -p /tmp/rpool/{state,other}
      # Outside the 48h window, the middle hour should not survive daily retention.
      for hour in 01 02 03; do
        restic backup --time "2024-12-27 $hour:00:00" --host backup-test /tmp/rpool/state
      done
      for i in 1 2 3; do
        echo "$i" >/tmp/rpool/state/value
        restic backup --time "2025-01-01 01:0$i:00" --host backup-test /tmp/rpool/state
        echo other >/tmp/rpool/state/value
        restic backup --time "2025-01-01 01:0$i:00" --host other /tmp/rpool/state
        restic backup --time "2025-01-01 01:0$i:00" --host backup-test /tmp/rpool/other
      done
      ( ${services.restic-forget.script} )
      restic snapshots --json | jq -e 'length == 9 and (all(.[]; .time | startswith("2024-12-27T02:") | not)) and ([.[] | select(.hostname == "other")] | length == 3) and ([.[] | select(.paths == ["/tmp/rpool/other"])] | length == 3)'
      ( ${services.restic-prune.script} )
      restic check --read-data
      restic dump --host backup-test --path /tmp/rpool/state latest /tmp/rpool/state/value > restored
      grep -Fx 3 restored
      touch $out
    ''
