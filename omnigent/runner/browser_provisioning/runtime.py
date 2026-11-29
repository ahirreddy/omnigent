"""What the remote browser host needs on this machine, and installing it.

:func:`check_runtime` looks without changing anything (no network): the host
binary, the encoder, and on Linux the host's shared libraries and fonts.
:func:`provision_runtime` installs Omnigent's own files (the host bundle) on
demand. System packages (x264, libraries, fonts) install only when a person
asks (``omnigent browser install --system-packages``); otherwise the error names
the command to run.
"""

from __future__ import annotations

import dataclasses
import platform
import subprocess
from collections.abc import Mapping
from pathlib import Path

from omnigent.runner.browser_host import (
    BrowserHostSettings,
    EncoderInfo,
    detect_encoder,
    locate_host_binary,
)
from omnigent.runner.browser_provisioning import host_bundle
from omnigent.runner.browser_provisioning.host_bundle import (
    HostRelease,
    build_from_source,
    build_from_source_enabled,
    ensure_host_bundle,
    installed_bundle,
    no_bundle_message,
    source_checkout,
)
from omnigent.runner.browser_provisioning.installs import (
    Progress,
    ProgressCallback,
    ProvisionError,
    runtime_platform,
)
from omnigent.runner.browser_provisioning.system_packages import (
    ENCODER_PACKAGES,
    INSTALL_COMMAND,
    PackageManager,
    Runner,
    detect_package_manager,
    font_packages,
    has_fonts,
    install_packages,
    install_permission,
    library_packages,
    missing_shared_libraries,
    refresh_empty_apt_lists,
)

ENCODER_COMPONENT = "x264"
LIBRARIES_COMPONENT = "browser host libraries"
FONTS_COMPONENT = "fonts"


@dataclasses.dataclass(frozen=True)
class RuntimeOptions:
    """How to check and provision.

    :param system_packages: A person asked Omnigent to install system packages.
    :param interactive: A person runs this at a terminal (``sudo`` may prompt).
    :param from_source: Build the host from a checkout when no bundle is pinned;
        ``OMNIGENT_BROWSER_HOST_BUILD=source`` by default.
    :param source_dir: ``browser-host/`` to build from; the checkout's by default.
    :param release: Pinned bundles; :meth:`HostRelease.load` by default.
    """

    system_packages: bool = False
    interactive: bool = False
    from_source: bool | None = None
    source_dir: Path | None = None
    release: HostRelease | None = None

    def resolved(self, env: Mapping[str, str] | None = None) -> RuntimeOptions:
        """These options with the environment's defaults filled in.

        :raises ProvisionError: When the release manifest is unreadable.
        """
        return dataclasses.replace(
            self,
            from_source=(
                build_from_source_enabled(env) if self.from_source is None else self.from_source
            ),
            release=self.release or HostRelease.load(env),
        )


@dataclasses.dataclass(frozen=True)
class SystemNeed:
    """A system package piece the host lacks.

    :param component: ``x264``, ``browser host libraries`` or ``fonts``.
    :param packages: Package names for this machine's package manager.
    :param detail: e.g. the sonames that do not load.
    """

    component: str
    packages: tuple[str, ...]
    detail: str = ""


