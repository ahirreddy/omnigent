"""Download a file and keep it only when its SHA-256 matches the pinned one."""

from __future__ import annotations

import hashlib
import os
import secrets
import urllib.parse
import urllib.request
from collections.abc import Iterator
from pathlib import Path
from typing import Final

import httpx

from omnigent.runner.browser_provisioning.installs import (
    ChecksumMismatchError,
    Progress,
    ProgressCallback,
    ProvisionError,
)

_CHUNK_BYTES: Final[int] = 1 << 20
_REPORT_EVERY_BYTES: Final[int] = 8 << 20
# A download with no pinned size may not exceed this.
_MAX_UNSIZED_BYTES: Final[int] = 2 << 30
_TIMEOUT: Final[httpx.Timeout] = httpx.Timeout(connect=30.0, read=120.0, write=30.0, pool=30.0)
_USER_AGENT: Final[str] = "omnigent-browser-provisioning"


def sha256_file(path: Path) -> str:
    """Hex SHA-256 of *path*."""
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(_CHUNK_BYTES):
            digest.update(chunk)
    return digest.hexdigest()


def _megabytes(size: int) -> str:
    return f"{size / (1 << 20):.0f} MB"


def download_verified(
    url: str,
    destination: Path,
    *,
    sha256: str,
    component: str,
    size: int | None = None,
    progress: ProgressCallback,
    client: httpx.Client | None = None,
) -> Path:
    """Download *url* to *destination* and verify it; reuse a verified existing file.

    ``file://`` URLs are copied. Redirects are followed: the checksum, not the
    host, is what is trusted.

    :param url: ``https://``, ``http://`` or ``file://`` source.
    :param destination: Final path; the download goes to a temporary sibling first.
    :param sha256: Pinned hex SHA-256.
    :param component: For progress and errors, e.g. ``"browser host"``.
    :param size: Pinned size in bytes, when known; larger downloads are cut off.
    :param progress: Receives download progress.
    :param client: HTTP client to use instead of a new one, for tests.
    :returns: *destination*.
    :raises ChecksumMismatchError: When the bytes do not match *sha256*.
    :raises ProvisionError: When the download fails.
    """
    expected = sha256.lower()
    if destination.is_file() and sha256_file(destination) == expected:
        return destination
    destination.parent.mkdir(parents=True, exist_ok=True)
    partial = destination.with_name(f".{destination.name}.{secrets.token_hex(4)}.partial")
    try:
        actual, written = _fetch(url, partial, component, size, progress, client)
        if size is not None and written != size:
            raise ChecksumMismatchError(
                component, f"{url} was {written} bytes; the pinned size is {size} bytes."
            )
        if actual != expected:
            raise ChecksumMismatchError(
                component,
                f"The {component} download from {url} failed verification: SHA-256 {actual}, "
                f"pinned {expected}. The file was deleted.",
            )
        os.replace(partial, destination)
    finally:
        partial.unlink(missing_ok=True)
    return destination


def _fetch(
    url: str,
    partial: Path,
    component: str,
    size: int | None,
    progress: ProgressCallback,
    client: httpx.Client | None,
) -> tuple[str, int]:
    scheme = urllib.parse.urlsplit(url).scheme
    if scheme == "file":
        return _copy_file(url, partial, component, size, progress)
    if scheme not in ("http", "https"):
        raise ProvisionError(component, f"Unsupported download URL {url!r}.")
    owned = client is None
    http = client or httpx.Client(
        timeout=_TIMEOUT, follow_redirects=True, headers={"User-Agent": _USER_AGENT}
    )
    try:
        with http.stream("GET", url) as response:
            if response.status_code != 200:
                raise ProvisionError(
                    component,
                    f"Downloading the {component} from {url} failed: HTTP {response.status_code}.",
                )
            total = size or _content_length(response)
            return _write(response.iter_bytes(_CHUNK_BYTES), partial, component, total, progress)
    except httpx.HTTPError as exc:
        raise ProvisionError(
            component, f"Downloading the {component} from {url} failed: {exc}."
        ) from exc
    finally:
        if owned:
            http.close()


def _content_length(response: httpx.Response) -> int | None:
    raw = response.headers.get("content-length", "")
    return int(raw) if raw.isdigit() else None


def _copy_file(
    url: str, partial: Path, component: str, size: int | None, progress: ProgressCallback
) -> tuple[str, int]:
    source = Path(urllib.request.url2pathname(urllib.parse.urlsplit(url).path))
    try:
        with source.open("rb") as handle:
            total = size or source.stat().st_size
            chunks = iter(lambda: handle.read(_CHUNK_BYTES), b"")
            return _write(chunks, partial, component, total, progress)
    except FileNotFoundError as exc:
        raise ProvisionError(component, f"The {component} file {source} does not exist.") from exc


def _write(
    chunks: Iterator[bytes],
    partial: Path,
    component: str,
    total: int | None,
    progress: ProgressCallback,
) -> tuple[str, int]:
    limit = total if total is not None else _MAX_UNSIZED_BYTES
    digest = hashlib.sha256()
    written = 0
    reported = 0
    with partial.open("wb") as handle:
        for chunk in chunks:
            written += len(chunk)
            if written > limit:
                raise ChecksumMismatchError(
                    component, f"The {component} download exceeded {limit} bytes; stopped."
                )
            digest.update(chunk)
            handle.write(chunk)
            if written - reported >= _REPORT_EVERY_BYTES:
                reported = written
                progress(_download_progress(component, written, total))
    progress(_download_progress(component, written, total))
    return digest.hexdigest(), written


def _download_progress(component: str, written: int, total: int | None) -> Progress:
    if total:
        return Progress(
            component,
            f"downloading ({_megabytes(written)} of {_megabytes(total)})",
            min(written / total, 1.0),
        )
    return Progress(component, f"downloading ({_megabytes(written)})")
