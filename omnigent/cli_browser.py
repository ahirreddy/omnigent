"""``omnigent browser``: install and check the remote agent browser on this machine.

``install`` does ahead of time what a runner does on a session's first browser
call: the browser host bundle, Node.js and chrome-devtools-mcp. With
``--system-packages`` it also installs x264 (and on Linux the host's libraries
and fonts) with the package manager, which a runner never does on its own.
``status`` says what is installed and what is missing.
"""

from __future__ import annotations

import dataclasses
import json
import sys
from pathlib import Path
from typing import TYPE_CHECKING

import click

if TYPE_CHECKING:
    from omnigent.runner.browser_provisioning.installs import Progress, ProgressCallback


@click.group("browser")
def browser() -> None:
    """Install and check the remote agent browser on this machine."""


def _echo_progress() -> ProgressCallback:
    """Print each new progress line once."""
    last: list[str] = []

    def echo(progress: Progress) -> None:
        line = progress.describe()
        if last != [line]:
            last[:] = [line]
            click.echo(f"  {line}")

    return echo


@browser.command("install")
@click.option(
    "--system-packages",
    is_flag=True,
    help=(
        "Also install x264, and on Linux the browser host's libraries and fonts, with the "
        "package manager (apt-get, dnf or Homebrew; sudo when not root)."
    ),
)
@click.option(
    "--from-source",
    is_flag=True,
    help="Build the browser host from this checkout's browser-host/ when no bundle is pinned.",
)
@click.option(
    "--source-dir",
    type=click.Path(path_type=Path, file_okay=False, exists=True),
    default=None,
    help="The browser-host/ directory to build from (implies --from-source).",
)
@click.option(
    "--skip-toolchain",
    is_flag=True,
    help="Do not install Node.js and chrome-devtools-mcp.",
)
def browser_install(
    system_packages: bool, from_source: bool, source_dir: Path | None, skip_toolchain: bool
) -> None:
    """Install everything the remote agent browser needs here."""
    from omnigent.runner.browser_devtools.mcp_launcher import LaunchError, ensure_toolchain
    from omnigent.runner.browser_host import BrowserHostSettings
    from omnigent.runner.browser_provisioning.installs import ProvisionError
    from omnigent.runner.browser_provisioning.runtime import RuntimeOptions, provision_runtime

    settings = BrowserHostSettings.from_env()
    if not settings.enabled:
        raise click.ClickException(
            "The remote browser is turned off here (OMNIGENT_REMOTE_BROWSER=0)."
        )
    options = RuntimeOptions(
        system_packages=system_packages,
        interactive=sys.stdin.isatty(),
        from_source=True if (from_source or source_dir is not None) else None,
        source_dir=source_dir,
    )
    echo = _echo_progress()
    click.echo("Browser host:")
    try:
        provision_runtime(settings, options, progress=echo)
    except ProvisionError as exc:
        raise click.ClickException(exc.message) from exc
    if not skip_toolchain:
        click.echo("Chrome DevTools MCP:")
        try:
            ensure_toolchain(echo)
        except (LaunchError, OSError) as exc:
            raise click.ClickException(str(exc)) from exc
    click.echo("")
    _print_status(collect_status())


@browser.command("status")
@click.option("--json", "as_json", is_flag=True, help="Print the status as JSON.")
def browser_status(as_json: bool) -> None:
    """Show what the remote agent browser has and lacks on this machine."""
    status = collect_status()
    if as_json:
        click.echo(json.dumps(dataclasses.asdict(status), indent=2))
        return
    _print_status(status)


@dataclasses.dataclass(frozen=True)
class BrowserStatus:
    """What ``omnigent browser status`` reports.

    :param enabled: ``OMNIGENT_REMOTE_BROWSER`` is not ``0``.
    :param ready: Everything is installed.
    :param platform: e.g. ``"linux-x86_64"``; ``None`` when unsupported.
    :param host_path: The browser host binary, when installed.
    :param host_version: The installed bundle's version, when known.
    :param host_installs_on_demand: The missing host installs on first use.
    :param encoder: ``"x264 at /usr/bin/x264"``, when installed.
    :param system_needs: Missing system pieces, e.g. ``["x264"]``.
    :param system_command: The package manager command that installs them.
    :param node: The Node.js binary, when there is one.
    :param node_version: Its version, e.g. ``"24.22.2"``.
    :param chrome_devtools_mcp: ``"1.12.0 installed"`` or ``"1.12.0 installs on first use"``.
    :param pinned_bundles: Platforms with a pinned bundle, and where the pins come from.
    :param to_do: What a person has to do, when anything.
    :param data_dir: Where everything installs.
    """

    enabled: bool
    ready: bool
    platform: str | None
    host_path: str | None
    host_version: str | None
    host_installs_on_demand: bool
    encoder: str | None
    system_needs: list[str]
    system_command: str
    node: str | None
    node_version: str | None
    chrome_devtools_mcp: str
    pinned_bundles: str
    to_do: str
    data_dir: str


