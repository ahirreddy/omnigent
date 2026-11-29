"""System packages the browser host needs (x264, its shared libraries, fonts).

Omnigent never installs system packages on its own: a runner reports exactly
what to install, with the command for the machine's package manager. Only an
explicit ``omnigent browser install --system-packages`` runs the package manager.
"""

from __future__ import annotations

import dataclasses
import os
import platform
import re
import shlex
import shutil
import subprocess
from collections.abc import Callable, Mapping, Sequence
from pathlib import Path
from typing import Final, Literal

from omnigent.runner.browser_provisioning.installs import (
    Progress,
    ProgressCallback,
    ProvisionError,
)

ManagerName = Literal["apt", "dnf", "apk", "brew"]
INSTALL_COMMAND: Final[str] = "omnigent browser install --system-packages"
_INSTALL_TIMEOUT_S: Final[float] = 900.0
_PROBE_TIMEOUT_S: Final[float] = 60.0
_OUTPUT_TAIL_CHARS: Final[int] = 800
_BREW_PATHS: Final[tuple[str, ...]] = ("/opt/homebrew/bin/brew", "/usr/local/bin/brew")
# apt-get answers this way when its package lists are empty or stale.
_APT_NEEDS_UPDATE = re.compile(r"Unable to locate package|has no installation candidate")
_LDD_NOT_FOUND = re.compile(r"^\s*(\S+) => not found", re.MULTILINE)

Runner = Callable[..., subprocess.CompletedProcess[str]]

ENCODER_PACKAGES: Final[Mapping[ManagerName, tuple[str, ...]]] = {
    "apt": ("x264",),
    "dnf": ("x264",),
    "apk": ("x264",),
    "brew": ("x264",),
}

# Shared libraries libcef.so and the host load, and the apt packages that provide
# them; Ubuntu 24.04's 64-bit time_t renames come first.
_APT_LIBRARY_PACKAGES: Final[Mapping[str, tuple[str, ...]]] = {
    "libnss3.so": ("libnss3",),
    "libnssutil3.so": ("libnss3",),
    "libsmime3.so": ("libnss3",),
    "libnspr4.so": ("libnspr4",),
    "libplc4.so": ("libnspr4",),
    "libplds4.so": ("libnspr4",),
    "libatk-1.0.so.0": ("libatk1.0-0t64", "libatk1.0-0"),
    "libatk-bridge-2.0.so.0": ("libatk-bridge2.0-0t64", "libatk-bridge2.0-0"),
    "libatspi.so.0": ("libatspi2.0-0t64", "libatspi2.0-0"),
    "libcups.so.2": ("libcups2t64", "libcups2"),
    "libdrm.so.2": ("libdrm2",),
    "libgbm.so.1": ("libgbm1",),
    "libxkbcommon.so.0": ("libxkbcommon0",),
    "libX11.so.6": ("libx11-6",),
    "libxcb.so.1": ("libxcb1",),
    "libXcomposite.so.1": ("libxcomposite1",),
    "libXdamage.so.1": ("libxdamage1",),
    "libXext.so.6": ("libxext6",),
    "libXfixes.so.3": ("libxfixes3",),
    "libXrandr.so.2": ("libxrandr2",),
    "libpango-1.0.so.0": ("libpango-1.0-0",),
    "libcairo.so.2": ("libcairo2",),
    "libasound.so.2": ("libasound2t64", "libasound2"),
    "libdbus-1.so.3": ("libdbus-1-3",),
    "libexpat.so.1": ("libexpat1",),
    "libglib-2.0.so.0": ("libglib2.0-0t64", "libglib2.0-0"),
    "libgobject-2.0.so.0": ("libglib2.0-0t64", "libglib2.0-0"),
    "libgio-2.0.so.0": ("libglib2.0-0t64", "libglib2.0-0"),
    "libfontconfig.so.1": ("libfontconfig1",),
    "libfreetype.so.6": ("libfreetype6",),
    "libudev.so.1": ("libudev1",),
}
# A clean container may have fontconfig and no fonts; pages then render no text.
_FONT_PACKAGES: Final[Mapping[ManagerName, tuple[str, ...]]] = {
    "apt": ("fonts-liberation", "fonts-dejavu-core"),
    "dnf": ("liberation-sans-fonts", "dejavu-sans-fonts"),
}


