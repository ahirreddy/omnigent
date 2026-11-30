"""Installing the remote browser on demand: verified downloads, atomic installs, policy.

Bundles are built from the fake browser host with the real packer
(``browser-host/scripts/package_bundle.py``) and served from ``file://``
URLs or an ``httpx.MockTransport``, so nothing here touches the network.
"""

from __future__ import annotations

import asyncio
import dataclasses
import hashlib
import io
import json
import plistlib
import subprocess
import tarfile
import threading
from collections.abc import Iterator
from pathlib import Path

import httpx
import pytest
import zstandard

from omnigent.runner.browser_devtools import mcp_launcher
from omnigent.runner.browser_devtools.mcp_launcher import LaunchError, resolve_or_install_node
from omnigent.runner.browser_host import BrowserHostError, BrowserHostManager, BrowserHostSettings
from omnigent.runner.browser_provisioning import node as node_module
from omnigent.runner.browser_provisioning import runtime, session_prep
from omnigent.runner.browser_provisioning.download import download_verified
from omnigent.runner.browser_provisioning.host_bundle import (
    ENV_MANIFEST,
    HostRelease,
    ensure_host_bundle,
    installed_bundle,
)
from omnigent.runner.browser_provisioning.installs import (
    ChecksumMismatchError,
    Progress,
    ProgressCallback,
    ProvisionError,
    extract_archive,
    install_atomically,
    runtime_platform,
)
from omnigent.runner.browser_provisioning.session_prep import SessionBrowserPreparer
from omnigent.runner.browser_provisioning.system_packages import (
    InstallPermission,
    PackageManager,
    install_packages,
    install_permission,
    library_packages,
)
from tests._helpers.fake_browser_host import (
    build_fake_host_bundle,
    load_bundle_packer,
    stop_fake_browser_hosts,
)


def _quiet(_progress: Progress) -> None:
    pass


def _build_fake_bundle(root: Path) -> Path:
    """This platform's bundle of the fake host; returns its manifest."""
    return build_fake_host_bundle(root, platform_name=runtime_platform())


@pytest.fixture(autouse=True)
def _no_linux_system_checks(monkeypatch: pytest.MonkeyPatch) -> None:
    """The fake host loads no libraries; a test machine's fonts are not under test."""
    monkeypatch.setattr(runtime, "missing_shared_libraries", lambda _paths, run=None: [])
    monkeypatch.setattr(runtime, "has_fonts", lambda run=None: True)


def test_platform_names_cover_the_three_bundles() -> None:
    assert runtime_platform("Linux", "x86_64") == "linux-x86_64"
    assert runtime_platform("Linux", "amd64") == "linux-x86_64"
    assert runtime_platform("Linux", "aarch64") == "linux-arm64"
    assert runtime_platform("Darwin", "arm64") == "darwin-arm64"
    with pytest.raises(ProvisionError, match="this machine is darwin x86_64"):
        runtime_platform("Darwin", "x86_64")


# ---- downloads ---------------------------------------------------------------------------


def _mock_client(body: bytes, counter: list[int], status: int = 200) -> httpx.Client:
    def handler(request: httpx.Request) -> httpx.Response:
        counter.append(1)
        return httpx.Response(status, content=body)

    return httpx.Client(transport=httpx.MockTransport(handler))


def test_a_checksum_mismatch_deletes_the_download(tmp_path: Path) -> None:
    calls: list[int] = []
    destination = tmp_path / "bundle.tar.zst"
    with pytest.raises(ChecksumMismatchError, match="failed verification"):
        download_verified(
            "https://downloads.example.com/bundle.tar.zst",
            destination,
            sha256="0" * 64,
            component="browser host",
            progress=_quiet,
            client=_mock_client(b"tampered", calls),
        )
    assert not destination.exists()
    assert list(tmp_path.iterdir()) == []


