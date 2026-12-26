"""
Integration tests for the embedded-browser action bridge routes.

Covers the risk-critical server-side routes that carry a runner ``browser_*``
tool call to the desktop renderer and back:

- ``POST /sessions/{id}/browser/action_request`` — parks a Future,
  publishes ``browser.action_request``, awaits, and returns the renderer
  result or a clean timeout error.
- ``POST /sessions/{id}/browser/action_claim/{action_id}`` — the atomic
  one-winner claim lease that prevents double execution when several
  renderers are subscribed to the same session stream.
- ``POST /sessions/{id}/browser/action_result/{action_id}`` — the
  claim-token + owner guarded resolution.

These are concurrency- and security-sensitive: a future refactor could
reintroduce an ``await`` in the claim critical section or weaken a
guard, so the guarantees are pinned here — two concurrent claims yield
exactly one winner, tokenless / wrong-token / wrong-session results are
all rejected (403), a post-``future.done()`` result is a graceful
no-op, and the timeout path leaves the registry clean.

Uses the shared ``client`` fixture (real stores + mock LLM); the
``auth_client`` cross-user gate mirrors the elicitation-resolve tests.
"""

from __future__ import annotations

import asyncio
import contextlib
import secrets
from collections.abc import AsyncIterator
from typing import Any

import httpx
import pytest
from fastapi import FastAPI

from omnigent.runner.identity import RUNNER_TUNNEL_TOKEN_HEADER, token_bound_runner_id
from omnigent.runtime import session_stream
from omnigent.server.auth import LEVEL_EDIT, LEVEL_READ
from omnigent.server.feature_flags import FEATURES_ENV_VAR, resolve_feature_flags
from omnigent.server.routes import sessions as sessions_routes
from omnigent.stores.conversation_store.sqlalchemy_store import SqlAlchemyConversationStore
from omnigent.stores.permission_store.sqlalchemy_store import SqlAlchemyPermissionStore
from tests.server.helpers import create_test_agent

pytestmark = pytest.mark.asyncio


# ── Helpers ──────────────────────────────────────────────────────


def _browser_registries() -> tuple[dict[str, Any], ...]:
    return (
        sessions_routes._browser_action_registry,
        sessions_routes._browser_action_claim_events,
        sessions_routes._browser_action_owners,
        sessions_routes._browser_action_claims,
    )


def _assert_registries_empty() -> None:
    for registry in _browser_registries():
        assert registry == {}


@pytest.fixture(autouse=True)
def _clean_browser_registries() -> Any:
    """Clear the module-global browser registries around each test."""
    for registry in _browser_registries():
        registry.clear()
    yield
    for registry in _browser_registries():
        registry.clear()


async def _create_session(
    client: httpx.AsyncClient,
    agent_name: str | None = None,
    *,
    agent_id: str | None = None,
    user: str | None = None,
) -> str:
    """Create a minimal session (and test agent if *agent_id* is omitted) and return its id."""
    if agent_id is None:
        kwargs: dict[str, Any] = {"user": user} if user is not None else {}
        agent = (
            await create_test_agent(client, agent_name, **kwargs)
            if agent_name is not None
            else await create_test_agent(client, **kwargs)
        )
        agent_id = agent["id"]
    headers = {"X-Forwarded-Email": user} if user is not None else None
    resp = await client.post("/v1/sessions", json={"agent_id": agent_id}, headers=headers)
    assert resp.status_code == 201, f"create failed: {resp.status_code} {resp.text}"
    return resp.json()["id"]


def _grant_permission(
    db_uri: str, session_id: str, user: str, level: int
) -> SqlAlchemyPermissionStore:
    permissions = SqlAlchemyPermissionStore(db_uri)
    permissions.ensure_user(user)
    permissions.grant(user, session_id, level)
    return permissions