@dataclasses.dataclass(frozen=True)
class PackageManager:
    """A system package manager.

    :param name: ``apt``, ``dnf``, ``apk`` or ``brew``.
    :param executable: Its absolute path.
    """

    name: ManagerName
    executable: str

    @property
    def needs_root(self) -> bool:
        """Homebrew refuses root; the Linux managers need it."""
        return self.name != "brew"

    def install_argv(self, packages: Sequence[str]) -> list[str]:
        """The install command for *packages*, without ``sudo``."""
        if self.name == "apt":
            return [self.executable, "install", "-y", "--no-install-recommends", *packages]
        if self.name == "dnf":
            return [self.executable, "install", "-y", *packages]
        if self.name == "apk":
            return [self.executable, "add", "--no-cache", *packages]
        return [self.executable, "install", *packages]

    def manual_command(self, packages: Sequence[str]) -> str:
        """What a person would type, e.g. ``"sudo apt-get install x264"``.

        An apt machine without package lists (a fresh container) gets
        ``apt-get update`` first.
        """
        program = {"apt": "apt-get", "dnf": "dnf", "apk": "apk", "brew": "brew"}[self.name]
        verb = "add" if self.name == "apk" else "install"
        prefix = "sudo " if self.needs_root else ""
        command = f"{prefix}{program} {verb} {shlex.join(packages)}"
        if self.name == "apt" and apt_lists_empty():
            return f"{prefix}{program} update && {command}"
        return command


def apt_lists_empty(lists_dir: Path = Path("/var/lib/apt/lists")) -> bool:
    """Whether apt has no package lists, as in a fresh container."""
    return not any(lists_dir.glob("*_Packages*"))


def detect_package_manager(
    system: str | None = None, which: Callable[[str], str | None] = shutil.which
) -> PackageManager | None:
    """The machine's package manager: Homebrew on macOS; apt-get, dnf or apk on Linux.

    :returns: ``None`` when none is found.
    """
    if (system or platform.system()) == "Darwin":
        found = which("brew") or next(
            (path for path in _BREW_PATHS if os.access(path, os.X_OK)), None
        )
        return PackageManager("brew", found) if found else None
    linux_managers: tuple[tuple[ManagerName, str], ...] = (
        ("apt", "apt-get"),
        ("dnf", "dnf"),
        ("apk", "apk"),
    )
    for name, program in linux_managers:
        found = which(program)
        if found:
            return PackageManager(name, found)
    return None


@dataclasses.dataclass(frozen=True)
class InstallPermission:
    """Whether Omnigent may install system packages, and how.

    :param allowed: Whether to run the package manager at all.
    :param sudo: Command prefix, e.g. ``("sudo",)``; empty when not needed.
    :param reason: Why not, when not allowed.
    """

    allowed: bool
    sudo: tuple[str, ...] = ()
    reason: str = ""


def install_permission(
    manager: PackageManager,
    *,
    requested: bool,
    interactive: bool = False,
    euid: int | None = None,
    which: Callable[[str], str | None] = shutil.which,
) -> InstallPermission:
    """Decide whether *manager* may run.

    :param manager: The package manager.
    :param requested: A person asked for system packages (``--system-packages``);
        without that, Omnigent never runs the package manager.
    :param interactive: A person is at a terminal, so ``sudo`` may ask for a password.
    :param euid: Effective uid override, for tests.
    :param which: ``PATH`` lookup, for tests.
    """
    if not requested:
        return InstallPermission(
            False, reason="Omnigent installs system packages only when asked to"
        )
    uid = os.geteuid() if euid is None else euid
    if manager.name == "brew":
        if uid == 0:
            return InstallPermission(False, reason="Homebrew does not run as root")
        return InstallPermission(True)
    if uid == 0:
        return InstallPermission(True)
    if which("sudo"):
        return InstallPermission(True, sudo=("sudo",) if interactive else ("sudo", "-n"))
    return InstallPermission(False, reason="this process is not root and there is no sudo")


def install_packages(
    manager: PackageManager,
    packages: Sequence[str],
    permission: InstallPermission,
    *,
    component: str,
    progress: ProgressCallback,
    run: Runner = subprocess.run,
) -> None:
    """Install *packages* with *manager*.

    :raises ProvisionError: When not permitted (naming the command to run) or when
        the package manager fails.
    """
    manual = manager.manual_command(packages)
    if not permission.allowed:
        raise ProvisionError(
            component,
            f"The remote browser needs {component} on this machine, and {permission.reason}. "
            f"Install it with `{manual}`, then try again.",
        )
    argv = [*permission.sudo, *manager.install_argv(packages)]
    progress(Progress(component, f"running {shlex.join(argv)}"))
    completed = _run(argv, run, component, manual)
    needs_update = _APT_NEEDS_UPDATE.search(completed.stdout + completed.stderr)
    if completed.returncode != 0 and manager.name == "apt" and needs_update:
        progress(Progress(component, "refreshing the apt package lists"))
        update = _run([*permission.sudo, manager.executable, "update"], run, component, manual)
        if update.returncode != 0:
            raise ProvisionError(component, _failure(manual, update))
        completed = _run(argv, run, component, manual)
    if completed.returncode != 0:
        raise ProvisionError(component, _failure(manual, completed))


def refresh_empty_apt_lists(
    manager: PackageManager,
    permission: InstallPermission,
    *,
    component: str,
    progress: ProgressCallback,
    run: Runner = subprocess.run,
    lists_dir: Path = Path("/var/lib/apt/lists"),
) -> None:
    """Run ``apt-get update`` when apt has no package lists, as in a fresh container.

    :raises ProvisionError: When the update fails.
    """
    if manager.name != "apt" or not permission.allowed or not apt_lists_empty(lists_dir):
        return
    progress(Progress(component, "fetching the apt package lists"))
    manual = "sudo apt-get update"
    update = _run([*permission.sudo, manager.executable, "update"], run, component, manual)
    if update.returncode != 0:
        raise ProvisionError(component, _failure(manual, update))