def test_a_verified_file_is_reused_and_a_pinned_size_caps_the_body(tmp_path: Path) -> None:
    body = b"bundle bytes"
    digest = hashlib.sha256(body).hexdigest()
    calls: list[int] = []
    destination = tmp_path / "bundle.tar.zst"
    for _ in range(2):
        download_verified(
            "https://downloads.example.com/bundle.tar.zst",
            destination,
            sha256=digest,
            size=len(body),
            component="browser host",
            progress=_quiet,
            client=_mock_client(body, calls),
        )
    assert destination.read_bytes() == body and len(calls) == 1
    with pytest.raises(ChecksumMismatchError, match="exceeded 4 bytes"):
        download_verified(
            "https://downloads.example.com/other.tar.zst",
            tmp_path / "other.tar.zst",
            sha256=digest,
            size=4,
            component="browser host",
            progress=_quiet,
            client=_mock_client(body, calls),
        )


def test_an_http_error_names_the_url(tmp_path: Path) -> None:
    with pytest.raises(ProvisionError, match="HTTP 404") as raised:
        download_verified(
            "https://downloads.example.com/missing.tar.zst",
            tmp_path / "missing.tar.zst",
            sha256="0" * 64,
            component="browser host",
            progress=_quiet,
            client=_mock_client(b"", [], status=404),
        )
    assert "downloads.example.com/missing.tar.zst" in raised.value.message


# ---- atomic installs and archives ----------------------------------------------------------


def test_a_broken_partial_install_is_detected_and_redone(tmp_path: Path) -> None:
    root = tmp_path / "runtime"
    broken = root / "1.0"
    broken.mkdir(parents=True)
    (broken / "half-written").write_text("x")
    populated: list[Path] = []

    def populate(staging: Path) -> None:
        populated.append(staging)
        (staging / "tool").write_text("#!/bin/sh\n")
        (staging / "tool").chmod(0o755)

    def install() -> Path:
        return install_atomically(
            root=root,
            name="1.0",
            marker={"sha256": "abc"},
            populate=populate,
            component="tool",
            executables=("tool",),
        )

    assert install() == broken
    assert not (broken / "half-written").exists() and (broken / "tool").is_file()
    # Complete now: a second call does nothing.
    install()
    assert len(populated) == 1
    # A required file deleted later makes it incomplete again.
    (broken / "tool").unlink()
    install()
    assert len(populated) == 2
    assert sorted(path.name for path in root.iterdir()) == [".1.0.lock", "1.0"]


def test_a_failed_populate_leaves_nothing_behind(tmp_path: Path) -> None:
    root = tmp_path / "runtime"

    def populate(staging: Path) -> None:
        (staging / "partial").write_text("x")
        raise ProvisionError("tool", "disk full")

    with pytest.raises(ProvisionError, match="disk full"):
        install_atomically(
            root=root, name="1.0", marker={"sha256": "abc"}, populate=populate, component="tool"
        )
    assert sorted(path.name for path in root.iterdir()) == [".1.0.lock"]


def test_concurrent_installs_build_once(tmp_path: Path) -> None:
    root = tmp_path / "runtime"
    entered = threading.Event()
    release = threading.Event()
    builds: list[int] = []

    def populate(staging: Path) -> None:
        builds.append(1)
        entered.set()
        assert release.wait(10)
        (staging / "done").write_text("ok")

    results: list[Path] = []

    def install() -> None:
        results.append(
            install_atomically(
                root=root,
                name="1.0",
                marker={"sha256": "abc"},
                populate=populate,
                component="tool",
                required=("done",),
            )
        )

    first = threading.Thread(target=install)
    first.start()
    assert entered.wait(10)
    second = threading.Thread(target=install)
    second.start()
    release.set()
    first.join(10)
    second.join(10)
    assert builds == [1]
    assert results == [root / "1.0", root / "1.0"]


def _tar_zst(path: Path, members: dict[str, bytes]) -> Path:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w") as tar:
        for name, data in members.items():
            info = tarfile.TarInfo(name)
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
    path.write_bytes(zstandard.ZstdCompressor().compress(buffer.getvalue()))
    return path


def test_archives_strip_their_top_directory_and_refuse_escapes(tmp_path: Path) -> None:
    good = _tar_zst(tmp_path / "good.tar.zst", {"node-v1/bin/node": b"node"})
    target = tmp_path / "out"
    target.mkdir()
    extract_archive(good, target, component="Node.js", strip_components=1)
    assert (target / "bin" / "node").read_bytes() == b"node"

    evil = _tar_zst(tmp_path / "evil.tar.zst", {"../escaped": b"x"})
    with pytest.raises(ProvisionError, match=r"Unpacking evil\.tar\.zst failed"):
        extract_archive(evil, tmp_path / "out", component="browser host")
    assert not (tmp_path / "escaped").exists()


