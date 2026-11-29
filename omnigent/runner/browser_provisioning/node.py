"""An official Node.js build for ``chrome-devtools-mcp`` when the machine has none.

The pinned release comes from nodejs.org (or the mirror in ``OMNIGENT_NODE_MIRROR``
or ``NODEJS_ORG_MIRROR``) and must match the SHA-256 pinned here, so a mirror
needs no trust. It installs once into ``<data dir>/browser/node``.
"""

from __future__ import annotations

import os
from collections.abc import Mapping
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
    runtime_platform,
)

COMPONENT: Final[str] = "Node.js"
# Active LTS, released 2026-10-27; chrome-devtools-mcp needs 20.19 or newer.
NODE_VERSION: Final[str] = "24.22.2"
DEFAULT_NODE_MIRROR: Final[str] = "https://nodejs.org/dist"
NODE_MIRROR_ENVS: Final[tuple[str, ...]] = ("OMNIGENT_NODE_MIRROR", "NODEJS_ORG_MIRROR")
# From https://nodejs.org/dist/v24.22.2/SHASUMS256.txt.
_NODE_BUILDS: Final[Mapping[str, tuple[str, str]]] = {
    "linux-x86_64": (
        "linux-x64",
        "361718c444e49af2ca5a110c83ba6a8901143f23ab285ebbef0341f391f482a9",
    ),
    "linux-arm64": (
        "linux-arm64",
        "95c264150aceb7f3437a29fd6984924f5f8d1511ea3cbd6c508b83f6c555dae2",
    ),
    "darwin-arm64": (
        "darwin-arm64",
        "aa9549349e47dffaa42dcf95d6e06ade8c4bdafc980979883b88767670df385a",
    ),
}
_REQUIRED: Final[tuple[str, ...]] = ("bin/npm",)
_EXECUTABLES: Final[tuple[str, ...]] = ("bin/node",)


def node_root(data_dir: Path) -> Path:
    """``<data dir>/browser/node``."""
    return data_dir / "browser" / "node"


def _build(platform_name: str) -> tuple[str, str, str]:
    """``(install dir name, archive name, sha256)`` for *platform_name*."""
    node_platform, sha256 = _NODE_BUILDS[platform_name]
    name = f"node-v{NODE_VERSION}-{node_platform}"
    return name, f"{name}.tar.gz", sha256


def _marker(sha256: str) -> dict[str, str]:
    return {"component": "node", "version": NODE_VERSION, "sha256": sha256}


def installed_node(data_dir: Path, *, platform_name: str | None = None) -> Path | None:
    """The provisioned ``node`` binary, or ``None`` when it is not (completely) installed."""
    try:
        name, _archive, sha256 = _build(platform_name or runtime_platform())
    except ProvisionError:
        return None
    directory = node_root(data_dir) / name
    if is_installed(directory, _marker(sha256), required=_REQUIRED, executables=_EXECUTABLES):
        return directory / "bin" / "node"
    return None


def node_mirror(env: Mapping[str, str] | None = None) -> str:
    """The Node.js download base, e.g. ``"https://nodejs.org/dist"``."""
    source = os.environ if env is None else env
    for name in NODE_MIRROR_ENVS:
        value = source.get(name, "").strip()
        if value:
            return value.rstrip("/")
    return DEFAULT_NODE_MIRROR


def ensure_node(
    data_dir: Path,
    *,
    progress: ProgressCallback,
    platform_name: str | None = None,
    env: Mapping[str, str] | None = None,
) -> Path:
    """Install the pinned Node.js under *data_dir* unless it is there; return its ``node``.

    :raises ProvisionError: On an unsupported platform, a failed download or a
        checksum mismatch.
    """
    platform_key = platform_name or runtime_platform()
    if platform_key not in _NODE_BUILDS:
        raise ProvisionError(COMPONENT, f"No Node.js build is pinned for {platform_key}.")
    name, archive_name, sha256 = _build(platform_key)
    root = node_root(data_dir)
    url = f"{node_mirror(env)}/v{NODE_VERSION}/{archive_name}"

    def populate(staging: Path) -> None:
        archive = download_verified(
            url,
            root / "downloads" / archive_name,
            sha256=sha256,
            component=COMPONENT,
            progress=progress,
        )
        progress(Progress(COMPONENT, "unpacking"))
        extract_archive(archive, staging, component=COMPONENT, strip_components=1)
        archive.unlink()

    progress(Progress(COMPONENT, f"installing Node.js {NODE_VERSION}"))
    directory = install_atomically(
        root=root,
        name=name,
        marker=_marker(sha256),
        populate=populate,
        component=COMPONENT,
        required=_REQUIRED,
        executables=_EXECUTABLES,
    )
    return directory / "bin" / "node"