async def _drain_until_action_request(
    session_id: str,
    *,
    event_type: str = "browser.action_request",
    subscribed: asyncio.Event | None = None,
    timeout_s: float = 5.0,
) -> dict[str, Any]:
    """Block on a session stream until *event_type* arrives."""

    async def _on_subscribed() -> tuple[dict[str, Any], ...]:
        if subscribed is not None:
            subscribed.set()
        return ()

    async with asyncio.timeout(timeout_s):
        async for event in session_stream.subscribe(session_id, on_subscribed=_on_subscribed):
            if event.get("type") == event_type:
                return event
    raise AssertionError(f"subscribe loop ended without a {event_type} event")


@contextlib.asynccontextmanager
async def _park_action_request(
    client: httpx.AsyncClient,
    session_id: str,
    *,
    action: str = "navigate",
    args: dict[str, Any] | None = None,
    headers: dict[str, str] | None = None,
    devtools: bool = False,
) -> AsyncIterator[tuple[asyncio.Task[httpx.Response], str]]:
    """Park a browser action/devtools request POST and yield ``(request_task, action_id)``."""
    subscribed = asyncio.Event()
    event_type = "browser.devtools_request" if devtools else "browser.action_request"
    endpoint = "devtools_request" if devtools else "action_request"
    body = (
        {"op": action, "args": args or {}}
        if devtools
        else {"action": action, "args": args or {"url": "https://example.com"}}
    )
    drain = asyncio.create_task(
        _drain_until_action_request(session_id, event_type=event_type, subscribed=subscribed)
    )
    await subscribed.wait()
    request_task = asyncio.create_task(
        client.post(f"/v1/sessions/{session_id}/browser/{endpoint}", json=body, headers=headers)
    )
    try:
        event = await drain
        action_id = event["action_id"]
        prefix = "bdevtools_" if devtools else "baction_"
        assert isinstance(action_id, str) and action_id.startswith(prefix)
        assert event["action"] == action
        yield request_task, action_id
    finally:
        for task in (drain, request_task):
            if not task.done():
                task.cancel()
        await asyncio.gather(drain, request_task, return_exceptions=True)


# ── request/result round-trip ────────────────────────────────────


async def test_action_request_resolves_on_result(client: httpx.AsyncClient) -> None:
    """A claimed result resolves the parked Future and returns the renderer's result JSON."""
    session_id = await _create_session(client, "test-browser-roundtrip")
    async with _park_action_request(client, session_id, action="navigate") as (
        request_task,
        action_id,
    ):
        claim = await client.post(f"/v1/sessions/{session_id}/browser/action_claim/{action_id}")
        assert claim.status_code == 200, claim.text
        token = claim.json()["claim_token"]

        result = await client.post(
            f"/v1/sessions/{session_id}/browser/action_result/{action_id}",
            json={"result": {"final_url": "https://example.com/landed"}, "claim_token": token},
        )
        assert result.status_code == 202, result.text
        assert result.json() == {"resolved": True}

        resp = await request_task
        assert resp.status_code == 200, resp.text
        assert resp.json() == {"final_url": "https://example.com/landed"}


# ── atomic claim lease ───────────────────────────────────────────


async def test_concurrent_claims_winner_token_is_the_stored_token(
    client: httpx.AsyncClient,
) -> None:
    """
    Two concurrent claims on one action → exactly one winner, and the
    token the winner receives is precisely the one persisted in
    ``_browser_action_claims``. Pins the atomic ``setdefault`` lease against
    double execution and token clobbering.
    """
    session_id = await _create_session(client, "test-browser-claim-stored-token")
    async with _park_action_request(client, session_id) as (_request_task, action_id):
        claim_a, claim_b = await asyncio.gather(
            client.post(f"/v1/sessions/{session_id}/browser/action_claim/{action_id}"),
            client.post(f"/v1/sessions/{session_id}/browser/action_claim/{action_id}"),
        )
        assert claim_a.status_code == 200 and claim_b.status_code == 200
        winners = [c.json() for c in (claim_a, claim_b) if c.json().get("claimed")]
        losers = [c.json() for c in (claim_a, claim_b) if not c.json().get("claimed")]
        assert len(winners) == 1, f"expected exactly one winner, got {winners}"
        assert len(losers) == 1
        assert winners[0]["claim_token"]
        assert losers[0] == {"claimed": False}
        assert sessions_routes._browser_action_claims[action_id] == winners[0]["claim_token"], (
            "stored claim token must equal the winner's token"
        )


