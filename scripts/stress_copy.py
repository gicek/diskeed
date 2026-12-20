"""Opt-in copy tests for an explicitly selected mount. Run through make stress."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unicodedata

MIB = 1 << 20
WORKLOADS = {
    "smoke": [0, 1, 4096, 65536],
    "small": [16384] * 128,
    "mixed": [1024] * 64 + [MIB] * 12 + [70 * MIB],
    "many": [16384] * 768,
    "large": [256 * MIB],
}


def fingerprint(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(MIB), b""):
            digest.update(block)
    return digest.digest()


def create(source, sizes):
    source.mkdir()
    for index, size in enumerate(sizes):
        name = "caf\u00e9.bin" if index == 0 else f"file-{index}.bin"
        with (source / name).open("xb") as stream:
            for offset in range(0, size, MIB):
                stream.write(os.urandom(min(MIB, size - offset)))
    return {item.name: fingerprint(item) for item in source.iterdir()}


def check(folder, expected):
    if folder.is_symlink():
        raise RuntimeError("Unexpected link at the destination")
    files = {}
    for entry in folder.iterdir():
        name = unicodedata.normalize("NFC", entry.name)
        # exFAT can list a decomposed name but only open the original spelling.
        item = entry if entry.exists() else folder / name
        if name not in expected or name in files or item.is_symlink() or not item.is_file():
            raise RuntimeError(f"Unexpected item in {folder}")
        files[name] = fingerprint(item)
    if files != expected:
        raise RuntimeError(f"SHA-256 comparison failed in {folder}")


def run(cli, mount, device, stage, sizes):
    if mount.stat().st_dev != device or shutil.disk_usage(mount).free < 2 * 1024**3:
        raise RuntimeError("The mount changed or has less than 2 GiB free")
    with tempfile.TemporaryDirectory(dir="build") as scratch:
        root = Path(scratch).resolve()
        source = root / stage
        if stage == "tree":
            source.mkdir()
            groups = {str(i): create(source / str(i), sizes) for i in range(4)}
        else:
            groups = {"": create(source, sizes)}
        count = sum(map(len, groups.values()))
        env = dict(os.environ, HOME=str(root), CFFIXED_USER_HOME=str(root))
        target = Path(tempfile.mkdtemp(dir=mount, prefix="Diskeed-Test-"))
        identity = target.stat()
        print(f"{stage}: {target}", flush=True)
        for attempt in range(2 if stage == "smoke" else 1):
            if identity.st_dev != device or not os.path.samestat(identity, target.lstat()):
                raise RuntimeError("The test directory changed")
            start = time.monotonic()
            result = subprocess.run([cli, "copy", source, target, "--verify"], env=env,
                                    stdout=subprocess.PIPE, text=True, timeout=600, check=True)
            print(result.stdout, end="")
            print(f"Copy and verification: {time.monotonic() - start:.3f} s", flush=True)
            folder = target / stage
            if folder.is_symlink() or not os.path.samestat(identity, target.lstat()):
                raise RuntimeError("The test directory changed")
            if stage == "tree" and {item.name for item in folder.iterdir()} != set(groups):
                raise RuntimeError("Unexpected directory layout")
            for group, expected in groups.items():
                check(folder / group, expected)
            if attempt and f"{count} skipped," not in result.stdout:
                raise RuntimeError("A repeated copy did not skip all files")
        # Only clean up generated files after a successful comparison. Leave unexpected entries intact.
        folder = target / stage
        if not os.path.samestat(identity, target.lstat()) or folder.is_symlink():
            raise RuntimeError("The test directory changed")
        for group, expected in groups.items():
            child = folder / group
            if child.is_symlink():
                raise RuntimeError("The test directory changed")
            for name in expected:
                item = child / name
                if not item.exists():
                    item = child / unicodedata.normalize("NFD", name)
                item.unlink()
            if group:
                child.rmdir()
        folder.rmdir()
        target.rmdir()
        print(f"{stage}: {count} SHA-256 checks passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cli", type=Path)
    parser.add_argument("mount", type=Path)
    parser.add_argument("--through", choices=[*WORKLOADS, "tree"], default="smoke")
    args = parser.parse_args()
    mount = args.mount.resolve()
    if mount.parent != Path("/Volumes") or not mount.is_mount() or mount.stat().st_dev == Path("/").stat().st_dev:
        parser.error("VOLUME must be a mounted volume directly under /Volumes")
    device = mount.stat().st_dev
    if args.through == "tree":
        run(args.cli.resolve(), mount, device, "tree", [16384] * 32)
        return
    for stage, sizes in WORKLOADS.items():
        run(args.cli.resolve(), mount, device, stage, sizes)
        if stage == args.through:
            break


if __name__ == "__main__":
    main()
