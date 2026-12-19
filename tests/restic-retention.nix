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
  disabled = evaluate {};
  hourly = evaluate {retention.enable = true;};
  daily = evaluate {
    startAt = "daily";
    retention.enable = true;
  };
  inherit (hourly.systemd) services timers;
in
  assert !(disabled.systemd.timers ? restic-forget) && !(disabled.systemd.services ? restic-prune);
  assert hourly.kibo.restic.retention.keepHourly == 48;
  assert daily.kibo.restic.retention.keepHourly == 0;
  assert timers.restic-forget.timerConfig.Persistent && timers.restic-prune.timerConfig.Persistent;
  assert builtins.elem "restic.service" services.restic-forget.after;
  assert builtins.elem "restic.service" services.restic-prune.after;
  assert builtins.elem "restic-forget.service" services.restic-prune.after;
    pkgs.runCommand "restic-retention" {nativeBuildInputs = [hourly.kibo.restic.package pkgs.jq];} ''
      export RESTIC_REPOSITORY=$PWD/repo RESTIC_PASSWORD=test RESTIC_CACHE_DIR=/tmp/cache
      restic init
      mkdir -p /tmp/rpool/{state,other}
      for i in 1 2 3; do
        echo "$i" >/tmp/rpool/state/value
        restic backup --time "2025-01-01 01:0$i:00" /tmp/rpool/state
        echo other >/tmp/rpool/state/value
        restic backup --time "2025-01-01 01:0$i:00" --host other /tmp/rpool/state
        restic backup --time "2025-01-01 01:0$i:00" /tmp/rpool/other
      done
      ( ${services.restic-forget.script} )
      restic snapshots --json | jq -e 'length == 8 and ([.[] | select(.hostname == "other")] | length == 3) and ([.[] | select(.paths == ["/tmp/rpool/other"])] | length == 3)'
      ( ${services.restic-prune.script} )
      restic check --read-data
      restic dump --host "$(uname -n)" --path /tmp/rpool/state latest /tmp/rpool/state/value > restored
      grep -Fx 3 restored
      touch $out
    ''