async def test_claim_unknown_action_returns_not_claimed(client: httpx.AsyncClient) -> None:
    """Claiming an unknown / already-resolved action → ``{claimed: false}``."""
    session_id = await _create_session(client, "test-browser-claim-unknown")
    claim = await client.post(
        f"/v1/sessions/{session_id}/browser/action_claim/baction_does_not_exist"
    )
    assert claim.status_code == 200, claim.text
    assert claim.json() == {"claimed": False}


# ── result-route guards ──────────────────────────────────────────


@pytest.fixture
def _keep_action_claimable(monkeypatch: pytest.MonkeyPatch) -> None:
    # Guard tests need an accepted claim, independent of CI scheduling latency.
    # The unclaimed-renderer test below owns the claim deadline contract.
    monkeypatch.setattr(sessions_routes, "_BROWSER_ACTION_CLAIM_GRACE_S", None)


@pytest.mark.usefixtures("_keep_action_claimable")
@pytest.mark.parametrize(
    ("body", "agent_name"),
    [
        ({"result": {"ok": True}}, "test-browser-no-token"),
        (
            {"result": {"ok": True}, "claim_token": "not_the_real_token"},
            "test-browser-wrong-token",
        ),
    ],
    ids=["missing-token", "wrong-token"],
)
async def test_result_invalid_token_rejected(
    client: httpx.AsyncClient, body: dict[str, Any], agent_name: str
) -> None:
    """A result with a missing or mismatched claim_token is rejected (403); Future stays parked."""
    session_id = await _create_session(client, agent_name)
    async with _park_action_request(client, session_id) as (request_task, action_id):
        # Claim first so a token exists — proving the bad body token triggers the 403.
        claim = await client.post(f"/v1/sessions/{session_id}/browser/action_claim/{action_id}")
        assert claim.status_code == 200, claim.text
        assert claim.json()["claimed"] is True
        resp = await client.post(
            f"/v1/sessions/{session_id}/browser/action_result/{action_id}",
            json=body,
        )
        assert resp.status_code == 403, resp.text
        assert not request_task.done(), "invalid-token result wrongly resolved the Future"


@pytest.mark.usefixtures("_keep_action_claimable")
async def test_result_wrong_session_rejected(client: httpx.AsyncClient) -> None:
    """
    A result delivered under a DIFFERENT session is rejected even with a
    valid token minted under the owning session — the owner guard.
    """
    agent = await create_test_agent(client, "test-browser-wrong-session")
    session_a = await _create_session(client, agent_id=agent["id"])
    session_b = await _create_session(client, agent_id=agent["id"])
    async with _park_action_request(client, session_a) as (request_task, action_id):
        claim = await client.post(f"/v1/sessions/{session_a}/browser/action_claim/{action_id}")
        token = claim.json()["claim_token"]
        # Post the result under session B with A's real token.
        resp = await client.post(
            f"/v1/sessions/{session_b}/browser/action_result/{action_id}",
            json={"result": {"ok": True}, "claim_token": token},
        )
        assert resp.status_code == 403, resp.text
        assert not request_task.done(), "cross-session result wrongly resolved A's Future"


