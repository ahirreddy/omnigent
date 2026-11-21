"""The ``omnigent-browser-host`` bundle: pinned release, verified download, atomic install.

A bundle is ``omnigent-browser-host-<version>-<platform>.tar.zst``: the host
binary (on macOS a launcher beside ``omnigent-browser-host.app``), the CEF
runtime, the stdout shim and ``bundle.json``. Which bundle to fetch, and its
SHA-256, come from the release lock shipped in this package
(``host_release.json``), or from a local manifest named by
``OMNIGENT_BROWSER_HOST_MANIFEST`` (same shape, written by
``browser-host/scripts/build-bundle.sh``). The checksums never come from the
network, so the bundle URL may be any mirror.

Without a pinned bundle for the platform, ``omnigent browser install
--from-source`` (or ``OMNIGENT_BROWSER_HOST_BUILD=source`` on a runner) builds
one from a checkout's ``browser-host/`` and installs it the same way.
"""

from __future__ import annotations

import dataclasses
import json
import os
import subprocess
import urllib.parse
from collections.abc import Mapping
from importlib import resources
from pathlib import Path
from typing import Final

from omnigent.runner.browser_provisioning.download import download_verified
from omnigent.runner.browser_provisioning.installs import (
    Progress,
    ProgressCallback,
    ProvisionError,
    extract_archive,
    install_atomically,
    is_installed,
    point_symlink,
    runtime_platform,
)

COMPONENT: Final[str] = "browser host"
HOST_BINARY_NAME: Final[str] = "omnigent-browser-host"
ENV_MANIFEST: Final[str] = "OMNIGENT_BROWSER_HOST_MANIFEST"
ENV_RELEASE_URL: Final[str] = "OMNIGENT_BROWSER_HOST_RELEASE_URL"
ENV_BUILD: Final[str] = "OMNIGENT_BROWSER_HOST_BUILD"
_RELEASE_LOCK: Final[str] = "host_release.json"
_BUILD_TIMEOUT_S: Final[float] = 3600.0
_BUILD_LOG_TAIL_LINES: Final[int] = 40


class NoBundleError(ProvisionError):
    """No prebuilt bundle is pinned for this platform."""


@dataclasses.dataclass(frozen=True)
class BundleEntry:
    """One platform's bundle in a release.

    :param file: Archive name, e.g. ``"omnigent-browser-host-0.1.0-linux-x86_64.tar.zst"``.
    :param sha256: Pinned hex SHA-256 of the archive.
    :param size: Archive size in bytes, when pinned.
    :param url: Absolute URL overriding the release base, when given.
    """

    file: str
    sha256: str
    size: int | None = None
    url: str | None = None