def _run(
    argv: list[str], run: Runner, component: str, manual: str
) -> subprocess.CompletedProcess[str]:
    env = {
        **os.environ,
        "DEBIAN_FRONTEND": "noninteractive",
        "HOMEBREW_NO_AUTO_UPDATE": "1",
        "HOMEBREW_NO_ENV_HINTS": "1",
    }
    try:
        return run(
            argv,
            capture_output=True,
            text=True,
            env=env,
            timeout=_INSTALL_TIMEOUT_S,
            check=False,
            stdin=subprocess.DEVNULL,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ProvisionError(
            component, f"`{shlex.join(argv)}` failed to run ({exc}); install it with `{manual}`."
        ) from exc


def _failure(manual: str, completed: subprocess.CompletedProcess[str]) -> str:
    output = (completed.stderr or completed.stdout).strip()[-_OUTPUT_TAIL_CHARS:]
    return (
        f"`{shlex.join(completed.args)}` exited with {completed.returncode}: "
        f"{output or 'no output'}. Install it with `{manual}`, then try again."
    )


def missing_shared_libraries(binaries: Sequence[Path], run: Runner = subprocess.run) -> list[str]:
    """Sonames ``ldd`` reports as not found for *binaries*, sorted.

    :raises ProvisionError: When ``ldd`` cannot run.
    """
    missing: set[str] = set()
    for binary in binaries:
        try:
            completed = run(
                ["ldd", str(binary)],
                capture_output=True,
                text=True,
                timeout=_PROBE_TIMEOUT_S,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as exc:
            raise ProvisionError(
                "browser host libraries", f"Could not check {binary} with ldd: {exc}."
            ) from exc
        missing.update(_LDD_NOT_FOUND.findall(completed.stdout))
    return sorted(missing)


def has_fonts(run: Runner = subprocess.run) -> bool:
    """Whether fontconfig lists any font; ``True`` when ``fc-list`` is absent.

    :raises ProvisionError: When ``fc-list`` exists but cannot run.
    """
    try:
        completed = run(
            ["fc-list"], capture_output=True, text=True, timeout=_PROBE_TIMEOUT_S, check=False
        )
    except FileNotFoundError:
        return True
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ProvisionError("fonts", f"Could not list fonts with fc-list: {exc}.") from exc
    return bool(completed.stdout.strip())


def library_packages(
    manager: PackageManager, sonames: Sequence[str], *, os_release: Mapping[str, str] | None = None
) -> tuple[list[str], list[str]]:
    """Packages that provide *sonames* with *manager*, and the sonames nothing maps.

    :param os_release: ``/etc/os-release`` fields; read from the file by default.
    :returns: ``(packages, unmapped_sonames)``.
    :raises ProvisionError: On Alpine (musl), where the glibc CEF build cannot run.
    """
    if manager.name == "apk":
        raise ProvisionError(
            "browser host libraries",
            "The browser host is a glibc build and cannot run on musl Linux (Alpine); use a "
            "glibc-based image such as Debian or Ubuntu.",
        )
    if manager.name == "dnf":
        return sorted({f"{soname}()(64bit)" for soname in sonames}), []
    if manager.name != "apt":
        return [], list(sonames)
    renamed = _has_t64_renames(read_os_release() if os_release is None else os_release)
    packages: set[str] = set()
    unmapped: list[str] = []
    for soname in sonames:
        candidates = _APT_LIBRARY_PACKAGES.get(soname)
        if candidates is None:
            unmapped.append(soname)
            continue
        packages.add(candidates[0] if renamed else candidates[-1])
    return sorted(packages), unmapped


def read_os_release(path: Path = Path("/etc/os-release")) -> dict[str, str]:
    """``/etc/os-release`` as a dict; empty when the file is missing."""
    try:
        text = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return {}
    fields: dict[str, str] = {}
    for line in text.splitlines():
        key, separator, value = line.partition("=")
        if separator:
            fields[key.strip()] = value.strip().strip('"')
    return fields


def _has_t64_renames(os_release: Mapping[str, str]) -> bool:
    """Ubuntu 24.04 and Debian 13 renamed libraries for 64-bit ``time_t`` (``libasound2t64``)."""
    distro = os_release.get("ID", "")
    try:
        version = float(os_release.get("VERSION_ID", "0"))
    except ValueError:
        return False
    return (distro == "ubuntu" and version >= 24.04) or (distro == "debian" and version >= 13)


def font_packages(manager: PackageManager) -> tuple[str, ...]:
    """Font packages for a machine without fonts; empty when *manager* has none listed."""
    return _FONT_PACKAGES.get(manager.name, ())
