{
  name = "restic-snapshots";
  nodes.machine = {pkgs, ...}: {
    imports = [../modules/restic.nix];
    networking.hostId = "12345678";
    boot.supportedFilesystems = ["zfs"];
    virtualisation.memorySize = 2048;
    virtualisation.emptyDiskImages = [1024];
    environment.systemPackages = [pkgs.jq pkgs.attr];

    kibo.restic = {
      enable = true;
      secrets = "/etc/restic-env";
      startAt = "";
      package = pkgs.writeShellScriptBin "restic" ''
        set -eu
        if [[ $1 == backup ]]; then
          source=$(findmnt -rn -o SOURCE -M /tmp/rpool/state/group/db)
          [[ $source == rpool/state/group/db@restic-* ]]
          if [[ -e /run/pause-backup ]]; then
            touch /run/mounted
            exec sleep infinity
          fi
        fi
        exec ${pkgs.restic}/bin/restic "$@"
      '';
      excludeFilesystems = ["rpool/state/skip"];
      excludePatterns = ["/rpool/state/group/db/excluded"];
    };
    environment.etc."restic-env".text = ''
      RESTIC_REPOSITORY=/repo
      RESTIC_PASSWORD=test
      CHECK_UUID=00000000-0000-4000-8000-000000000001
      HC_API_URL=http://127.0.0.1:8080
    '';
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed(
        "zpool create -m none rpool /dev/vdb",
        "zfs create -o mountpoint=legacy rpool/state",
        "zfs create -o mountpoint=none rpool/state/group",
        "zfs create -o mountpoint=legacy rpool/state/group/db",
        "zfs create rpool/state/skip",
        "mkdir /parent /db",
        "mount -t zfs rpool/state /parent",
        "mount -t zfs rpool/state/group/db /db",
        "echo parent > /parent/data",
        "echo child > /db/data",
        "ln /db/data /db/link",
        "setfattr -n user.test -v works /db/data",
        "touch /db/excluded",
        "umount /parent",
        "zfs snapshot -r rpool/state@restic-0123456789abcdef",
        "zfs clone -o mountpoint=legacy rpool/state/group/db@restic-0123456789abcdef "
        "rpool/restic-clone--rpool-state-group-db--restic-0123456789abcdef",
        "zfs snapshot rpool/state@restic-keep",
        # The VM replaces fileSystems, including the module's noauto cache mount.
        "systemctl start restic-create-cache",
        "mkdir -p /var/cache/restic",
        "mount -t zfs rpool/local/restic /var/cache/restic",
        "systemctl start restic-init",
        "systemctl start restic",
        "systemctl start restic",
    )
    machine.succeed(
        "test $(zfs list -rHt snapshot -o name rpool/state) = rpool/state@restic-keep",
        "! zfs list -rHo name rpool | grep restic-clone",
        "echo changed > /db/data",
        "set -a; source /etc/restic-env; restic snapshots --json | jq -e 'length == 2 and "
        "all(.[]; .paths == [\"/tmp/rpool/state\"]) and .[1].parent == .[0].id and "
        ".[1].summary.files_unmodified == 3'",
        "set -a; source /etc/restic-env; restic restore latest --target /restore --verify",
        "grep -Fx parent /restore/rpool/state/data",
        "grep -Fx child /restore/rpool/state/group/db/data",
        "test /restore/rpool/state/group/db/data -ef /restore/rpool/state/group/db/link",
        "getfattr --only-values -n user.test /restore/rpool/state/group/db/data | grep -Fx works",
        "test ! -e /restore/rpool/state/group/db/excluded",
        "test ! -e /restore/rpool/state/skip",
    )
    # Kill the service with the full snapshot hierarchy still mounted.
    machine.succeed("touch /run/pause-backup", "systemctl start --no-block restic")
    machine.wait_until_succeeds("test -e /run/mounted", timeout=30)
    machine.succeed("systemctl kill --kill-whom=main -s KILL restic", "rm /run/pause-backup")
    machine.wait_until_succeeds("systemctl is-failed restic")
    machine.succeed("test $(zfs list -rHt snapshot -o name rpool/state) = rpool/state@restic-keep")
    # Never follow a symlink out of the parent snapshot to mount a child.
    machine.succeed("mount -t zfs rpool/state /parent", "ln -s /etc /parent/group")
    machine.fail("systemctl start restic")
    machine.succeed("test $(zfs list -rHt snapshot -o name rpool/state) = rpool/state@restic-keep")
  '';
}