@dataclasses.dataclass(frozen=True)
class HostRelease:
    """A set of pinned host bundles.

    :param version: Host version, e.g. ``"0.1.0"``.
    :param release_url: Base URL the bundle files sit under; may be empty.
    :param bundles: Platform name to bundle.
    :param source: Where the pins came from: ``"pinned"`` or the manifest path.
    :param cef_version: CEF version the bundles carry, for display.
    """

    version: str
    release_url: str
    bundles: Mapping[str, BundleEntry]
    source: str
    cef_version: str = ""

    @classmethod
    def from_json(cls, raw: object, *, source: str) -> HostRelease:
        """Validate a decoded release lock or manifest.

        :raises ProvisionError: When a field has the wrong shape.
        """
        if not isinstance(raw, dict):
            raise ProvisionError(COMPONENT, f"{source} is not a JSON object.")
        bundles_raw = raw.get("bundles", {})
        if not isinstance(bundles_raw, dict):
            raise ProvisionError(COMPONENT, f"{source}: 'bundles' must be an object.")
        bundles: dict[str, BundleEntry] = {}
        for platform_name, entry in bundles_raw.items():
            if not isinstance(entry, dict):
                raise ProvisionError(
                    COMPONENT, f"{source}: bundle {platform_name!r} is not an object."
                )
            file_name, sha256 = entry.get("file"), entry.get("sha256")
            size, url = entry.get("size"), entry.get("url")
            if not isinstance(file_name, str) or "/" in file_name or not file_name:
                raise ProvisionError(
                    COMPONENT, f"{source}: bundle {platform_name!r} needs a 'file'."
                )
            if not isinstance(sha256, str) or len(sha256) != 64:
                raise ProvisionError(
                    COMPONENT, f"{source}: bundle {platform_name!r} needs a 64-digit 'sha256'."
                )
            bundles[platform_name] = BundleEntry(
                file=file_name,
                sha256=sha256.lower(),
                size=size if isinstance(size, int) and not isinstance(size, bool) else None,
                url=url if isinstance(url, str) and url else None,
            )
        version = raw.get("version", "")
        release_url = raw.get("release_url", "")
        cef_version = raw.get("cef_version", "")
        if not isinstance(version, str) or (bundles and not version):
            raise ProvisionError(COMPONENT, f"{source}: 'version' must be a non-empty string.")
        return cls(
            version=version,
            release_url=release_url if isinstance(release_url, str) else "",
            bundles=bundles,
            source=source,
            cef_version=cef_version if isinstance(cef_version, str) else "",
        )

    @classmethod
    def load(cls, env: Mapping[str, str] | None = None) -> HostRelease:
        """The manifest named by ``OMNIGENT_BROWSER_HOST_MANIFEST``, else the pinned lock.

        ``OMNIGENT_BROWSER_HOST_RELEASE_URL`` replaces the release base URL.

        :raises ProvisionError: When the manifest is unreadable or malformed.
        """
        source_env = os.environ if env is None else env
        manifest = source_env.get(ENV_MANIFEST, "").strip()
        if manifest:
            path = Path(manifest).expanduser()
            if "://" in manifest:
                raise ProvisionError(
                    COMPONENT,
                    f"{ENV_MANIFEST} must be a local file; its checksums are what is trusted.",
                )
            try:
                raw = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, ValueError) as exc:
                raise ProvisionError(
                    COMPONENT, f"Cannot read {ENV_MANIFEST} {path}: {exc}."
                ) from exc
            release = cls.from_json(raw, source=str(path.resolve()))
        else:
            text = resources.files(__package__).joinpath(_RELEASE_LOCK).read_text(encoding="utf-8")
            release = cls.from_json(json.loads(text), source="pinned")
        override = source_env.get(ENV_RELEASE_URL, "").strip()
        return dataclasses.replace(release, release_url=override) if override else release

    def url_for(self, entry: BundleEntry) -> str:
        """Where to download *entry*.

        :raises ProvisionError: When neither the entry nor the release names a URL.
        """
        if entry.url:
            return entry.url
        if self.release_url:
            return f"{self.release_url.rstrip('/')}/{urllib.parse.quote(entry.file)}"
        if self.source != "pinned":
            return (Path(self.source).parent / entry.file).as_uri()
        raise ProvisionError(
            COMPONENT,
            f"No download location is configured for the browser host; set {ENV_RELEASE_URL}.",
        )


def runtime_root(data_dir: Path) -> Path:
    """``<data dir>/browser/runtime``: installed bundles and the ``current`` link."""
    return data_dir / "browser" / "runtime"


def _layout(platform_name: str) -> tuple[tuple[str, ...], tuple[str, ...]]:
    """``(required, executables)`` relative paths of a complete bundle."""
    if platform_name.startswith("darwin"):
        app = f"{HOST_BINARY_NAME}.app/Contents"
        return (
            ("bundle.json", f"{app}/Frameworks/libomnigent_unbuffered_stdout.dylib"),
            (HOST_BINARY_NAME, f"{app}/MacOS/{HOST_BINARY_NAME}"),
        )
    return (
        ("bundle.json", "libcef.so", "icudtl.dat", "libomnigent_unbuffered_stdout.so"),
        (HOST_BINARY_NAME,),
    )


def _install_name(release: HostRelease, platform_name: str, entry: BundleEntry) -> str:
    # The checksum keeps two builds of one version apart; a running host keeps its files.
    return f"{release.version}-{platform_name}-{entry.sha256[:12]}"


def _marker(release: HostRelease, platform_name: str, entry: BundleEntry) -> dict[str, str]:
    return {
        "component": "browser-host",
        "version": release.version,
        "platform": platform_name,
        "sha256": entry.sha256,
    }


def installed_bundle(
    data_dir: Path, release: HostRelease, *, platform_name: str | None = None
) -> Path | None:
    """The installed host binary for *release*, or ``None`` when absent or incomplete."""
    try:
        platform_key = platform_name or runtime_platform()
    except ProvisionError:
        return None
    entry = release.bundles.get(platform_key)
    if entry is None:
        return None
    directory = runtime_root(data_dir) / _install_name(release, platform_key, entry)
    required, executables = _layout(platform_key)
    marker = _marker(release, platform_key, entry)
    if is_installed(directory, marker, required=required, executables=executables):
        return directory / HOST_BINARY_NAME
    return None


