"""Assemble a recursive ZFS snapshot inside restic.service's private mounts."""

import stat
import subprocess
import sys
import tempfile
from pathlib import Path


pool, snapshot, *excluded = sys.argv[1:]
root = Path(pool)
work = Path(tempfile.mkdtemp(dir="/tmp"))


def mount(*args):
    subprocess.run(["mount", *args], check=True)


def assemble(dataset):
    target = Path("/tmp") / dataset
    source = f"{dataset}@{snapshot}"
    if not children[dataset]:
        mount("-t", "zfs", "-o", "ro", source, target)
        return

    lower = Path(tempfile.mkdtemp(dir=work))
    mount("-t", "zfs", "-o", "ro", source, lower)

    # Read-only snapshots cannot mkdir missing mount points. Supply only
    # those names from a lower-priority layer, with no writable upper.
    scaffold = None
    for child in children[dataset]:
        relative = child.relative_to(dataset)
        entry = lower
        for name in relative.parts:
            entry /= name
            try:
                mode = entry.lstat().st_mode
            except FileNotFoundError:
                if scaffold is None:
                    scaffold = Path(tempfile.mkdtemp(dir=work))
                (scaffold / relative).mkdir(parents=True)
                break
            # Never follow a symlink out of the snapshot as root.
            if not stat.S_ISDIR(mode):
                raise SystemExit(f"Unsafe snapshot mount point: {child}")

    if scaffold is None:
        mount("--bind", lower, target)
    else:
        # Preserve regular-file inode numbers for Restic's parent comparison.
        options = f"ro,xino=off,lowerdir={lower}:{scaffold}"
        mount("-t", "overlay", "overlay", "-o", options, target)

    for child in children[dataset]:
        assemble(child)


# Dataset paths need not correspond to live mount points. Exclusions are
# exact: attach included descendants to their nearest included ancestor.
datasets = subprocess.check_output(
    ["zfs", "list", "-H", "-o", "name", "-r", pool], text=True
).splitlines()
children = {
    Path(name): []
    for name in datasets
    if name not in excluded and "/restic-clone--" not in name
}
if root not in children:
    raise SystemExit(f"Missing backup root: {pool}")
for dataset in children:
    if dataset == root:
        continue
    if {"..", ".zfs"}.intersection(dataset.relative_to(root).parts):
        raise SystemExit(f"Invalid snapshot mount point: {dataset}")
    parent = next(p for p in dataset.parents if p in children)
    children[parent].append(dataset)

(Path("/tmp") / root).mkdir(parents=True)
assemble(root)
