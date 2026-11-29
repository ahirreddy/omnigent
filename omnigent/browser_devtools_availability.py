"""Give a session's agent Chrome DevTools MCP in place of the ``browser_*`` tools.

The server turns the feature on per bundle download (``X-Omnigent-Browser-Devtools``);
the runner then adds a per-session stdio MCP server that runs Google's
``chrome-devtools-mcp`` against the runner's scoped CDP proxy.
"""

from __future__ import annotations

import sys
from dataclasses import replace
from pathlib import Path
from typing import Final

from omnigent.spec.types import AgentSpec, MCPServerConfig

BROWSER_DEVTOOLS_HEADER: Final[str] = "X-Omnigent-Browser-Devtools"
BROWSER_DEVTOOLS_SERVER_NAME: Final[str] = "chrome_devtools"
CHROME_DEVTOOLS_MCP_NAME: Final[str] = "chrome-devtools-mcp"
# Published 2026-10-22: older than the dependency cooldown, so package mirrors
# that embargo new releases already serve it.
CHROME_DEVTOOLS_MCP_VERSION: Final[str] = "1.12.0"
CHROME_DEVTOOLS_MCP_PACKAGE: Final[str] = (
    f"{CHROME_DEVTOOLS_MCP_NAME}@{CHROME_DEVTOOLS_MCP_VERSION}"
)
_LAUNCHER_MODULE: Final[str] = "omnigent.runner.browser_devtools.mcp_launcher"
# Performance traces can take minutes.
BROWSER_DEVTOOLS_TOOL_TIMEOUT_S: Final[int] = 180
# Marks the injected server, so an author's own ``chrome_devtools`` entry is told apart.
BROWSER_DEVTOOLS_MARKER_ENV: Final[str] = "OMNIGENT_BROWSER_DEVTOOLS"
# Which browser the session's agent uses: ``local`` (the owner's Mac app), ``remote`` (the
# runner's browser host) or ``auto`` (absent or empty).
BROWSER_TARGET_LABEL: Final[str] = "omnigent.browser_target"
BROWSER_TARGETS: Final[frozenset[str]] = frozenset({"auto", "local", "remote"})


def browser_devtools_server(endpoint: str) -> MCPServerConfig:
    """The stdio MCP server that runs ``chrome-devtools-mcp`` against *endpoint*.

    The runner's own interpreter starts Omnigent's launcher, which finds Node.js,
    installs the pinned release into the data dir once, and becomes the server.

    :param endpoint: The session's proxy URL, e.g.
        ``"ws://127.0.0.1:52341/devtools/browser/conv_abc.1f2e"``.
    :returns: The server config.
    """
    # The host can run from a checkout alongside a different installed distribution.
    # Pin the child to the same framework and keep the session working directory isolated.
    framework_root = Path(__file__).resolve().parent.parent
    launch = (
        f"import sys; sys.path.insert(0, {str(framework_root)!r}); "
        f"from {_LAUNCHER_MODULE} import main; main()"
    )
    return MCPServerConfig(
        name=BROWSER_DEVTOOLS_SERVER_NAME,
        transport="stdio",
        command=sys.executable,
        args=["-I", "-c", launch, "--ws-endpoint", endpoint],
        env={
            BROWSER_DEVTOOLS_MARKER_ENV: "1",
            "CHROME_DEVTOOLS_MCP_NO_UPDATE_CHECKS": "1",
            "CHROME_DEVTOOLS_MCP_NO_CONFIG_DISCOVERY": "1",
            "CHROME_DEVTOOLS_MCP_NO_USAGE_STATISTICS": "1",
        },
        description="Chrome DevTools for the session's browser tabs",
        timeout=BROWSER_DEVTOOLS_TOOL_TIMEOUT_S,
    )


def with_browser_devtools(spec: AgentSpec, endpoint: str) -> AgentSpec:
    """Return *spec* and its sub-agents with DevTools MCP in place of ``browser_*``.

    An agent that turned the browser tool group off, or that declares its own
    ``chrome_devtools`` server, is left unchanged.

    :param spec: A session's freshly resolved spec (never a shared cached one).
    :param endpoint: The session's proxy URL.
    """
    sub_agents = [with_browser_devtools(child, endpoint) for child in spec.sub_agents]
    declared = any(server.name == BROWSER_DEVTOOLS_SERVER_NAME for server in spec.mcp_servers)
    if not spec.tool_groups.browser or declared:
        return replace(spec, sub_agents=sub_agents)
    return replace(
        spec,
        mcp_servers=[*spec.mcp_servers, browser_devtools_server(endpoint)],
        tool_groups=replace(spec.tool_groups, browser=False),
        sub_agents=sub_agents,
    )


def has_browser_devtools(spec: AgentSpec) -> bool:
    """Whether the runner gave *spec* the scoped DevTools MCP server."""
    return any(
        server.name == BROWSER_DEVTOOLS_SERVER_NAME
        and server.env.get(BROWSER_DEVTOOLS_MARKER_ENV) == "1"
        for server in spec.mcp_servers
    )
