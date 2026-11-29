"""``omnigent browser install`` and ``status`` against a local bundle manifest."""

from __future__ import annotations

import json
from pathlib import Path

import pytest
from click.testing import CliRunner

from omnigent.cli_browser import browser
from omnigent.runner.browser_provisioning import runtime
from omnigent.runner.browser_provisioning.host_bundle import ENV_BUILD, ENV_MANIFEST
from omnigent.runner.browser_provisioning.installs import runtime_platform
from tests._helpers.fake_browser_host import build_fake_host_bundle, install_fake_browser_host


@pytest.fixture(autouse=True)
def _isolated(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("OMNIGENT_DATA_DIR", str(tmp_path / "data"))
    monkeypatch.delenv(ENV_MANIFEST, raising=False)
    monkeypatch.delenv(ENV_BUILD, raising=False)
    # The fake host loads no libraries; the test machine's fonts are not under test.
    monkeypatch.setattr(runtime, "missing_shared_libraries", lambda _paths, run=None: [])
    monkeypatch.setattr(runtime, "has_fonts", lambda run=None: True)


def test_install_puts_the_host_in_place_and_status_reports_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    manifest = build_fake_host_bundle(tmp_path / "release", platform_name=runtime_platform())
    monkeypatch.setenv(ENV_MANIFEST, str(manifest))
    _host, encoder = install_fake_browser_host(tmp_path / "tools")
    monkeypatch.setenv("OMNIGENT_BROWSER_ENCODER", str(encoder))

    installed = CliRunner().invoke(browser, ["install", "--skip-toolchain"])
    assert installed.exit_code == 0, installed.output
    assert "browser host: installing omnigent-browser-host 0.0.1" in installed.output

    status = json.loads(CliRunner().invoke(browser, ["status", "--json"]).output)
    assert status["host_path"].endswith("omnigent-browser-host")
    assert status["host_version"] == "0.0.1"
    assert status["encoder"] == f"x264 at {encoder}"
    assert status["system_needs"] == [] and status["to_do"] == ""


def test_install_without_a_pinned_bundle_says_how_to_build_one() -> None:
    result = CliRunner().invoke(browser, ["install", "--skip-toolchain"])
    assert result.exit_code == 1
    assert "omnigent browser install --from-source" in result.output
