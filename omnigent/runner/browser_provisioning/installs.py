"""Shared install mechanics: platform names, errors, progress, locks and atomic installs.

An install is a directory under a root, e.g. ``<data>/browser/runtime/0.1.0-linux-x86_64``.
It is built in a staging directory beside it and renamed into place with an
install marker (``.omnigent-install.json``) inside, so a reader sees either a
complete install or none. One ``flock`` per install keeps concurrent processes
from building it twice; a directory without a matching marker, or missing a
required file, is treated as broken and rebuilt.
"""

from __future__ import annotations

import contextlib
import dataclasses
import errno
import fcntl
import json
import os
import platform
import secrets
import shutil
import tarfile
import tempfile
import time
from collections.abc import Callable, Iterator, Mapping, Sequence
from pathlib import Path
from typing import Final

import zstandard

INSTALL_MARKER: Final[str] = ".omnigent-install.json"
SUPPORTED_PLATFORMS: Final[tuple[str, ...]] = ("linux-x86_64", "linux-arm64", "darwin-arm64")
# A from-source build can hold an install lock for many minutes.
DEFAULT_LOCK_TIMEOUT_S: Final[float] = 3600.0
_LOCK_POLL_S: Final[float] = 0.2


class ProvisionError(Exception):
    """An install step failed. The message says what happened and what to do.

    :param component: What was being installed, e.g. ``"browser host"``.
    :param message: Text for the agent, the app and the CLI.
    """

    def __init__(self, component: str, message: str) -> None:
        super().__init__(message)
        self.component = component
        self.message = message


class ChecksumMismatchError(ProvisionError):
    """A downloaded file's SHA-256 is not the pinned one; the file was deleted."""


@dataclasses.dataclass(frozen=True)
class Progress:
    """One progress report.

    :param component: e.g. ``"browser host"``.
    :param message: e.g. ``"downloading (48 of 180 MB)"``.
    :param fraction: Completed share of this step, ``0.0`` to ``1.0``, when known.
    """

    component: str
    message: str
    fraction: float | None = None

    def describe(self) -> str:
        """``"browser host: downloading (48 of 180 MB)"``."""
        return f"{self.component}: {self.message}"


ProgressCallback = Callable[[Progress], None]


def ignore_progress(_progress: Progress) -> None:
    """A :data:`ProgressCallback` for callers that show no progress."""


def runtime_platform(system: str | None = None, machine: str | None = None) -> str:
    """This machine's bundle platform, e.g. ``"linux-x86_64"`` or ``"darwin-arm64"``.

    :param system: ``platform.system()`` override, for tests.
    :param machine: ``platform.machine()`` override, for tests.
    :raises ProvisionError: On an operating system or architecture with no bundle.
    """
    system_name = (system or platform.system()).lower()
    arch = (machine or platform.machine()).lower()
    arch = {"amd64": "x86_64", "aarch64": "arm64"}.get(arch, arch)
    name = f"{system_name}-{arch}"
    if name not in SUPPORTED_PLATFORMS:
        raise ProvisionError(
            "browser host",
            f"The remote browser runs on Linux x86_64, Linux arm64 and macOS arm64; this "
            f"machine is {system_name} {arch}.",
        )
    return name


@contextlib.contextmanager
def install_lock(
    path: Path, *, component: str, timeout_s: float = DEFAULT_LOCK_TIMEOUT_S
) -> Iterator[None]:
    """Hold an exclusive ``flock`` on *path* (created if missing).

    :param path: The lock file, e.g. ``<root>/.0.1.0-linux-x86_64.lock``.
    :param component: For the timeout message.
    :param timeout_s: How long to wait for another process's install.
    :raises ProvisionError: When the lock is still held after *timeout_s*.
    """
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as handle:
        deadline = time.monotonic() + timeout_s
        while True:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError as exc:
                if exc.errno not in (errno.EAGAIN, errno.EACCES):
                    raise
                if time.monotonic() >= deadline:
                    raise ProvisionError(
                        component,
                        f"Another process has been installing the {component} for over "
                        f"{timeout_s:g}s (lock {path}); try again when it finishes.",
                    ) from exc
                time.sleep(_LOCK_POLL_S)
        try:
            yield
        finally:
            fcntl.flock(handle, fcntl.LOCK_UN)


