"""``browser_switch``: the agent moves its browser, with the owner's approval for the Mac's."""

from __future__ import annotations

import asyncio
import json
from collections.abc import Iterator, Mapping
from typing import Any

import httpx
import pytest

from omnigent.browser_devtools_availability import BROWSER_TARGET_LABEL
from omnigent.runner import pending_approvals
from omnigent.runner.browser_devtools.choice import OWNER_ONLY, SEPARATE_LOGINS, switch_browser


@pytest.fixture(autouse=True)
def _fresh_approvals() -> Iterator[None]:
    pending_approvals.reset_for_tests()
    yield
    pending_approvals.reset_for_tests()


class _Server:
    """Answers the session's label PATCH and its elicitation POSTs, recording both."""

    def __init__(self, patch_status: int = 200) -> None:
        self.patch_status = patch_status
        self.patches: list[dict[str, Any]] = []
        self.questions: list[dict[str, Any]] = []
        self.published: list[Mapping[str, object]] = []

    def client(self) -> httpx.AsyncClient:
        def handler(request: httpx.Request) -> httpx.Response:
            body = json.loads(request.content)
            if request.method == "PATCH" and request.url.path == "/v1/sessions/conv_a":
                self.patches.append(body)
                return httpx.Response(self.patch_status, json={"detail": "owner only"})
            if request.method == "POST" and request.url.path == "/v1/sessions/conv_a/events":
                self.questions.append(body)
                eid = f"elicit_{len(self.questions)}"
                return httpx.Response(200, json={"queued": False, "elicitation_id": eid})
            raise AssertionError(f"unexpected {request.method} {request.url.path}")

        return httpx.AsyncClient(
            transport=httpx.MockTransport(handler), base_url="http://server.test"
        )

    def publish(self, session_id: str, event: Mapping[str, object]) -> None:
        assert session_id == "conv_a"
        self.published.append(event)

    async def switch(self, target: str, reason: str = "The site needs your account") -> Any:
        async with self.client() as client:
            result = await switch_browser(
                {"target": target, "reason": reason},
                server_client=client,
                session_id="conv_a",
                publish_event=self.publish,
            )
        return json.loads(result)


async def _answer(elicitation_id: str, approved: bool) -> None:
    """Resolve the question once the tool waits on it."""
    for _ in range(500):
        if pending_approvals.resolve(elicitation_id, approved):
            return
        await asyncio.sleep(0.01)
    raise AssertionError(f"{elicitation_id} was never asked")


@pytest.mark.parametrize(("target", "label"), [("remote", "remote"), ("auto", "")])
async def test_the_agent_machine_and_auto_apply_without_asking(target: str, label: str) -> None:
    server = _Server()
    result = await server.switch(target)

    assert server.questions == []
    assert server.patches == [{"labels": {BROWSER_TARGET_LABEL: label}}]
    assert result["switched"] is True and result["target"] == target
    assert SEPARATE_LOGINS in result["detail"]


async def test_the_mac_browser_waits_for_the_owners_approval() -> None:
    server = _Server()
    result, _ = await asyncio.gather(server.switch("local"), _answer("elicit_1", True))

    (question,) = server.questions
    assert question["type"] == "mcp_elicitation"
    assert "The site needs your account" in question["data"]["message"]
    assert server.patches == [{"labels": {BROWSER_TARGET_LABEL: "local"}}]
    assert result["switched"] is True
    # The card closes once answered.
    assert {"type": "response.elicitation_resolved", "elicitation_id": "elicit_1"} in (
        server.published
    )


async def test_a_declined_switch_leaves_the_browser_alone() -> None:
    server = _Server()
    result, _ = await asyncio.gather(server.switch("local"), _answer("elicit_1", False))

    assert server.patches == []
    assert result["switched"] is False
    assert "declined" in result["detail"]


async def test_the_owner_only_rule_reads_as_such() -> None:
    server = _Server(patch_status=403)
    result, _ = await asyncio.gather(server.switch("local"), _answer("elicit_1", True))

    assert result == {"error": OWNER_ONLY}


