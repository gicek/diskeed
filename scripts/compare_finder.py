#!/usr/bin/python3
"""Compares the copy speed of Finder and Diskeed. The README shows results of this script.

    scripts/compare_finder.py <diskeed-cli of a release build> <volume> [runs]

Finder and Diskeed copy the same files from the startup disk to the volume, in turns. The time ends when the data is on
the disk, so a synchronization is part of it. Every copy is compared with its source and then deleted. An SSD can still be
slower after many small files, so look at the single runs as well. The test files are in a temporary folder on each disk,
which is removed afterwards. macOS asks once whether the terminal may control Finder.
"""
import filecmp
import os
import pathlib
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

KB, MB = 1000, 1_000_000
WORKLOADS = {
    "small": [(5000, 16 * KB)],
    "mixed": [(2000, 50 * KB), (200, 5 * MB), (1, 1000 * MB)],
    "large": [(1, 3000 * MB)],
}
PAUSE = 8  # Seconds between two copies, so that the disk can settle


def create(folder, files):
    number = 0
    for count, size in files:
        for _ in range(count):
            path = folder / f"folder {number // 100}" / f"file {number}.bin"
            path.parent.mkdir(parents=True, exist_ok=True)
            with open(path, "wb") as f:
                for start in range(0, size, 8 * MB):
                    f.write(os.urandom(min(8 * MB, size - start)))
            number += 1


def finder(source, target, _):
    script = """on run {sourcePath, targetPath}
        set sourceItem to POSIX file sourcePath as alias
        set targetFolder to POSIX file targetPath as alias
        with timeout of 3600 seconds
            tell application "Finder" to duplicate sourceItem to targetFolder
        end timeout
    end run"""
    subprocess.run(["osascript", "-e", script, str(source), str(target)], check=True, stdout=subprocess.DEVNULL)


def diskeed(source, target, cli):
    subprocess.run([cli, "copy", str(source), str(target)], check=True, stdout=subprocess.DEVNULL)


def verify(source, copy):
    for path in source.rglob("*"):
        if path.is_file() and not filecmp.cmp(path, copy / path.relative_to(source), shallow=False):
            sys.exit(f"error: {path.name} differs")


def main():
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    cli, volume = sys.argv[1], sys.argv[2]
    runs = int(sys.argv[3]) if len(sys.argv) == 4 else 5
    with tempfile.TemporaryDirectory(prefix="diskeed-compare-") as a, \
            tempfile.TemporaryDirectory(prefix="diskeed-compare-", dir=volume) as b:
        for name, files in WORKLOADS.items():
            source = pathlib.Path(a).resolve() / name
            create(source, files)
            size = sum(count * size for count, size in files)
            times = {finder: [], diskeed: []}
            for run in range(runs):
                # Takes turns at going first.
                for copy in (finder, diskeed) if run % 2 == 0 else (diskeed, finder):
                    target = pathlib.Path(b) / f"{name} {copy.__name__} {run}"
                    target.mkdir()
                    subprocess.run(["sync"], check=True)
                    time.sleep(PAUSE)
                    start = time.monotonic()
                    copy(source, target, cli)
                    subprocess.run(["sync"], check=True)
                    times[copy].append(time.monotonic() - start)
                    verify(source, target / name)
                    # Small files that stay on the disk can slow down the copies that follow.
                    shutil.rmtree(target, ignore_errors=True)
            for copy, values in times.items():
                median = statistics.median(values)
                print(f"{name:6} {copy.__name__:8} median {median:6.2f} s  {size / median / MB:6.0f} MB/s  "
                      f"runs {' '.join(f'{v:.2f}' for v in values)}", flush=True)


main()