@dataclasses.dataclass(frozen=True)
class RuntimeCheck:
    """The host's requirements on this machine.

    :param platform: Bundle platform, e.g. ``"linux-x86_64"``; ``None`` when unsupported.
    :param binary: The host binary to run, when installed.
    :param encoder: The H.264 encoder, when installed.
    :param host_installable: The missing host can be downloaded or built here.
    :param system_needs: System packages to install before the host can run.
    :param manager: The machine's package manager, when there is one.
    :param problems: What blocks the host beyond the above, each with what to do.
    :param missing_fonts: Fonts to install (Linux); pages render without text
        until they are, but the host runs.
    """

    platform: str | None
    binary: Path | None
    encoder: EncoderInfo | None
    host_installable: bool = False
    system_needs: tuple[SystemNeed, ...] = ()
    manager: PackageManager | None = None
    problems: tuple[str, ...] = ()
    missing_fonts: SystemNeed | None = None

    @property
    def ready(self) -> bool:
        """Everything is installed."""
        return self.binary is not None and self.encoder is not None and not self.system_needs

    @property
    def provisionable(self) -> bool:
        """Something is missing, and Omnigent installs all of it on demand (no system packages)."""
        return not self.ready and not self.problems and not self.system_needs

    def missing(self) -> list[str]:
        """Missing pieces, e.g. ``["browser host", "x264"]``."""
        pieces = [host_bundle.COMPONENT] if self.binary is None else []
        pieces += [need.component for need in self.system_needs]
        if self.encoder is None and not any(
            need.component == ENCODER_COMPONENT for need in self.system_needs
        ):
            pieces.append(ENCODER_COMPONENT)
        return pieces

    def system_command(self) -> str:
        """The package manager command that installs every system need, or ``""``."""
        if self.manager is None:
            return ""
        packages = [package for need in self.system_needs for package in need.packages]
        return self.manager.manual_command(list(dict.fromkeys(packages))) if packages else ""

    def explain(self) -> str:
        """What blocks the host, and what to run; ``""`` when nothing does."""
        parts = list(self.problems)
        if self.system_needs:
            needs = ", ".join(
                f"{need.component} ({need.detail})" if need.detail else need.component
                for need in self.system_needs
            )
            command = self.system_command()
            them = "it" if len(self.system_needs) == 1 else "them"
            how = (
                f"Install {them} with `{command}` (or run `{INSTALL_COMMAND}`)"
                if command
                else f"Install {them} with the machine's package manager"
            )
            parts.append(
                f"The remote browser needs {needs} on this machine. {how}, then try again."
            )
        if self.missing_fonts is not None:
            command = (
                self.manager.manual_command(self.missing_fonts.packages)
                if self.manager is not None and self.missing_fonts.packages
                else ""
            )
            how = f" with `{command}`" if command else ""
            parts.append(
                f"Fontconfig lists no fonts, so pages render without text; install fonts{how}."
            )
        return " ".join(parts)


def resolve_host_binary(
    settings: BrowserHostSettings, release: HostRelease, platform_name: str
) -> Path | None:
    """The host binary to run, or ``None`` when it must be installed.

    An explicit ``OMNIGENT_BROWSER_HOST_BIN`` or runtime dir wins. Otherwise a
    pinned bundle for the platform must be the installed one, so an upgrade
    installs the new pin; without a pin, any installed host is used.
    """
    if settings.binary is not None or settings.runtime_dir is not None:
        return locate_host_binary(settings)
    if platform_name in release.bundles:
        return installed_bundle(settings.data_dir, release, platform_name=platform_name)
    return locate_host_binary(settings)


def _host_libraries(binary: Path) -> list[Path]:
    """The files ``ldd`` checks: the host and, beside it, ``libcef.so``."""
    real = binary.resolve()
    library = real.parent / "libcef.so"
    return [real, library] if library.exists() else [real]


def check_runtime(
    settings: BrowserHostSettings,
    options: RuntimeOptions | None = None,
    *,
    env: Mapping[str, str] | None = None,
    run: Runner = subprocess.run,
) -> RuntimeCheck:
    """Report what is installed and what is missing. Changes nothing.

    :param settings: The runner's host settings.
    :param options: Sources; environment defaults otherwise.
    :param env: Environment for the defaults; :data:`os.environ` otherwise.
    :param run: Subprocess runner, for tests.
    """
    try:
        platform_name = runtime_platform()
        resolved = (options or RuntimeOptions()).resolved(env)
    except ProvisionError as exc:
        return RuntimeCheck(platform=None, binary=None, encoder=None, problems=(exc.message,))
    assert resolved.release is not None
    problems: list[str] = []
    binary = resolve_host_binary(settings, resolved.release, platform_name)
    host_problem = _host_problem(settings, resolved, platform_name) if binary is None else ""
    if host_problem:
        problems.append(host_problem)
    manager = detect_package_manager()
    needs: list[SystemNeed] = []
    encoder = detect_encoder(settings)
    if encoder is None and settings.encoder is not None:
        problems.append(
            f"The encoder {settings.encoder} (OMNIGENT_BROWSER_ENCODER) is not an executable "
            "x264, or ffmpeg built with libx264."
        )
    elif encoder is None:
        packages = ENCODER_PACKAGES[manager.name] if manager is not None else ("x264",)
        needs.append(SystemNeed(ENCODER_COMPONENT, packages))
    missing_fonts: SystemNeed | None = None
    if binary is not None and platform.system() == "Linux":
        try:
            library_need = _library_need(binary, manager, run)
            if not has_fonts(run=run):
                fonts = font_packages(manager) if manager is not None else ()
                missing_fonts = SystemNeed(FONTS_COMPONENT, fonts, "fontconfig lists none")
        except ProvisionError as exc:
            problems.append(exc.message)
        else:
            needs.extend([library_need] if library_need is not None else [])
    return RuntimeCheck(
        platform=platform_name,
        binary=binary,
        encoder=encoder,
        host_installable=binary is None and not host_problem,
        system_needs=tuple(needs),
        manager=manager,
        problems=tuple(problems),
        missing_fonts=missing_fonts,
    )


