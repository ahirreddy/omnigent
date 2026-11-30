"""Pack a built browser host into a deterministic ``.tar.zst`` bundle and record its checksum.

Called by ``build-bundle.sh``. Writes ``omnigent-browser-host-<version>-<platform>.tar.zst``,
a ``.sha256`` beside it, and merges the bundle into ``manifest.json`` (the shape of
``omnigent/runner/browser_provisioning/host_release.json``). Entries are sorted, owned by
uid 0, and dated ``SOURCE_DATE_EPOCH`` (default 0), so equal inputs give equal bytes.

Every bundle carries the license notices in :data:`REQUIRED_NOTICES` under ``licenses/``
(``--notice NAME=PATH``); packing fails without one. No member may be an x264 build: the
encoder is a system package the bundle never ships. A Linux bundle's ELF files may need no
glibc newer than ``--max-glibc`` (default :data:`DEFAULT_MAX_GLIBC`, CEF's own floor is lower),
so runners on older distributions can start the host.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import plistlib
import re
import stat
import subprocess
import sys
import tarfile
from collections.abc import Iterator
from pathlib import Path

import zstandard

_HOST = "omnigent-browser-host"
# On macOS the helper apps are already inside the main app; only these ship.
_MAC_TOP_LEVEL = (_HOST, f"{_HOST}.app")
_ZSTD_LEVEL = 19
_NOTICES_DIR = "licenses"
# Omnigent's license, CEF's, Chromium's third-party credits, and libjpeg-turbo's (linked in).
REQUIRED_NOTICES = (
    "omnigent-LICENSE.txt",
    "omnigent-NOTICE.txt",
    "cef-LICENSE.txt",
    "chromium-CREDITS.html",
    "libjpeg-turbo-LICENSE.txt",
)
_X264 = re.compile(r"x264", re.IGNORECASE)
# Debian 11 and Ubuntu 20.04; Ubuntu 22.04, Debian 12 and RHEL 9 runners have newer.
DEFAULT_MAX_GLIBC = "2.31"
# ``objdump -T`` marks what a file imports *UND*, with the version it needs: (GLIBC_2.34).
_GLIBC_IMPORT = re.compile(r"\*UND\*.*?\bGLIBC_(\d+(?:\.\d+)+)")


def notices_from_args(values: list[str]) -> dict[str, Path]:
    """``NAME=PATH`` arguments as a name-to-file map holding exactly :data:`REQUIRED_NOTICES`.

    :raises SystemExit: When a notice is missing, unknown, repeated, or not a non-empty file.
    """
    notices: dict[str, Path] = {}
    for value in values:
        name, separator, path = value.partition("=")
        if not separator or not name or not path:
            raise SystemExit(f"package_bundle: --notice {value!r} is not NAME=PATH")
        if name not in REQUIRED_NOTICES:
            raise SystemExit(f"package_bundle: unknown notice {name!r}")
        if name in notices:
            raise SystemExit(f"package_bundle: notice {name!r} is given twice")
        notices[name] = Path(path)
    missing = [name for name in REQUIRED_NOTICES if name not in notices]
    if missing:
        raise SystemExit(f"package_bundle: missing license notices: {', '.join(missing)}")
    for name, path in notices.items():
        if not path.is_file() or path.stat().st_size == 0:
            raise SystemExit(f"package_bundle: notice {name} ({path}) is missing or empty")
    return notices


def _version(text: str) -> tuple[int, ...]:
    return tuple(int(part) for part in text.split("."))


def _dynamic_symbols(path: Path) -> str:
    """``objdump -T`` of *path*."""
    try:
        completed = subprocess.run(
            ["objdump", "-T", str(path)], capture_output=True, text=True, check=True
        )
    except (OSError, subprocess.CalledProcessError) as exc:
        raise SystemExit(f"package_bundle: objdump -T {path} failed: {exc}") from exc
    return completed.stdout


def check_glibc_floor(host_dir: Path, platform: str, max_glibc: str) -> None:
    """Fail when an ELF file of a Linux bundle needs a glibc newer than *max_glibc*.

    :raises SystemExit: Naming each file and the newest ``GLIBC_`` version it needs.
    """
    if not platform.startswith("linux"):
        return
    too_new: list[str] = []
    for relative in _members(host_dir, platform):
        path = host_dir / relative
        if path.is_symlink() or not path.is_file():
            continue
        with path.open("rb") as handle:
            if handle.read(4) != b"\x7fELF":
                continue
        needed = [_version(found) for found in _GLIBC_IMPORT.findall(_dynamic_symbols(path))]
        newest = max(needed, default=None)
        if newest is not None and newest > _version(max_glibc):
            too_new.append(f"{relative} needs GLIBC_{'.'.join(map(str, newest))}")
    if too_new:
        raise SystemExit(
            f"package_bundle: above the glibc floor {max_glibc}: {', '.join(too_new)}. Build on "
            "an older base: build-bundle.sh --container"
        )


def _check_macos_binary(path: Path, minimum: str) -> None:
    """Check every arm64 object in an archive, or the arm64 slice of a linked image."""
    try:
        output = subprocess.run(
            ["xcrun", "llvm-objdump", "--macho", "--arch=arm64", "--private-headers", str(path)],
            capture_output=True,
            text=True,
            check=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError) as exc:
        raise SystemExit(f"package_bundle: cannot inspect {path}: {exc}") from exc

    # llvm-objdump prints a separate file(member): heading for every object in a static archive.
    objects = re.split(r"^(\S[^\n]*):\n", output, flags=re.MULTILINE)
    if len(objects) == 1:
        raise SystemExit(f"package_bundle: no arm64 Mach-O objects in {path}")
    for name, commands in zip(objects[1::2], objects[2::2], strict=True):
        version = re.search(
            r"\bcmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (?:1|MACOS)"
            r"(?:\s+sdk \S+)?\s+minos ([\d.]+)",
            commands,
            re.IGNORECASE,
        )
        if version is None:
            raise SystemExit(f"package_bundle: missing arm64 macOS deployment target in {name}")
        if (*_version(version[1]), 0, 0)[:3] > (*_version(minimum), 0, 0)[:3]:
            raise SystemExit(f"package_bundle: {name} needs macOS {version[1]}, above {minimum}")


def _is_arm64_or_universal_image(path: Path) -> bool:
    with path.open("rb") as handle:
        return handle.read(4) in {b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"}


def check_macos_floor(host_dir: Path, jpeg: Path | None) -> None:
    """Check the JPEG archive and the loadable images against the app's advertised minimum."""
    contents = host_dir / f"{_HOST}.app" / "Contents"
    executable = contents / "MacOS" / _HOST
    if jpeg is None:
        if _is_arm64_or_universal_image(executable):
            raise SystemExit("package_bundle: --macos-jpeg is required for a Mach-O browser host")
        return
    with (contents / "Info.plist").open("rb") as handle:
        minimum = plistlib.load(handle)["LSMinimumSystemVersion"]
    _check_macos_binary(jpeg, minimum)
    _check_macos_binary(executable, minimum)
    for relative in _members(host_dir, "darwin-arm64"):
        path = host_dir / relative
        if path == executable or path.is_symlink() or not path.is_file():
            continue
        if _is_arm64_or_universal_image(path):
            _check_macos_binary(path, minimum)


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