@pytest.mark.parametrize(
    "args",
    [{"target": "mac", "reason": "x"}, {"target": "remote"}, {"target": "remote", "reason": " "}],
)
async def test_bad_arguments_change_nothing(args: dict[str, str]) -> None:
    server = _Server()
    async with server.client() as client:
        result = json.loads(
            await switch_browser(
                args, server_client=client, session_id="conv_a", publish_event=server.publish
            )
        )

    assert "error" in result
    assert server.patches == [] and server.questions == []


async def test_the_runner_dispatches_browser_switch_for_a_devtools_spec() -> None:
    from omnigent.browser_devtools_availability import with_browser_devtools
    from omnigent.runner.tool_dispatch import execute_tool
    from omnigent.spec.types import AgentSpec

    spec = with_browser_devtools(
        AgentSpec(spec_version=1), "ws://127.0.0.1:1/devtools/browser/conv_a.00"
    )
    server = _Server()
    async with server.client() as client:
        result = json.loads(
            await execute_tool(
                tool_name="browser_switch",
                arguments=json.dumps({"target": "remote", "reason": "Keep going while it sleeps"}),
                server_client=client,
                agent_spec=spec,
                conversation_id="conv_a",
            )
        )

    assert result["switched"] is True
    assert server.patches == [{"labels": {BROWSER_TARGET_LABEL: "remote"}}]


@pytest.mark.parametrize(
    ("kind", "approved", "supports_handoff", "expected"),
    [
        ("local", True, False, "completed"),
        ("remote", False, True, "declined"),
        ("remote", None, True, "timed_out"),
    ],
)
async def test_handoff_parks_on_the_scoped_page_and_clears_it(
    kind: str,
    approved: bool | None,
    supports_handoff: bool,
    expected: str,
) -> None:
    from unittest.mock import AsyncMock, Mock

    from omnigent.runner.browser_devtools.directory import ScopedTab
    from omnigent.runner.browser_devtools.handoff import request_human
    from omnigent.runner.browser_devtools.server import BrowserBackend, BrowserDevtoolsService

    server = _Server()
    tab = ScopedTab(
        "mine", "target", "https://example.com", "Account", supports_handoff=supports_handoff
    )
    directory = AsyncMock()
    directory.list_tabs.return_value = [tab]
    service = BrowserDevtoolsService(Mock())
    backend = BrowserBackend("", directory, kind)
    with pytest.MonkeyPatch.context() as monkeypatch:
        monkeypatch.setattr(service, "connected_backend", AsyncMock(return_value=backend))
        async with server.client() as client:
            task = asyncio.create_task(
                request_human(
                    {"reason": "Sign in", "page": "mine"},
                    server_client=client,
                    session_id="conv_a",
                    publish_event=server.publish,
                    browser=service,
                    timeout_s=0.02 if approved is None else 3,
                )
            )
            if approved is not None:
                await _answer("elicit_1", approved)
            result = json.loads(await task)
    assert result == {"status": expected, "tab_id": "mine"}
    (question,) = server.questions
    assert question["data"]["browser_handoff"] == {
        "backend": kind,
        "tab_id": "mine",
        "url": tab.url,
        "title": tab.title,
    }
    if supports_handoff:
        assert [entry.args for entry in directory.set_handoff.await_args_list] == [
            (tab, "elicit_1", "Sign in"),
            (tab, "elicit_1", None),
        ]
    else:
        directory.set_handoff.assert_not_awaited()
    # The reservation cleared: a following request may use the same tab.
    with service.handoff("conv_a", kind, "target"):
        pass


@pytest.mark.parametrize("page", ["other-session-tab", None, "Account"])
def test_handoff_never_guesses_among_pages(page: str | None) -> None:
    from omnigent.runner.browser_devtools.directory import ScopedTab
    from omnigent.runner.browser_devtools.handoff import _select
    from omnigent.runner.browser_devtools.server import BrowserUnavailableError

    tabs = [ScopedTab("a", "A", title="Account"), ScopedTab("b", "B", title="Account")]
    with pytest.raises(BrowserUnavailableError, match="Available tabs: a, b"):
        _select(tabs, page)
    assert _select(tabs, "b") == tabs[1]