async def test_second_result_after_done_is_noop(client: httpx.AsyncClient) -> None:
    """
    A second result after the Future is already resolved → ``{resolved:
    false}`` and no exception (the ``future.done()`` guard).
    """
    session_id = await _create_session(client, "test-browser-double-result")
    async with _park_action_request(client, session_id) as (request_task, action_id):
        claim = await client.post(f"/v1/sessions/{session_id}/browser/action_claim/{action_id}")
        token = claim.json()["claim_token"]

        first = await client.post(
            f"/v1/sessions/{session_id}/browser/action_result/{action_id}",
            json={"result": {"n": 1}, "claim_token": token},
        )
        assert first.json() == {"resolved": True}
        # The request POST has now returned and the registry entry is gone.
        resp = await request_task
        assert resp.status_code == 200
        assert resp.json() == {"n": 1}

    # A late duplicate must not raise; the action is no longer registered
    # (owner entry cleaned up), so it's rejected by the owner guard (403)
    # rather than resolving anything a second time.
    second = await client.post(
        f"/v1/sessions/{session_id}/browser/action_result/{action_id}",
        json={"result": {"n": 2}, "claim_token": token},
    )
    assert second.status_code == 403, second.text


# ── timeout / cleanup ────────────────────────────────────────────


async def test_unclaimed_subscriber_fails_after_claim_grace_and_cleans_registry(
    client: httpx.AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """
    A stream subscriber that is not a browser renderer observes the request but
    never claims it. The route returns after the short claim grace rather than
    waiting the full renderer-result timeout, and all registry entries are
    cleaned up.
    """
    monkeypatch.setattr(sessions_routes, "_BROWSER_ACTION_CLAIM_GRACE_S", 0.05)

    session_id = await _create_session(client, "test-browser-timeout")

    # Subscribe a renderer that observes the request but never claims or resolves it.
    async with _park_action_request(client, session_id, action="snapshot", args={}) as (
        request_task,
        _action_id,
    ):
        resp = await request_task
    assert resp.status_code == 200, resp.text
    assert resp.json() == {"error": "no browser renderer is connected"}
    _assert_registries_empty()


async def test_claimed_renderer_uses_result_timeout(
    client: httpx.AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """A renderer that claims but never answers gets the normal result timeout."""
    monkeypatch.setattr(sessions_routes, "_BROWSER_ACTION_AWAIT_S", 0.05)

    session_id = await _create_session(client, "test-browser-claimed-timeout")
    async with _park_action_request(client, session_id, action="snapshot") as (
        request_task,
        action_id,
    ):
        claim = await client.post(f"/v1/sessions/{session_id}/browser/action_claim/{action_id}")
        assert claim.status_code == 200, claim.text
        assert claim.json()["claimed"] is True

        resp = await request_task
        assert resp.status_code == 200, resp.text
        assert "timed out" in resp.json()["error"]
    _assert_registries_empty()


async def test_request_without_subscriber_fails_fast(client: httpx.AsyncClient) -> None:
    """
    With NO subscriber on the session stream, the request route returns
    the timeout-error JSON immediately — it must not hold the runner's
    POST for the full ``_BROWSER_ACTION_AWAIT_S`` budget. A headless or
    scheduled session pays ~0 s per browser call, not 30 s.
    """
    import time

    session_id = await _create_session(client, "test-browser-fail-fast")

    # NOTE: the full 30 s await budget is deliberately NOT shrunk here —
    # a regression that re-awaits with no subscriber makes this test take
    # 30 s and fail the elapsed assertion, not hang.
    start = time.monotonic()
    resp = await client.post(
        f"/v1/sessions/{session_id}/browser/action_request",
        json={"action": "navigate", "args": {"url": "https://example.com"}},
    )
    elapsed = time.monotonic() - start

    assert resp.status_code == 200, resp.text
    assert resp.json() == {"error": "no browser renderer is connected"}
    assert elapsed < 2.0, (
        f"action_request took {elapsed:.1f}s with no subscriber — the route "
        "must fail fast instead of awaiting a renderer that can never answer"
    )
    _assert_registries_empty()


async def test_action_request_rejects_empty_action(client: httpx.AsyncClient) -> None:
    """A request with a missing / empty ``action`` is rejected (400)."""
    session_id = await _create_session(client, "test-browser-empty-action")
    resp = await client.post(
        f"/v1/sessions/{session_id}/browser/action_request",
        json={"action": "", "args": {}},
    )
    assert resp.status_code == 400, resp.text


# ── cross-user gate ──────────────────────────────────────────────


async def test_action_request_cross_user_forbidden(auth_client: httpx.AsyncClient) -> None:
    """
    A non-owner cannot reach the action_request route when auth is active
    — the ``LEVEL_EDIT`` gate fences the bridge just like elicitation.
    """
    session_id = await _create_session(auth_client, user="alice@example.com")

    resp = await auth_client.post(
        f"/v1/sessions/{session_id}/browser/action_request",
        json={"action": "navigate", "args": {"url": "https://x"}},
        headers={"X-Forwarded-Email": "bob@example.com"},
    )
    assert resp.status_code in (403, 404), resp.text


@pytest.mark.parametrize("adapter", ["codex", "native", "claude-sdk"])
async def test_browser_screenshot_reaches_adapters_and_replay_as_image(
    client: httpx.AsyncClient, adapter: str
) -> None:
    """A claimed renderer screenshot retains its pixels and metadata past dispatch."""
    import json

    from omnigent.runner.tool_dispatch import _execute_browser_tool
    from omnigent.runtime.tool_result_replay import tool_result_content_blocks
    from tests._image_fixtures import _TINY_PNG_BASE64

    session_id = await _create_session(client, "test-browser-image")
    subscribed = asyncio.Event()
    drain = asyncio.create_task(_drain_until_action_request(session_id, subscribed=subscribed))
    await subscribed.wait()
    dispatch = asyncio.create_task(
        _execute_browser_tool(
            "browser_screenshot", {}, server_client=client, conversation_id=session_id
        )
    )
    try:
        event = await drain
        assert event["action"] == "screenshot"
        claim = await client.post(
            f"/v1/sessions/{session_id}/browser/action_claim/{event['action_id']}"
        )
        claim.raise_for_status()
        metadata = {"ok": True, "note": "Required late fact: amber", "width": 1, "height": 1}
        response = await client.post(
            f"/v1/sessions/{session_id}/browser/action_result/{event['action_id']}",
            json={
                "claim_token": claim.json()["claim_token"],
                "result": {"data_url": f"data:image/png;base64,{_TINY_PNG_BASE64}", **metadata},
            },
        )
        assert response.status_code == 202
        output = await asyncio.wait_for(dispatch, 5)
    finally:
        for task in (drain, dispatch):
            if not task.done():
                task.cancel()
        await asyncio.gather(drain, dispatch, return_exceptions=True)

    envelope = json.loads(output)
    if adapter == "codex":
        from omnigent.inner.codex_executor import _dynamic_tool_result_payload

        native = _dynamic_tool_result_payload(envelope)
        assert native["success"] is True
        content = native["contentItems"]
        assert [block["type"] for block in content] == ["inputText", "inputImage"]
        assert json.loads(content[0]["text"]) == metadata
        assert content[1]["imageUrl"] == f"data:image/png;base64,{_TINY_PNG_BASE64}"
    else:
        if adapter == "native":
            from omnigent.harnesses.claude_native.bridge import _mcp_response_from_tool_result

            native = _mcp_response_from_tool_result(envelope)
        else:
            from claude_agent_sdk import create_sdk_mcp_server
            from mcp.types import CallToolRequest, CallToolRequestParams

            from omnigent.inner.claude_sdk_executor import _build_mcp_tools

            async def execute(name: str, arguments: dict[str, Any]) -> dict[str, Any]:
                assert name == "browser_screenshot"
                return envelope

            tools = _build_mcp_tools(
                [{"name": "browser_screenshot", "description": "snapshot"}], execute
            )
            sdk_server = create_sdk_mcp_server(name="browser-image", tools=tools)["instance"]
            sdk_result = await sdk_server.request_handlers[CallToolRequest](
                CallToolRequest(
                    method="tools/call",
                    params=CallToolRequestParams(name="browser_screenshot", arguments={}),
                )
            )
            native = sdk_result.root.model_dump(exclude_none=True)
        assert native["isError"] is False
        content = native["content"]
        assert [block["type"] for block in content] == ["text", "image"]
        assert json.loads(content[0]["text"]) == metadata
        assert content[1]["data"] == _TINY_PNG_BASE64
        assert content[1]["mimeType"] == "image/png"

    replay = tool_result_content_blocks(output)
    assert replay.blocks is not None
    assert json.loads(replay.blocks[0]["text"]) == metadata
    assert replay.blocks[1]["source"]["data"] == _TINY_PNG_BASE64


# ── DevTools directory requests: the owner's own browser ─────────


def _bind_runner(db_uri: str, session_id: str) -> dict[str, str]:
    """Bind a token-bound runner to *session_id*; returns the header that proves it."""
    token = secrets.token_urlsafe(16)
    assert SqlAlchemyConversationStore(db_uri).set_runner_id(
        session_id, token_bound_runner_id(token)
    )
    return {RUNNER_TUNNEL_TOKEN_HEADER: token}


async def test_devtools_requests_reach_only_the_owners_client(
    auth_app: FastAPI, auth_client: httpx.AsyncClient, db_uri: str
) -> None:
    auth_app.state.feature_flags = resolve_feature_flags(
        {FEATURES_ENV_VAR: "agent_browser_devtools"}
    )
    alice = {"X-Forwarded-Email": "alice@example.com"}
    bob = {"X-Forwarded-Email": "bob@example.com"}
    session_id = await _create_session(auth_client, user="alice@example.com")
    # A viewer cannot add input, so the session stays the owner's own.
    _grant_permission(db_uri, session_id, "bob@example.com", LEVEL_READ)
    runner = _bind_runner(db_uri, session_id)
    # The owner's own client is not the session's runner, so it never gets the secret.
    owner_alone = await auth_client.post(
        f"/v1/sessions/{session_id}/browser/devtools_request",
        json={"op": "attach", "args": {}},
        headers=alice,
    )

    async with _park_action_request(
        auth_client, session_id, action="tabs.list", headers={**alice, **runner}, devtools=True
    ) as (request_task, action_id):
        viewer_claim = await auth_client.post(
            f"/v1/sessions/{session_id}/browser/action_claim/{action_id}", headers=bob
        )
        owner_claim = await auth_client.post(
            f"/v1/sessions/{session_id}/browser/action_claim/{action_id}", headers=alice
        )
        delivered = await auth_client.post(
            f"/v1/sessions/{session_id}/browser/action_result/{action_id}",
            json={
                "result": {"ok": True, "data": {"tabs": []}},
                "claim_token": owner_claim.json()["claim_token"],
            },
            headers=alice,
        )
        response = await request_task

    assert owner_alone.status_code == 403, owner_alone.text
    assert viewer_claim.status_code in (403, 404), viewer_claim.text
    assert owner_claim.json()["claimed"] is True
    assert delivered.json() == {"resolved": True}
    assert response.json() == {"ok": True, "data": {"tabs": []}}


@pytest.mark.parametrize(
    ("enable_feature", "grant_editor", "expected_error"),
    [(True, True, "shared_session"), (False, False, "feature_off")],
    ids=["shared-with-editor", "feature-off"],
)
async def test_devtools_refusal_never_reaches_the_owners_browser(
    auth_app: FastAPI,
    auth_client: httpx.AsyncClient,
    db_uri: str,
    enable_feature: bool,
    grant_editor: bool,
    expected_error: str,
) -> None:
    if enable_feature:
        auth_app.state.feature_flags = resolve_feature_flags(
            {FEATURES_ENV_VAR: "agent_browser_devtools"}
        )
    alice = {"X-Forwarded-Email": "alice@example.com"}
    session_id = await _create_session(auth_client, user="alice@example.com")
    if grant_editor:
        _grant_permission(db_uri, session_id, "bob@example.com", LEVEL_EDIT)
    runner = _bind_runner(db_uri, session_id)
    published: list[dict[str, Any]] = []

    async def watch() -> None:
        async for event in session_stream.subscribe(session_id):
            published.append(event)

    watcher = asyncio.create_task(watch())
    try:
        response = await auth_client.post(
            f"/v1/sessions/{session_id}/browser/devtools_request",
            json={"op": "attach", "args": {}},
            headers={**alice, **runner},
        )
    finally:
        watcher.cancel()
        await asyncio.gather(watcher, return_exceptions=True)

    assert response.status_code == 200, response.text
    assert response.json()["error"] == expected_error
    assert not [event for event in published if event.get("type") == "browser.devtools_request"]


async def test_on_a_single_user_server_only_the_sessions_runner_gets_the_secret(
    app: FastAPI, client: httpx.AsyncClient, db_uri: str
) -> None:
    app.state.feature_flags = resolve_feature_flags({FEATURES_ENV_VAR: "agent_browser_devtools"})
    session_id = await _create_session(client)
    runner = _bind_runner(db_uri, session_id)
    path = f"/v1/sessions/{session_id}/browser/devtools_request"
    attach = {"op": "attach", "args": {}}

    # Any local process reaches this server; without the runner's token it is refused.
    anyone = await client.post(path, json=attach)
    other_runner = await client.post(
        path, json=attach, headers={RUNNER_TUNNEL_TOKEN_HEADER: secrets.token_urlsafe(16)}
    )
    bound_runner = await client.post(path, json=attach, headers=runner)

    assert anyone.status_code == 403, anyone.text
    assert other_runner.status_code == 403, other_runner.text
    # The bound runner's request is relayed; no app is subscribed here to answer it.
    assert bound_runner.status_code == 200, bound_runner.text
    assert bound_runner.json() == {"error": "no browser renderer is connected"}


async def test_only_the_owner_of_an_unshared_session_picks_the_mac_browser(
    auth_client: httpx.AsyncClient, db_uri: str
) -> None:
    alice = {"X-Forwarded-Email": "alice@example.com"}
    bob = {"X-Forwarded-Email": "bob@example.com"}
    session_id = await _create_session(auth_client, user="alice@example.com")
    permissions = _grant_permission(db_uri, session_id, "bob@example.com", LEVEL_EDIT)
    path = f"/v1/sessions/{session_id}"

    def target(value: str) -> dict[str, Any]:
        return {"labels": {"omnigent.browser_target": value}}

    editor_local = await auth_client.patch(path, json=target("local"), headers=bob)
    editor_remote = await auth_client.patch(path, json=target("remote"), headers=bob)
    # The editor makes the session shared, so even its owner cannot pick the Mac browser.
    shared_local = await auth_client.patch(path, json=target("local"), headers=alice)
    unknown = await auth_client.patch(path, json=target("phone"), headers=alice)
    permissions.revoke("bob@example.com", session_id)
    owner_local = await auth_client.patch(path, json=target("local"), headers=alice)
    labels_local = (await auth_client.get(path, headers=alice)).json()["labels"]
    cleared = await auth_client.patch(path, json=target(""), headers=alice)
    labels_cleared = (await auth_client.get(path, headers=alice)).json()["labels"]

    assert editor_local.status_code == 403, editor_local.text
    assert editor_remote.status_code == 200, editor_remote.text
    assert shared_local.status_code == 403, shared_local.text
    assert unknown.status_code == 400, unknown.text
    assert owner_local.status_code == 200, owner_local.text
    assert labels_local["omnigent.browser_target"] == "local"
    assert cleared.status_code == 200, cleared.text
    # Empty means auto: the label goes rather than staying as an empty value.
    assert "omnigent.browser_target" not in labels_cleared
