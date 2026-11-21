"""Pack a built browser host into a deterministic ``.tar.zst`` bundle and record its checksum.

Called by ``build-bundle.sh``. Writes ``omnigent-browser-host-<version>-<platform>.tar.zst``,
a ``.sha256`` beside it, and merges the bundle into ``manifest.json`` (the shape of
``omnigent/runner/browser_provisioning/host_release.json``). Entries are sorted, owned by
uid 0, and dated ``SOURCE_DATE_EPOCH`` (default 0), so equal inputs give equal bytes.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import stat
import sys
import tarfile
from collections.abc import Iterator
from pathlib import Path

import zstandard

_HOST = "omnigent-browser-host"
# On macOS the helper apps are already inside the main app; only these ship.
_MAC_TOP_LEVEL = (_HOST, f"{_HOST}.app")
_ZSTD_LEVEL = 19


def _members(host_dir: Path, platform: str) -> Iterator[Path]:
    """Files, directories and symlinks to pack, relative to *host_dir*, sorted."""
    tops = (
        [host_dir / name for name in _MAC_TOP_LEVEL]
        if platform.startswith("darwin")
        else sorted(host_dir.iterdir())
    )
    for top in tops:
        if not top.exists() and not top.is_symlink():
            raise SystemExit(f"package_bundle: {top} is missing")
        yield top.relative_to(host_dir)
        if top.is_dir() and not top.is_symlink():
            for root, dirs, files in os.walk(top):
                dirs.sort()
                for name in sorted([*dirs, *files]):
                    yield (Path(root) / name).relative_to(host_dir)


def _tar_info(path: Path, name: str, mtime: int) -> tarfile.TarInfo:
    info = tarfile.TarInfo(name)
    info.mtime = mtime
    info.uid = info.gid = 0
    info.uname = info.gname = ""
    mode = path.lstat().st_mode
    if stat.S_ISLNK(mode):
        info.type = tarfile.SYMTYPE
        info.linkname = os.readlink(path)
        info.mode = 0o777
    elif stat.S_ISDIR(mode):
        info.type = tarfile.DIRTYPE
        info.mode = 0o755
    else:
        info.size = path.stat().st_size
        info.mode = 0o755 if mode & stat.S_IXUSR else 0o644
    return info


def pack(host_dir: Path, platform: str, bundle_json: bytes, archive: Path) -> None:
    """Write the bundle archive for *host_dir* with *bundle_json* at its root."""
    mtime = int(os.environ.get("SOURCE_DATE_EPOCH", "0"))
    compressor = zstandard.ZstdCompressor(level=_ZSTD_LEVEL, threads=-1)
    partial = archive.with_name(archive.name + ".partial")
    with (
        partial.open("wb") as raw,
        compressor.stream_writer(raw) as stream,
        tarfile.open(fileobj=stream, mode="w|", format=tarfile.PAX_FORMAT) as tar,
    ):
        manifest = tarfile.TarInfo("bundle.json")
        manifest.size, manifest.mtime, manifest.mode = len(bundle_json), mtime, 0o644
        tar.addfile(manifest, io.BytesIO(bundle_json))
        for relative in _members(host_dir, platform):
            path = host_dir / relative
            info = _tar_info(path, relative.as_posix(), mtime)
            if info.isreg():
                with path.open("rb") as handle:
                    tar.addfile(info, handle)
            else:
                tar.addfile(info)
    partial.replace(archive)


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def main(argv: list[str] | None = None) -> int:
    """Pack, checksum and record one platform's bundle; print the manifest path."""
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--host-dir", type=Path, required=True)
    parser.add_argument("--platform", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--cef-version", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)

    file_name = f"{_HOST}-{args.version}-{args.platform}.tar.zst"
    archive = args.out / file_name
    bundle_json = (
        json.dumps(
            {
                "name": _HOST,
                "version": args.version,
                "platform": args.platform,
                "cef_version": args.cef_version,
                "commit": args.commit,
            },
            indent=2,
            sort_keys=True,
        )
        + "\n"
    ).encode()
    pack(args.host_dir, args.platform, bundle_json, archive)
    sha256 = _sha256(archive)
    (args.out / f"{file_name}.sha256").write_text(f"{sha256}  {file_name}\n", encoding="utf-8")

    manifest_path = args.out / "manifest.json"
    manifest: dict[str, object] = {}
    if manifest_path.exists():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    bundles = manifest.get("bundles") if manifest.get("version") == args.version else None
    merged = dict(bundles) if isinstance(bundles, dict) else {}
    merged[args.platform] = {"file": file_name, "sha256": sha256, "size": archive.stat().st_size}
    manifest = {
        "version": args.version,
        "cef_version": args.cef_version,
        "release_url": "",
        "bundles": dict(sorted(merged.items())),
    }
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(
        f"package_bundle: {file_name} {archive.stat().st_size} bytes sha256 {sha256}",
        file=sys.stderr,
    )
    print(manifest_path)
    return 0


if __name__ == "__main__":
    sys.exit(main())