def _added_entry(name: str, mtime: int, size: int | None = None) -> tarfile.TarInfo:
    """A root-owned regular file of *size* bytes, or a directory when *size* is ``None``."""
    info = tarfile.TarInfo(name)
    info.mtime = mtime
    if size is None:
        info.type, info.mode = tarfile.DIRTYPE, 0o755
    else:
        info.size, info.mode = size, 0o644
    return info


def pack(
    host_dir: Path,
    platform: str,
    bundle_json: bytes,
    archive: Path,
    notices: dict[str, Path],
) -> None:
    """Write the bundle archive for *host_dir* with *bundle_json* and *notices* at its root.

    :raises SystemExit: When *host_dir* holds a file named for x264, or its own ``licenses``.
    """
    members = list(_members(host_dir, platform))
    if any(member.parts[0] == _NOTICES_DIR for member in members):
        raise SystemExit(f"package_bundle: {host_dir} already has a {_NOTICES_DIR} entry")
    shipped_encoders = [str(member) for member in members if _X264.search(member.name)]
    if shipped_encoders:
        raise SystemExit(f"package_bundle: refusing to ship x264: {', '.join(shipped_encoders)}")
    mtime = int(os.environ.get("SOURCE_DATE_EPOCH", "0"))
    compressor = zstandard.ZstdCompressor(level=_ZSTD_LEVEL, threads=-1)
    partial = archive.with_name(archive.name + ".partial")
    with (
        partial.open("wb") as raw,
        compressor.stream_writer(raw) as stream,
        tarfile.open(fileobj=stream, mode="w|", format=tarfile.PAX_FORMAT) as tar,
    ):
        tar.addfile(_added_entry("bundle.json", mtime, len(bundle_json)), io.BytesIO(bundle_json))
        tar.addfile(_added_entry(_NOTICES_DIR, mtime))
        for name in sorted(notices):
            text = notices[name].read_bytes()
            tar.addfile(_added_entry(f"{_NOTICES_DIR}/{name}", mtime, len(text)), io.BytesIO(text))
        for relative in members:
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
    parser.add_argument(
        "--notice",
        action="append",
        default=[],
        metavar="NAME=PATH",
        help=f"a license notice to ship; all of {', '.join(REQUIRED_NOTICES)} are required",
    )
    parser.add_argument(
        "--max-glibc",
        default=DEFAULT_MAX_GLIBC,
        help="the newest glibc a Linux bundle may need (default %(default)s)",
    )
    parser.add_argument(
        "--macos-jpeg",
        type=Path,
        help="check this linked JPEG archive and the Mac app's deployment targets",
    )
    args = parser.parse_args(argv)
    notices = notices_from_args(args.notice)
    check_glibc_floor(args.host_dir, args.platform, args.max_glibc)
    if args.platform == "darwin-arm64":
        check_macos_floor(args.host_dir, args.macos_jpeg)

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
    pack(args.host_dir, args.platform, bundle_json, archive, notices)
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