def ensure_host_bundle(
    data_dir: Path,
    *,
    progress: ProgressCallback,
    release: HostRelease | None = None,
    platform_name: str | None = None,
) -> Path:
    """Install *release*'s bundle for this platform unless it is there; return the host binary.

    Points ``<runtime>/current`` at it, where the runner looks first.

    :raises NoBundleError: When *release* has no bundle for the platform.
    :raises ProvisionError: When the download, its verification or unpacking fails.
    """
    pinned = release or HostRelease.load()
    platform_key = platform_name or runtime_platform()
    entry = pinned.bundles.get(platform_key)
    if entry is None:
        raise NoBundleError(COMPONENT, no_bundle_message(pinned, platform_key))
    root = runtime_root(data_dir)
    name = _install_name(pinned, platform_key, entry)
    required, executables = _layout(platform_key)

    def populate(staging: Path) -> None:
        archive = download_verified(
            pinned.url_for(entry),
            root / "downloads" / entry.file,
            sha256=entry.sha256,
            size=entry.size,
            component=COMPONENT,
            progress=progress,
        )
        progress(Progress(COMPONENT, "unpacking"))
        extract_archive(archive, staging, component=COMPONENT)
        archive.unlink()

    progress(Progress(COMPONENT, f"installing {HOST_BINARY_NAME} {pinned.version}"))
    directory = install_atomically(
        root=root,
        name=name,
        marker=_marker(pinned, platform_key, entry),
        populate=populate,
        component=COMPONENT,
        required=required,
        executables=executables,
    )
    point_symlink(root / "current", name)
    return directory / HOST_BINARY_NAME


def no_bundle_message(release: HostRelease, platform_name: str) -> str:
    """Why there is nothing to download, and what to do instead."""
    where = "this Omnigent release" if release.source == "pinned" else release.source
    return (
        f"No prebuilt browser host for {platform_name} is pinned in {where}. Run "
        f"`omnigent browser install --from-source` from an Omnigent checkout, or set "
        f"{ENV_MANIFEST} to a bundle manifest."
    )


def build_from_source_enabled(env: Mapping[str, str] | None = None) -> bool:
    """Whether a runner may build the host from source (``OMNIGENT_BROWSER_HOST_BUILD=source``)."""
    return (os.environ if env is None else env).get(ENV_BUILD, "").strip().lower() == "source"


def source_checkout() -> Path | None:
    """The checkout's ``browser-host/`` beside this package, when Omnigent runs from one."""
    candidate = Path(__file__).resolve().parents[3] / "browser-host"
    return candidate if (candidate / "scripts" / "build-bundle.sh").is_file() else None


def build_from_source(
    output_dir: Path, *, progress: ProgressCallback, source_dir: Path | None = None
) -> HostRelease:
    """Build this platform's bundle with ``browser-host/scripts/build-bundle.sh``.

    :param output_dir: Where the bundle and its ``manifest.json`` go.
    :param progress: Receives each line the build prints.
    :param source_dir: ``browser-host/``; the checkout's by default.
    :returns: The built release, loaded from its manifest.
    :raises ProvisionError: Without sources, or when the build fails.
    """
    browser_host = source_dir or source_checkout()
    if browser_host is None:
        raise ProvisionError(
            COMPONENT,
            "Building the browser host needs an Omnigent checkout (browser-host/ beside the "
            "omnigent package); none was found.",
        )
    script = browser_host / "scripts" / "build-bundle.sh"
    output_dir.mkdir(parents=True, exist_ok=True)
    progress(Progress(COMPONENT, f"building from source with {script}"))
    tail: list[str] = []
    try:
        process = subprocess.Popen(
            ["bash", str(script), "--out", str(output_dir)],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL,
            text=True,
        )
    except OSError as exc:
        raise ProvisionError(COMPONENT, f"Could not run {script}: {exc}.") from exc
    assert process.stdout is not None
    for line in process.stdout:
        tail = [*tail[-(_BUILD_LOG_TAIL_LINES - 1) :], line.rstrip()]
        progress(Progress(COMPONENT, f"build: {line.rstrip()}"))
    code = process.wait(timeout=_BUILD_TIMEOUT_S)
    if code != 0:
        raise ProvisionError(COMPONENT, f"{script} exited with {code}:\n" + "\n".join(tail))
    manifest = output_dir / "manifest.json"
    try:
        raw = json.loads(manifest.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise ProvisionError(COMPONENT, f"The build wrote no readable {manifest}: {exc}.") from exc
    return HostRelease.from_json(raw, source=str(manifest.resolve()))