# ---- host bundles ------------------------------------------------------------------------


def test_a_bundle_installs_once_from_a_local_manifest(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    manifest = _build_fake_bundle(tmp_path / "release")
    monkeypatch.setenv(ENV_MANIFEST, str(manifest))
    release = HostRelease.load()
    data_dir = tmp_path / "data"
    assert installed_bundle(data_dir, release) is None

    binary = ensure_host_bundle(data_dir, progress=_quiet, release=release)

    assert binary.is_file() and installed_bundle(data_dir, release) == binary
    current = data_dir / "browser" / "runtime" / "current"
    assert (current / "omnigent-browser-host").resolve() == binary.resolve()
    bundle = json.loads((binary.parent / "bundle.json").read_text())
    assert bundle["version"] == "0.0.1" and bundle["platform"] == runtime_platform()
    notices = sorted(path.name for path in (binary.parent / "licenses").iterdir())
    assert notices == sorted(load_bundle_packer().REQUIRED_NOTICES)
    # The archive is deleted once unpacked; a second call reuses the install.
    assert not any((data_dir / "browser" / "runtime" / "downloads").iterdir())
    assert ensure_host_bundle(data_dir, progress=_quiet, release=release) == binary


def test_packing_needs_every_license_notice_and_never_ships_x264(tmp_path: Path) -> None:
    packer = load_bundle_packer()
    built = tmp_path / "built"
    built.mkdir()
    (built / "omnigent-browser-host").write_text("host")
    notices = tmp_path / "notices"
    notices.mkdir()
    args = ["--host-dir", str(built), "--platform", "linux-x86_64", "--version", "1"]
    args += ["--cef-version", "test", "--commit", "test", "--out", str(tmp_path)]
    for name in packer.REQUIRED_NOTICES:
        (notices / name).write_text(name)
        args += ["--notice", f"{name}={notices / name}"]

    with pytest.raises(SystemExit, match=r"missing license notices: libjpeg-turbo-LICENSE\.txt$"):
        packer.main(args[:-2])
    (notices / "cef-LICENSE.txt").write_text("")
    with pytest.raises(SystemExit, match=r"notice cef-LICENSE\.txt \(.*\) is missing or empty"):
        packer.main(args)
    (notices / "cef-LICENSE.txt").write_text("cef")
    (built / "libx264.so.164").write_text("encoder")
    with pytest.raises(SystemExit, match=r"refusing to ship x264: libx264\.so\.164$"):
        packer.main(args)
    assert not list(tmp_path.glob("*.tar.zst*"))


def test_a_linux_bundle_needing_a_newer_glibc_than_the_floor_is_refused(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    packer = load_bundle_packer()
    built = tmp_path / "built"
    built.mkdir()
    (built / "omnigent-browser-host").write_bytes(b"\x7fELF host")
    (built / "icudtl.dat").write_bytes(b"data")
    # What objdump -T prints: what the file defines carries versions too; only *UND* counts.
    symbols = (
        "0000000000000000      DF *UND*  0000000000000000 (GLIBC_2.34) __libc_start_main\n"
        "0000000000000000      DF *UND*  0000000000000000 (GLIBC_2.38) __isoc23_strtol\n"
        "0000000000001000 g    DF .text  0000000000000010 (GLIBC_2.40) exported\n"
    )
    monkeypatch.setattr(packer, "_dynamic_symbols", lambda path: symbols)
    notices = tmp_path / "notices"
    notices.mkdir()
    args = ["--host-dir", str(built), "--platform", "linux-x86_64", "--version", "1"]
    args += ["--cef-version", "test", "--commit", "test", "--out", str(tmp_path)]
    for name in packer.REQUIRED_NOTICES:
        (notices / name).write_text(name)
        args += ["--notice", f"{name}={notices / name}"]

    with pytest.raises(
        SystemExit, match=r"glibc floor 2\.31: omnigent-browser-host needs GLIBC_2\.38\."
    ):
        packer.main(args)
    assert not list(tmp_path.glob("*.tar.zst*"))
    assert packer.main([*args, "--max-glibc", "2.38"]) == 0


def test_mac_bundle_checks_the_jpeg_objects_and_helpers_against_its_plist(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    packer = load_bundle_packer()
    host = "omnigent-browser-host"
    contents = tmp_path / f"{host}.app/Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps({"LSMinimumSystemVersion": "13.0"}))
    (tmp_path / host).write_text("#!/bin/sh\n")
    executable = contents / "MacOS" / host
    helper = contents / "MacOS" / "helper"
    archive = tmp_path / "libjpeg.a"
    for path in (executable, helper):
        path.write_bytes(bytes.fromhex("cffaedfe"))
    targets = {archive: ["13.0", "26.0"], executable: ["13.0"], helper: ["13.0"]}

    def objdump(args: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        assert args[:-1] == [
            "xcrun",
            "llvm-objdump",
            "--macho",
            "--arch=arm64",
            "--private-headers",
        ]
        output = ""
        for index, target in enumerate(targets[Path(args[-1])]):
            member = f"({index}.o)" if Path(args[-1]) == archive else ""
            output += f"{args[-1]}{member}:\nLoad command 1\n"
            if target:
                output += "      cmd LC_BUILD_VERSION\n  cmdsize 24\n platform macos\n"
                output += f"      sdk 27.0\n    minos {target}\n"
        return subprocess.CompletedProcess(args, 0, stdout=output)

    monkeypatch.setattr(subprocess, "run", objdump)
    with pytest.raises(SystemExit, match="--macos-jpeg is required"):
        packer.check_macos_floor(tmp_path, None)
    with pytest.raises(SystemExit, match=r"libjpeg\.a\(1\.o\) needs macOS 26\.0, above 13\.0"):
        packer.check_macos_floor(tmp_path, archive)
    targets[archive][1] = ""
    with pytest.raises(
        SystemExit, match=r"missing arm64 macOS deployment target.*libjpeg\.a\(1\.o\)"
    ):
        packer.check_macos_floor(tmp_path, archive)
    targets[archive][1] = "13.0.0"
    targets[helper][0] = "14.0"
    with pytest.raises(SystemExit, match=r"helper needs macOS 14\.0"):
        packer.check_macos_floor(tmp_path, archive)
    targets[helper][0] = "12.0"
    packer.check_macos_floor(tmp_path, archive)


def test_a_tampered_bundle_is_never_installed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    manifest = _build_fake_bundle(tmp_path / "release")
    raw = json.loads(manifest.read_text())
    entry = raw["bundles"][runtime_platform()]
    archive = manifest.parent / entry["file"]
    archive.write_bytes(archive.read_bytes() + b"tampered")
    entry["size"] = archive.stat().st_size
    manifest.write_text(json.dumps(raw))
    monkeypatch.setenv(ENV_MANIFEST, str(manifest))
    data_dir = tmp_path / "data"

    with pytest.raises(ChecksumMismatchError):
        ensure_host_bundle(data_dir, progress=_quiet, release=HostRelease.load())

    runtime_root = data_dir / "browser" / "runtime"
    assert not (runtime_root / "current").exists()
    assert [path.name for path in runtime_root.iterdir() if not path.name.startswith(".")] == [
        "downloads"
    ]


def test_manifests_must_be_local_and_the_release_url_can_be_replaced(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv(ENV_MANIFEST, "https://downloads.example.com/manifest.json")
    with pytest.raises(ProvisionError, match="must be a local file"):
        HostRelease.load()
    monkeypatch.delenv(ENV_MANIFEST)
    pinned = HostRelease.load()
    assert pinned.source == "pinned"
    assert {"darwin-arm64", "linux-arm64", "linux-x86_64"} <= pinned.bundles.keys()
    assert all(pinned.url_for(entry).startswith("https://") for entry in pinned.bundles.values())
    release = HostRelease.from_json(
        {"version": "1", "bundles": {"x": {"file": "b+1.tar.zst", "sha256": "a" * 64}}},
        source="pinned",
    )
    with pytest.raises(ProvisionError, match="No download location"):
        release.url_for(release.bundles["x"])
    monkeypatch.setenv("OMNIGENT_BROWSER_HOST_RELEASE_URL", "https://mirror.example.com/rb/")
    mirror = HostRelease.load().release_url
    assert mirror == "https://mirror.example.com/rb/"
    mirrored = dataclasses.replace(release, release_url=mirror)
    assert mirrored.url_for(release.bundles["x"]) == "https://mirror.example.com/rb/b%2B1.tar.zst"


# ---- system packages ---------------------------------------------------------------------


def test_system_packages_install_only_when_asked() -> None:
    apt = PackageManager("apt", "/usr/bin/apt-get")
    brew = PackageManager("brew", "/opt/homebrew/bin/brew")
    assert not install_permission(apt, requested=False, euid=0).allowed
    assert not install_permission(brew, requested=False, euid=501).allowed
    assert install_permission(apt, requested=True, euid=0) == InstallPermission(True)
    assert install_permission(
        apt, requested=True, euid=1000, which=lambda _name: "/usr/bin/sudo"
    ) == InstallPermission(True, sudo=("sudo", "-n"))
    assert install_permission(
        apt, requested=True, interactive=True, euid=1000, which=lambda _name: "/usr/bin/sudo"
    ) == InstallPermission(True, sudo=("sudo",))
    assert not install_permission(apt, requested=True, euid=1000, which=lambda _name: None).allowed
    assert not install_permission(brew, requested=True, euid=0).allowed


def test_a_refused_install_names_the_command(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(
        "omnigent.runner.browser_provisioning.system_packages.apt_lists_empty", lambda: False
    )
    apt = PackageManager("apt", "/usr/bin/apt-get")
    calls: list[list[str]] = []

    def run(argv: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        calls.append(argv)
        return subprocess.CompletedProcess(argv, 0, "", "")

    permission = install_permission(apt, requested=False, euid=0)
    with pytest.raises(ProvisionError) as raised:
        install_packages(apt, ["x264"], permission, component="x264", progress=_quiet, run=run)
    assert "`sudo apt-get install x264`" in raised.value.message
    assert calls == []


def test_apt_refreshes_stale_lists_once() -> None:
    apt = PackageManager("apt", "/usr/bin/apt-get")
    calls: list[list[str]] = []

    def run(argv: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        calls.append(argv)
        if argv[-1] == "x264" and len(calls) == 1:
            return subprocess.CompletedProcess(argv, 100, "", "E: Unable to locate package x264")
        return subprocess.CompletedProcess(argv, 0, "", "")

    install_packages(
        apt, ["x264"], InstallPermission(True), component="x264", progress=_quiet, run=run
    )
    assert [argv[1] for argv in calls] == ["install", "update", "install"]


def test_library_packages_follow_the_distro() -> None:
    apt = PackageManager("apt", "/usr/bin/apt-get")
    sonames = ["libasound.so.2", "libnss3.so", "libmystery.so.9"]
    noble = {"ID": "ubuntu", "VERSION_ID": "24.04"}
    jammy = {"ID": "ubuntu", "VERSION_ID": "22.04"}
    assert library_packages(apt, sonames, os_release=noble) == (
        ["libasound2t64", "libnss3"],
        ["libmystery.so.9"],
    )
    assert library_packages(apt, sonames[:2], os_release=jammy) == (["libasound2", "libnss3"], [])
    dnf = PackageManager("dnf", "/usr/bin/dnf")
    assert library_packages(dnf, ["libnss3.so"]) == (["libnss3.so()(64bit)"], [])
    with pytest.raises(ProvisionError, match="musl"):
        library_packages(PackageManager("apk", "/sbin/apk"), ["libnss3.so"])


# ---- the runtime: host from the manifest, x264 only when asked ---------------------------


def _settings(tmp_path: Path, *, extra_args: tuple[str, ...] = ()) -> BrowserHostSettings:
    return BrowserHostSettings(
        enabled=True,
        data_dir=tmp_path / "data",
        encoder_dirs=(tmp_path / "encoders",),
        start_timeout_s=20,
        extra_args=extra_args,
    )


def _fake_brew(tmp_path: Path) -> PackageManager:
    """A Homebrew whose ``install x264`` drops an x264 into the settings' encoder dir."""
    brew = tmp_path / "fake-brew"
    x264 = tmp_path / "encoders" / "x264"
    brew.write_text(
        f'#!/bin/sh\n/bin/mkdir -p "{x264.parent}"\n'
        f'printf "#!/bin/sh\\nexit 0\\n" > "{x264}"\n/bin/chmod +x "{x264}"\n'
    )
    brew.chmod(0o755)
    return PackageManager("brew", str(brew))


def test_a_runner_installs_the_host_and_names_the_x264_command(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv(ENV_MANIFEST, str(_build_fake_bundle(tmp_path / "release")))
    monkeypatch.setenv("PATH", str(tmp_path / "empty"))
    monkeypatch.setattr(runtime, "detect_package_manager", lambda: _fake_brew(tmp_path))
    # Whoever runs the suite (root in a container, or not): only the request matters.
    monkeypatch.setattr(
        runtime,
        "install_permission",
        lambda _manager, *, requested, interactive=False: InstallPermission(requested),
    )
    settings = _settings(tmp_path)

    before = runtime.check_runtime(settings)
    assert before.host_installable and not before.provisionable
    assert [need.component for need in before.system_needs] == ["x264"]

    with pytest.raises(ProvisionError) as raised:
        runtime.provision_runtime(settings, progress=_quiet)
    assert "`brew install x264`" in raised.value.message
    assert "omnigent browser install --system-packages" in raised.value.message
    after = runtime.check_runtime(settings)
    assert after.binary is not None and after.encoder is None
    assert not (tmp_path / "encoders" / "x264").exists()

    ready = runtime.provision_runtime(
        settings, runtime.RuntimeOptions(system_packages=True), progress=_quiet
    )
    assert ready.ready and ready.encoder is not None
    assert ready.encoder.path == tmp_path / "encoders" / "x264"


@pytest.mark.parametrize("has_x264", [True, False])
async def test_the_runner_hello_offers_a_browser_it_can_install(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, has_x264: bool
) -> None:
    """A missing host installs on demand; a missing x264 needs a person, so nothing is offered."""
    from omnigent.runner import browser_host
    from omnigent.runner.transports.ws_tunnel.serve import _send_hello

    monkeypatch.setenv(ENV_MANIFEST, str(_build_fake_bundle(tmp_path / "release")))
    monkeypatch.setenv("OMNIGENT_DATA_DIR", str(tmp_path / "data"))
    monkeypatch.setenv("PATH", str(tmp_path / "empty"))
    tools = tmp_path / "tools"
    tools.mkdir()
    if has_x264:
        (tools / "x264").write_text("#!/bin/sh\nexit 0\n")
        (tools / "x264").chmod(0o755)
    monkeypatch.setenv("OMNIGENT_BROWSER_ENCODER", str(tools / "x264"))
    monkeypatch.setattr(browser_host, "_hello_capabilities_cache", None)
    sent: list[str] = []

    async def send_text(text: str) -> None:
        sent.append(text)

    await _send_hello(send_text, "0.0.0")
    assert ("remote_browser" in json.loads(sent[0])["capabilities"]) is has_x264


def test_without_a_pinned_bundle_the_runner_says_how_to_get_one(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    manifest = tmp_path / "empty-release.json"
    manifest.write_text('{"bundles": {}}')
    monkeypatch.setenv(ENV_MANIFEST, str(manifest))
    monkeypatch.delenv("OMNIGENT_BROWSER_HOST_BUILD", raising=False)
    encoder = tmp_path / "encoders" / "x264"
    encoder.parent.mkdir()
    encoder.write_text("#!/bin/sh\n")
    encoder.chmod(0o755)
    check = runtime.check_runtime(_settings(tmp_path))
    assert check.binary is None and not check.host_installable
    assert "omnigent browser install --from-source" in check.explain()


# ---- the manager: one install shared by concurrent requests -------------------------------


@pytest.fixture
def provisioning_manager(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> Iterator[BrowserHostManager]:
    monkeypatch.setenv(ENV_MANIFEST, str(_build_fake_bundle(tmp_path / "release")))
    encoder = tmp_path / "encoders" / "x264"
    encoder.parent.mkdir()
    encoder.write_text("#!/bin/sh\nexit 0\n")
    encoder.chmod(0o755)
    manager = BrowserHostManager(_settings(tmp_path, extra_args=("--idle-exit-seconds", "60")))
    yield manager
    stop_fake_browser_hosts(manager.settings.browser_dir)


async def test_concurrent_tabs_share_one_install_then_start_the_host(
    provisioning_manager: BrowserHostManager, monkeypatch: pytest.MonkeyPatch
) -> None:
    real = runtime.provision_runtime
    calls: list[int] = []
    gate = threading.Event()

    def slow_provision(
        settings: BrowserHostSettings, *, progress: ProgressCallback
    ) -> runtime.RuntimeCheck:
        calls.append(1)
        assert gate.wait(10)
        return real(settings, progress=progress)

    monkeypatch.setattr(runtime, "provision_runtime", slow_provision)
    assert (await provisioning_manager.availability()).installable

    first = asyncio.create_task(provisioning_manager.create_tab("conv_a"))
    second = asyncio.create_task(provisioning_manager.create_tab("conv_b"))
    while not calls:
        await asyncio.sleep(0.01)
    installing = await provisioning_manager.availability()
    assert installing.status == "installing" and "being installed" in installing.message
    gate.set()
    tabs = await asyncio.gather(first, second)

    assert calls == [1]
    assert {tab["session_id"] for tab in tabs} == {"conv_a", "conv_b"}
    assert (await provisioning_manager.availability()).status == "available"


async def test_a_slow_install_answers_with_its_progress_and_a_failure_with_its_reason(
    provisioning_manager: BrowserHostManager, monkeypatch: pytest.MonkeyPatch
) -> None:
    gate = threading.Event()

    def stalled(_settings: BrowserHostSettings, *, progress: ProgressCallback) -> None:
        progress(Progress("browser host", "downloading (48 of 180 MB)", 0.27))
        assert gate.wait(10)
        raise ProvisionError("browser host", "Downloading the browser host failed: HTTP 503.")

    monkeypatch.setattr(runtime, "provision_runtime", stalled)
    with pytest.raises(BrowserHostError) as waiting:
        await provisioning_manager.ensure_available(wait_s=0.5)
    assert "downloading (48 of 180 MB)" in waiting.value.message
    assert "Try again in a minute" in waiting.value.message

    gate.set()
    with pytest.raises(BrowserHostError, match="HTTP 503"):
        await provisioning_manager.ensure_available(wait_s=5)
    listed = await provisioning_manager.availability()
    assert listed.status == "not_installed" and "HTTP 503" in listed.message


# ---- Node.js -----------------------------------------------------------------------------


def test_node_installs_from_a_mirror_when_none_runs(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    platform_name = runtime_platform()
    name = f"node-v{node_module.NODE_VERSION}-test"
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as tar:
        for member, body, mode in (
            ("bin/node", f"#!/bin/sh\necho v{node_module.NODE_VERSION}\n", 0o755),
            ("lib/node_modules/npm/bin/npm-cli.js", "// npm\n", 0o644),
        ):
            info = tarfile.TarInfo(f"{name}/{member}")
            info.size, info.mode = len(body), mode
            tar.addfile(info, io.BytesIO(body.encode()))
        link = tarfile.TarInfo(f"{name}/bin/npm")
        link.type, link.linkname = tarfile.SYMTYPE, "../lib/node_modules/npm/bin/npm-cli.js"
        tar.addfile(link)
    mirror = tmp_path / "mirror" / f"v{node_module.NODE_VERSION}"
    mirror.mkdir(parents=True)
    (mirror / f"{name}.tar.gz").write_bytes(buffer.getvalue())
    digest = hashlib.sha256(buffer.getvalue()).hexdigest()
    monkeypatch.setattr(node_module, "_NODE_BUILDS", {platform_name: ("test", digest)})
    monkeypatch.setenv("OMNIGENT_NODE_MIRROR", (tmp_path / "mirror").as_uri())
    monkeypatch.setenv("OMNIGENT_DATA_DIR", str(tmp_path / "data"))
    monkeypatch.setattr(mcp_launcher, "resolve_cli_binary", lambda *_args, **_kwargs: None)
    monkeypatch.setattr(mcp_launcher, "node_install_dirs", list)

    node = resolve_or_install_node(_quiet)

    assert node == str(node_module.installed_node(tmp_path / "data"))
    # Found among the candidates afterwards: no second download.
    (mirror / f"{name}.tar.gz").unlink()
    assert resolve_or_install_node(_quiet) == node


def test_a_failed_node_install_says_both_what_was_missing_and_why(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(mcp_launcher, "resolve_cli_binary", lambda *_args, **_kwargs: None)
    monkeypatch.setattr(mcp_launcher, "node_install_dirs", list)
    monkeypatch.setenv("OMNIGENT_DATA_DIR", str(tmp_path / "data"))
    monkeypatch.setenv("OMNIGENT_NODE_MIRROR", (tmp_path / "nowhere").as_uri())

    with pytest.raises(LaunchError) as raised:
        resolve_or_install_node(_quiet)

    message = str(raised.value)
    assert "none was found" in message and "does not exist" in message


# ---- session status: the app sees the install as chrome_devtools starting --------------


def _recording_server(posted: list[dict[str, object]]) -> httpx.AsyncClient:
    def handler(request: httpx.Request) -> httpx.Response:
        posted.append(json.loads(request.content))
        return httpx.Response(202, json={"queued": False})

    return httpx.AsyncClient(
        transport=httpx.MockTransport(handler), base_url="http://server.example.com"
    )


def _startup(posted: list[dict[str, object]]) -> list[object]:
    states: list[object] = []
    for body in posted:
        assert body["type"] == "external_mcp_startup"
        data = body["data"]
        assert isinstance(data, dict) and data["merge"] is True
        states.append(data["servers"]["chrome_devtools"])
    return states


async def test_a_session_shows_the_install_and_then_ready(
    provisioning_manager: BrowserHostManager, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(session_prep, "toolchain_ready", lambda: True)
    posted: list[dict[str, object]] = []
    async with _recording_server(posted) as server:
        preparer = SessionBrowserPreparer(provisioning_manager, server)
        preparer.prepare("conv_a")
        await preparer.wait("conv_a")
        assert _startup(posted) == [{"status": "starting"}, {"status": "ready"}]
        # Installed now: another session reports nothing.
        preparer.prepare("conv_b")
        await preparer.wait("conv_b")
    assert len(posted) == 2


async def test_a_session_that_needs_x264_shows_the_command(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setenv(ENV_MANIFEST, str(_build_fake_bundle(tmp_path / "release")))
    monkeypatch.setenv("PATH", str(tmp_path / "empty"))
    monkeypatch.setattr(runtime, "detect_package_manager", lambda: _fake_brew(tmp_path))
    monkeypatch.setattr(session_prep, "toolchain_ready", lambda: True)
    posted: list[dict[str, object]] = []
    manager = BrowserHostManager(_settings(tmp_path))
    async with _recording_server(posted) as server:
        preparer = SessionBrowserPreparer(manager, server)
        preparer.prepare("conv_a")
        await preparer.wait("conv_a")
        # A failure is not retried on every turn.
        preparer.prepare("conv_a")
        await preparer.wait("conv_a")
    states = _startup(posted)
    assert states[0] == {"status": "starting"}
    failed = states[1]
    assert isinstance(failed, dict) and failed["status"] == "failed"
    assert "`brew install x264`" in str(failed["error"])
    assert len(states) == 2
    # The host itself installed; only the system package is left to the person.
    assert (await manager.availability()).binary is not None


async def test_a_local_only_session_does_not_install_the_host(
    provisioning_manager: BrowserHostManager, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(session_prep, "toolchain_ready", lambda: True)
    posted: list[dict[str, object]] = []

    async def labels(_session_id: str) -> dict[str, str]:
        return {"omnigent.browser_target": "local"}

    async with _recording_server(posted) as server:
        preparer = SessionBrowserPreparer(provisioning_manager, server, labels=labels)
        preparer.prepare("conv_a")
        await preparer.wait("conv_a")
    assert posted == []
    assert (await provisioning_manager.availability()).binary is None