def read_marker(directory: Path) -> dict[str, object] | None:
    """The install marker in *directory*, or ``None`` when it is missing or unreadable."""
    try:
        raw = json.loads((directory / INSTALL_MARKER).read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None
    except (OSError, ValueError):
        return None
    return raw if isinstance(raw, dict) else None


def is_installed(
    directory: Path,
    marker: Mapping[str, str],
    *,
    required: Sequence[str] = (),
    executables: Sequence[str] = (),
) -> bool:
    """Whether *directory* holds a complete install matching *marker*.

    :param directory: The install directory.
    :param marker: Fields the marker must carry, e.g. ``{"sha256": "..."}``.
    :param required: Relative paths that must exist.
    :param executables: Relative paths that must be executable files.
    """
    found = read_marker(directory)
    if found is None or any(found.get(key) != value for key, value in marker.items()):
        return False
    if not all((directory / relative).exists() for relative in required):
        return False
    return all(
        (directory / relative).is_file() and os.access(directory / relative, os.X_OK)
        for relative in executables
    )


def install_atomically(
    *,
    root: Path,
    name: str,
    marker: Mapping[str, str],
    populate: Callable[[Path], None],
    component: str,
    required: Sequence[str] = (),
    executables: Sequence[str] = (),
    lock_timeout_s: float = DEFAULT_LOCK_TIMEOUT_S,
) -> Path:
    """Return ``root/name``, building it with *populate* first unless it is complete.

    :param root: Parent directory, created with mode 0700.
    :param name: Install directory name, e.g. ``"0.1.0-linux-x86_64"``.
    :param marker: Fields written to and checked in the install marker.
    :param populate: Fills a fresh staging directory; raises on failure.
    :param component: For error messages.
    :param required: Relative paths a complete install has.
    :param executables: Relative paths a complete install has as executables.
    :param lock_timeout_s: How long to wait for a concurrent install.
    :returns: The install directory.
    :raises ProvisionError: When *populate* fails or leaves required files out.
    """
    final = root / name
    checks = {"required": required, "executables": executables}
    if is_installed(final, marker, **checks):
        return final
    root.mkdir(parents=True, exist_ok=True, mode=0o700)
    with install_lock(root / f".{name}.lock", component=component, timeout_s=lock_timeout_s):
        if is_installed(final, marker, **checks):
            return final
        # Nothing else installs this name while the lock is held: leftovers are dead.
        for leftover in root.glob(f".{name}.staging-*"):
            shutil.rmtree(leftover, ignore_errors=True)
        if final.exists() or final.is_symlink():
            _remove_broken(final)
        staging = Path(tempfile.mkdtemp(prefix=f".{name}.staging-", dir=root))
        try:
            populate(staging)
            missing = [path for path in (*required, *executables) if not (staging / path).exists()]
            if missing:
                raise ProvisionError(
                    component, f"The {component} install is missing {', '.join(missing)}."
                )
            (staging / INSTALL_MARKER).write_text(
                json.dumps({**marker, "installed_at": _utc_now()}, indent=2) + "\n",
                encoding="utf-8",
            )
            os.chmod(staging, 0o755)
            staging.rename(final)
        finally:
            if staging.exists():
                shutil.rmtree(staging, ignore_errors=True)
    return final


def _remove_broken(path: Path) -> None:
    """Move a broken install aside (atomic), then delete it."""
    graveyard = path.with_name(f".{path.name}.broken-{secrets.token_hex(4)}")
    path.rename(graveyard)
    if graveyard.is_symlink() or graveyard.is_file():
        graveyard.unlink()
    else:
        shutil.rmtree(graveyard)


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def point_symlink(link: Path, target_name: str) -> None:
    """Point *link* at the sibling *target_name*, replacing it atomically."""
    temporary = link.with_name(f".{link.name}.{secrets.token_hex(4)}")
    os.symlink(target_name, temporary)
    os.replace(temporary, link)


def _strip_member(
    strip_components: int,
) -> Callable[[tarfile.TarInfo, str], tarfile.TarInfo | None]:
    """A tar filter that drops leading path parts, then applies the ``data`` filter."""

    def strip(member: tarfile.TarInfo, destination: str) -> tarfile.TarInfo | None:
        parts = Path(member.name).parts
        if parts and parts[0] == ".":
            parts = parts[1:]
        if len(parts) <= strip_components:
            return None
        linkname = member.linkname
        if member.islnk():
            link_parts = Path(linkname).parts[strip_components:]
            linkname = str(Path(*link_parts)) if link_parts else ""
        stripped = member.replace(
            name=str(Path(*parts[strip_components:])), linkname=linkname, deep=False
        )
        return tarfile.data_filter(stripped, destination)

    return strip


def extract_archive(
    archive: Path, destination: Path, *, component: str, strip_components: int = 0
) -> None:
    """Extract a ``.tar.zst``, ``.tar.gz``, ``.tar.xz`` or ``.tar.bz2`` into *destination*.

    Uses tarfile's ``data`` filter: no absolute paths, no ``..``, no links that
    leave *destination*, no device files.

    :param archive: The archive.
    :param destination: An existing directory.
    :param component: For the error message.
    :param strip_components: Leading path parts to drop, like ``tar --strip-components``.
    :raises ProvisionError: On a corrupt archive, a member the filter refuses, or a
        write error such as a full disk.
    """
    member_filter = _strip_member(strip_components)
    try:
        with archive.open("rb") as raw:
            if archive.name.endswith(".zst"):
                reader = zstandard.ZstdDecompressor().stream_reader(raw)
                with reader, tarfile.open(fileobj=reader, mode="r|") as tar:
                    tar.extractall(destination, filter=member_filter)
            else:
                with tarfile.open(fileobj=raw, mode="r:*") as tar:
                    tar.extractall(destination, filter=member_filter)
    except (tarfile.TarError, zstandard.ZstdError, OSError) as exc:
        raise ProvisionError(component, f"Unpacking {archive.name} failed: {exc}.") from exc