def collect_status() -> BrowserStatus:
    """Check this machine for ``omnigent browser status``. Changes nothing."""
    from omnigent.browser_devtools_availability import CHROME_DEVTOOLS_MCP_VERSION
    from omnigent.runner.browser_devtools.mcp_launcher import (
        LaunchError,
        node_version,
        resolve_node,
        toolchain_ready,
    )
    from omnigent.runner.browser_host import BrowserHostSettings
    from omnigent.runner.browser_provisioning.host_bundle import HostRelease
    from omnigent.runner.browser_provisioning.installs import ProvisionError
    from omnigent.runner.browser_provisioning.runtime import check_runtime

    settings = BrowserHostSettings.from_env()
    check = check_runtime(settings)
    try:
        release = HostRelease.load()
        platforms = ", ".join(sorted(release.bundles)) or "none"
        pinned = f"{platforms} ({release.source})"
    except ProvisionError as exc:
        pinned = exc.message
    node: str | None
    try:
        node = resolve_node()
        parsed = node_version(node)
        version = ".".join(str(part) for part in parsed) if parsed else None
    except LaunchError:
        node, version = None, None
    mcp_ready = toolchain_ready()
    return BrowserStatus(
        enabled=settings.enabled,
        ready=settings.enabled and check.ready and mcp_ready,
        platform=check.platform,
        host_path=str(check.binary) if check.binary else None,
        host_version=_bundle_version(check.binary),
        host_installs_on_demand=check.host_installable,
        encoder=f"{check.encoder.kind} at {check.encoder.path}" if check.encoder else None,
        system_needs=[need.component for need in check.system_needs],
        system_command=check.system_command(),
        node=node,
        node_version=version,
        chrome_devtools_mcp=(
            f"{CHROME_DEVTOOLS_MCP_VERSION} "
            + ("installed" if mcp_ready else "installs on first use")
        ),
        pinned_bundles=pinned,
        to_do=check.explain(),
        data_dir=str(settings.browser_dir),
    )


def _bundle_version(binary: Path | None) -> str | None:
    """The version in the installed bundle's ``bundle.json``, when the host came from one."""
    if binary is None:
        return None
    manifest = binary.resolve().parent / "bundle.json"
    try:
        raw = json.loads(manifest.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as exc:
        return f"unreadable bundle.json: {exc}"
    version = raw.get("version") if isinstance(raw, dict) else None
    return version if isinstance(version, str) else None


def _print_status(status: BrowserStatus) -> None:
    def line(label: str, value: str) -> None:
        click.echo(f"{label:<22}{value}")

    line("Remote browser:", "ready" if status.ready else "not ready")
    if not status.enabled:
        line("", "turned off here (OMNIGENT_REMOTE_BROWSER=0)")
    line("Platform:", status.platform or "unsupported")
    if status.host_path:
        version = f" ({status.host_version})" if status.host_version else ""
        line("Browser host:", f"{status.host_path}{version}")
    else:
        on_demand = ", installs on first use" if status.host_installs_on_demand else ""
        line("Browser host:", f"missing{on_demand}")
    line("Encoder:", status.encoder or "missing")
    for need in status.system_needs:
        line("Needs:", need)
    if status.node:
        line("Node.js:", f"{status.node} ({status.node_version})")
    else:
        line("Node.js:", "missing, installs on first use")
    line("chrome-devtools-mcp:", status.chrome_devtools_mcp)
    line("Pinned bundles:", status.pinned_bundles)
    line("Installs into:", status.data_dir)
    if status.to_do:
        click.echo("")
        click.echo(status.to_do)