def _library_need(binary: Path, manager: PackageManager | None, run: Runner) -> SystemNeed | None:
    """The packages for the shared libraries the host cannot load, if any.

    :raises ProvisionError: When a library maps to no known package, or ldd cannot run.
    """
    missing = missing_shared_libraries(_host_libraries(binary), run=run)
    if not missing:
        return None
    packages, unmapped = library_packages(manager, missing) if manager else ([], missing)
    if unmapped:
        raise ProvisionError(
            LIBRARIES_COMPONENT,
            f"The browser host cannot load {', '.join(unmapped)}; install the packages that "
            "provide them, then try again.",
        )
    return SystemNeed(LIBRARIES_COMPONENT, tuple(packages), ", ".join(missing))


def _host_problem(
    settings: BrowserHostSettings, options: RuntimeOptions, platform_name: str
) -> str:
    if settings.binary is not None:
        return f"OMNIGENT_BROWSER_HOST_BIN names {settings.binary}, which is not executable."
    if settings.runtime_dir is not None:
        return (
            f"OMNIGENT_BROWSER_RUNTIME_DIR names {settings.runtime_dir}, which holds no "
            f"{host_bundle.HOST_BINARY_NAME}."
        )
    assert options.release is not None
    if platform_name in options.release.bundles:
        return ""
    if options.from_source and (options.source_dir or source_checkout()) is not None:
        return ""
    return no_bundle_message(options.release, platform_name)


def provision_runtime(
    settings: BrowserHostSettings,
    options: RuntimeOptions | None = None,
    *,
    progress: ProgressCallback,
    env: Mapping[str, str] | None = None,
    run: Runner = subprocess.run,
) -> RuntimeCheck:
    """Install whatever the host still needs here, then check again.

    The host bundle installs whenever it is missing. System packages install
    only with :attr:`RuntimeOptions.system_packages`.

    :returns: The check after installing; it is :attr:`RuntimeCheck.ready`.
    :raises ProvisionError: When a piece is still missing; the message says what
        to run.
    """
    resolved = (options or RuntimeOptions()).resolved(env)
    check = check_runtime(settings, resolved, env=env, run=run)
    if check.ready and not (resolved.system_packages and check.missing_fonts):
        return check
    if check.problems:
        raise ProvisionError(_first_missing(check), check.explain())
    if check.binary is None:
        resolved = _install_host(settings, resolved, progress)
        check = check_runtime(settings, resolved, env=env, run=run)
        if check.problems:
            raise ProvisionError(_first_missing(check), check.explain())
    needs = (*check.system_needs, *([check.missing_fonts] if check.missing_fonts else []))
    if needs and resolved.system_packages and check.manager is not None:
        _install_system_needs(check.manager, needs, resolved, progress, run)
        check = check_runtime(settings, resolved, env=env, run=run)
    if not check.ready:
        raise ProvisionError(_first_missing(check), check.explain())
    return check


def _first_missing(check: RuntimeCheck) -> str:
    missing = check.missing()
    return missing[0] if missing else "remote browser"


def _install_host(
    settings: BrowserHostSettings, options: RuntimeOptions, progress: ProgressCallback
) -> RuntimeOptions:
    """Download (or build) and install the host bundle; return options naming its release."""
    assert options.release is not None
    platform_name = runtime_platform()
    release = options.release
    if platform_name not in release.bundles:
        release = build_from_source(
            settings.browser_dir / "build" / platform_name,
            progress=progress,
            source_dir=options.source_dir,
        )
    ensure_host_bundle(
        settings.data_dir, progress=progress, release=release, platform_name=platform_name
    )
    return dataclasses.replace(options, release=release)


def _install_system_needs(
    manager: PackageManager,
    needs: tuple[SystemNeed, ...],
    options: RuntimeOptions,
    progress: ProgressCallback,
    run: Runner,
) -> None:
    permission = install_permission(
        manager, requested=options.system_packages, interactive=options.interactive
    )
    refresh_empty_apt_lists(
        manager, permission, component=needs[0].component, progress=progress, run=run
    )
    for need in needs:
        if not need.packages:
            continue
        progress(Progress(need.component, f"installing {', '.join(need.packages)}"))
        install_packages(
            manager,
            need.packages,
            permission,
            component=need.component,
            progress=progress,
            run=run,
        )
