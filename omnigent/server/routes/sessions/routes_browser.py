"""Browser action bridge routes."""

from __future__ import annotations

import asyncio
import secrets
from typing import Any

from fastapi import (
    APIRouter,
    Request,
)

from omnigent.browser_devtools_availability import BROWSER_TARGET_LABEL, BROWSER_TARGETS
from omnigent.errors import ErrorCode, OmnigentError
from omnigent.runner.identity import RUNNER_TUNNEL_TOKEN_HEADER
from omnigent.runtime import (
    session_stream,
)
from omnigent.runtime.policies.approval import _ELICITATION_MODE
from omnigent.server._elicitation_registry import (
    _harness_elicitation_owners,
    _harness_elicitation_registry,
    _harness_parked_elicitations,
    _harness_pre_resolved_elicitations,
    _ParkedHarnessElicitation,
    _PreResolvedHarnessElicitation,
)
from omnigent.server.auth import (
    LEVEL_EDIT,
    LEVEL_OWNER,
    AuthProvider,
)
from omnigent.server.feature_flags import Feature, FeatureFlags
from omnigent.server.permissions import check_session_access
from omnigent.server.routes._auth_helpers import (
    get_user_id as _get_user_id,
)
from omnigent.server.routes._auth_helpers import (
    require_access_and_level as _require_access_and_level,
)
from omnigent.server.routes._sessions.common import (
    _BROWSER_ACTION_NO_RENDERER_RESULT,
    _BROWSER_ACTION_TIMEOUT_RESULT,
    _browser_action_claim_events,
    _browser_action_claims,
    _browser_action_owners,
    _browser_action_registry,
    get_server_runner_router,
    set_server_runner_router,
)
from omnigent.server.routes._sessions.helpers import has_bound_runner_proof
from omnigent.server.schemas import (
    BrowserActionRequestEvent,
    BrowserDevtoolsRequestEvent,
)
from omnigent.server.session_orchestration import _shared_with_editors
from omnigent.stores import ConversationStore
from omnigent.stores.permission_store import PermissionStore

# Directory requests for the agent's DevTools proxy: only the owner's app may claim them.
DEVTOOLS_ACTION_PREFIX = "bdevtools_"
DEVTOOLS_FEATURE_OFF_RESULT: dict[str, Any] = {
    "ok": False,
    "error": "feature_off",
    "message": "This server does not offer agents the owner's own browser.",
}
DEVTOOLS_SHARED_SESSION_RESULT: dict[str, Any] = {
    "ok": False,
    "error": "shared_session",
    "message": (
        "This session is shared with people who can edit it, so agents cannot use the "
        "owner's own browser."
    ),
}


def _claim_level(action_id: str) -> int:
    """Owner-only for DevTools directory requests (the owner's own browser), else edit."""
    return LEVEL_OWNER if action_id.startswith(DEVTOOLS_ACTION_PREFIX) else LEVEL_EDIT


async def _relay_to_renderer(
    session_id: str, action_id: str, event: dict[str, Any]
) -> dict[str, Any]:
    """Publish *event*, give a renderer the claim grace, and await its result.

    :param session_id: The session whose stream carries the event.
    :param action_id: The event's correlation id.
    :param event: The serialized request event.
    :returns: The renderer's result, or the no-renderer or timeout result.
    """
    future: asyncio.Future[dict[str, Any]] = asyncio.get_running_loop().create_future()
    claimed = asyncio.Event()
    _browser_action_registry[action_id] = future
    _browser_action_claim_events[action_id] = claimed
    _browser_action_owners[action_id] = session_id
    try:
        from omnigent.server.routes import sessions as _sessions_facade

        delivered = _sessions_facade.session_stream.publish(session_id, event)
        if delivered == 0:
            # Fail fast: the stream has no buffer or replay, so a
            # request delivered to zero subscribers can never be
            # answered — return immediately
            # instead of holding the runner's POST for the full
            # await budget. Checked on the publish return (not a
            # separate pre-check) so a subscriber disconnecting
            # between check and publish can't reintroduce the wait.
            return _BROWSER_ACTION_NO_RENDERER_RESULT
        try:
            await asyncio.wait_for(
                claimed.wait(),
                timeout=_sessions_facade._BROWSER_ACTION_CLAIM_GRACE_S,
            )
        except TimeoutError:
            # ``wait_for`` can time out in the same event-loop tick that
            # the claim handler sets the event. Honor that accepted lease
            # so the renderer cannot execute a side effect after we report
            # that no renderer claimed it.
            if not claimed.is_set():
                return _BROWSER_ACTION_NO_RENDERER_RESULT
        done, _pending = await asyncio.wait(
            {future},
            timeout=_sessions_facade._BROWSER_ACTION_AWAIT_S,
            return_when=asyncio.FIRST_COMPLETED,
        )
        if future in done and not future.cancelled():
            return future.result()
        # Timed out/cancelled with no renderer result (no subscribed app).
        return _BROWSER_ACTION_TIMEOUT_RESULT
    finally:
        # Drop registry entries so a resolved/timed-out action leaks nothing.
        if _browser_action_registry.get(action_id) is future:
            _browser_action_registry.pop(action_id, None)
        _browser_action_claim_events.pop(action_id, None)
        _browser_action_owners.pop(action_id, None)
        _browser_action_claims.pop(action_id, None)


def register_browser_routes(
    router: APIRouter,
    *,
    conversation_store: ConversationStore,
    auth_provider: AuthProvider | None = None,
    permission_store: PermissionStore | None = None,
) -> None:
    """Register the browser routes on router."""

    @router.post(
        "/sessions/{session_id}/browser/action_request",
        # Internal embedded-browser flow — hidden from the public API reference.
        include_in_schema=False,
        response_model=None,
    )
    async def browser_action_request(
        request: Request,
        session_id: str,
        body: dict[str, Any],
    ) -> dict[str, Any]:
        """
        Park one embedded-browser action and await the renderer result.

        Mints an ``action_id``, parks a Future owned by ``session_id``, publishes
        a ``browser.action_request`` event, gives a renderer a short claim grace,
        and then awaits up to ``_BROWSER_ACTION_AWAIT_S`` for the claimed action.
        An unclaimed request returns promptly so a non-renderer stream subscriber
        cannot cause the full timeout. Called by the runner's ``browser_*``
        dispatch, not the LLM.

        :param request: The inbound request, used for identity extraction.
        :param session_id: Session/conversation identifier, e.g.
            ``"conv_abc123"``.
        :param body: ``{"action": <str>, "args": <dict>}`` where ``action``
            is the ``browser_`` tool name minus the prefix.
        :returns: The renderer's action-result JSON, or the timeout result.
        :raises OmnigentError: 404 if no session exists.
        """
        user_id = _get_user_id(request, auth_provider)
        await _require_access_and_level(
            user_id, session_id, LEVEL_EDIT, permission_store, conversation_store
        )
        action = body.get("action")
        args = body.get("args")
        if not isinstance(action, str) or not action:
            raise OmnigentError(
                "browser action_request requires a non-empty 'action'",
                code=ErrorCode.INVALID_INPUT,
            )
        if not isinstance(args, dict):
            args = {}

        action_id = f"baction_{secrets.token_hex(16)}"
        event = BrowserActionRequestEvent(
            type="browser.action_request",
            action_id=action_id,
            action=action,
            args=args,
        )
        return await _relay_to_renderer(session_id, action_id, event.model_dump())

    @router.post(
        "/sessions/{session_id}/browser/devtools_request",
        # Internal agent-browser flow — hidden from the public API reference.
        include_in_schema=False,
        response_model=None,
    )
    async def browser_devtools_request(
        request: Request,
        session_id: str,
        body: dict[str, Any],
    ) -> dict[str, Any]:
        """
        Ask the session owner's Mac app about its browser for the DevTools proxy.

        Called by the runner's scoped CDP proxy, not the LLM. Only the session's
        bound runner may ask (its tunnel token), since ``attach`` answers with
        the app's DevTools secret. The request is relayed like
        ``action_request``, but only the owner's client may claim it, and a
        session shared with other editors never reaches the owner's browser.

        :param request: The inbound request, used for identity extraction.
        :param session_id: Session/conversation identifier, e.g.
            ``"conv_abc123"``.
        :param body: ``{"op": <str>, "args": <dict>}``, e.g.
            ``{"op": "tabs.create", "args": {"url": "about:blank"}}``.
        :returns: The app's result, ``{"ok": false, "error": "shared_session"}``,
            or the no-renderer or timeout result.
        :raises OmnigentError: 404 if no session exists, 400 without an ``op``,
            403 for anyone but the session's bound runner.
        """
        user_id = _get_user_id(request, auth_provider)
        await _require_access_and_level(
            user_id, session_id, LEVEL_EDIT, permission_store, conversation_store
        )
        op = body.get("op")
        args = body.get("args")
        if not isinstance(op, str) or not op:
            raise OmnigentError(
                "browser devtools_request requires a non-empty 'op'",
                code=ErrorCode.INVALID_INPUT,
            )
        await _require_bound_runner(request, session_id, conversation_store)
        flags = getattr(request.app.state, "feature_flags", FeatureFlags())
        if not flags.enabled(Feature.AGENT_BROWSER_DEVTOOLS):
            return DEVTOOLS_FEATURE_OFF_RESULT
        if permission_store is not None and await asyncio.to_thread(
            _shared_session, session_id, conversation_store, permission_store
        ):
            return DEVTOOLS_SHARED_SESSION_RESULT
        action_id = f"{DEVTOOLS_ACTION_PREFIX}{secrets.token_hex(16)}"
        event = BrowserDevtoolsRequestEvent(
            type="browser.devtools_request",
            action_id=action_id,
            action=op,
            args=args if isinstance(args, dict) else {},
        )
        return await _relay_to_renderer(session_id, action_id, event.model_dump())

    @router.post(
        "/sessions/{session_id}/browser/action_claim/{action_id}",
        # Internal embedded-browser flow — hidden from the public API reference.
        include_in_schema=False,
        response_model=None,
    )
    async def browser_action_claim(
        request: Request,
        session_id: str,
        action_id: str,
    ) -> dict[str, Any]:
        """
        Atomically claim a parked browser action (one winner per action).

        The request event fans out to every subscribed renderer; an atomic
        ``setdefault`` grants exactly one claim so they don't double-execute.
        Winner gets ``{"claimed": true, "claim_token": <token>}``; everyone
        else ``{"claimed": false}``.

        :param request: The inbound request, used for identity extraction.
        :param session_id: Session/conversation identifier, e.g.
            ``"conv_abc123"``.
        :param action_id: The action to claim, e.g. ``"baction_abc123"``.
        :returns: ``{"claimed": true, "claim_token": <str>}`` to the winner,
            ``{"claimed": false}`` to losers or for an unknown/expired action.
        :raises OmnigentError: 404 if no session exists; 403 when a DevTools
            directory request is claimed by anyone but the owner.
        """
        user_id = _get_user_id(request, auth_provider)
        await _require_access_and_level(
            user_id, session_id, _claim_level(action_id), permission_store, conversation_store
        )
        # Unknown / already-resolved action: nothing to claim.
        if _browser_action_owners.get(action_id) != session_id:
            return {"claimed": False}
        # Single-winner lease via atomic setdefault: a losing racer sees the
        # winner's token, not its own, and bails.
        claim_token = secrets.token_hex(16)
        existing = _browser_action_claims.setdefault(action_id, claim_token)
        if existing != claim_token:
            return {"claimed": False}
        claimed = _browser_action_claim_events.get(action_id)
        if claimed is not None:
            claimed.set()
        return {"claimed": True, "claim_token": claim_token}

    @router.post(
        "/sessions/{session_id}/browser/action_result/{action_id}",
        # Internal embedded-browser flow — hidden from the public API reference.
        include_in_schema=False,
        status_code=202,
        response_model=None,
    )
    async def browser_action_result(
        request: Request,
        session_id: str,
        action_id: str,
        body: dict[str, Any],
    ) -> dict[str, bool]:
        """
        Deliver a browser action result, resolving the parked Future.

        Guarded by owner + claim-token: the caller must present the token this
        action was leased under, so a renderer that lost the claim race can't
        resolve the Future with stale work (tokenless/mismatched → 403).

        :param request: The inbound request, used for identity extraction.
        :param session_id: Session/conversation identifier, e.g.
            ``"conv_abc123"``.
        :param action_id: The action being resolved, e.g. ``"baction_abc"``.
        :param body: ``{"result": <dict>, "claim_token": <str>}``.
        :returns: ``{"resolved": true}`` when the Future was set,
            ``{"resolved": false}`` when it was already done/gone.
        :raises OmnigentError: 404 if no session exists; 403 on a missing or
            mismatched claim token or an owner mismatch.
        """
        user_id = _get_user_id(request, auth_provider)
        await _require_access_and_level(
            user_id, session_id, _claim_level(action_id), permission_store, conversation_store
        )
        claim_token = body.get("claim_token")
        expected = _browser_action_claims.get(action_id)
        if not isinstance(claim_token, str) or expected is None or claim_token != expected:
            raise OmnigentError(
                "browser action result requires a matching claim_token",
                code=ErrorCode.FORBIDDEN,
            )
        # Only the session that issued the action may resolve it.
        if _browser_action_owners.get(action_id) != session_id:
            raise OmnigentError(
                "browser action is not owned by this session",
                code=ErrorCode.FORBIDDEN,
            )
        future = _browser_action_registry.get(action_id)
        if future is None or future.done():
            return {"resolved": False}
        result = body.get("result")
        future.set_result(result if isinstance(result, dict) else {"result": result})
        return {"resolved": True}


async def require_browser_target_write(
    *,
    session_id: str,
    user_id: str | None,
    value: str,
    conversation_store: ConversationStore,
    permission_store: PermissionStore | None,
) -> None:
    """Check a PATCH of the session's ``omnigent.browser_target`` label.

    Only the owner may point the agent at their Mac's browser (``local``), and never for a
    session others can add input to: the agent would act with the owner's logins.

    :param value: The new value; empty clears it back to ``auto``.
    :raises OmnigentError: ``INVALID_INPUT`` for an unknown value, ``FORBIDDEN`` for ``local``
        from anyone but the owner of an unshared session.
    """
    if value and value not in BROWSER_TARGETS:
        raise OmnigentError(
            f"{BROWSER_TARGET_LABEL} must be one of {sorted(BROWSER_TARGETS)}",
            code=ErrorCode.INVALID_INPUT,
        )
    if value != "local" or permission_store is None:
        return
    is_owner = await asyncio.to_thread(
        check_session_access,
        user_id,
        session_id,
        LEVEL_OWNER,
        permission_store,
        conversation_store,
    )
    if not is_owner:
        raise OmnigentError(
            "Only the session owner can give its agent this Mac's browser.",
            code=ErrorCode.FORBIDDEN,
        )
    if await asyncio.to_thread(_shared_session, session_id, conversation_store, permission_store):
        raise OmnigentError(
            "A shared session's agent cannot use the owner's Mac browser.",
            code=ErrorCode.FORBIDDEN,
        )


async def _require_bound_runner(
    request: Request, session_id: str, conversations: ConversationStore
) -> None:
    """Refuse a DevTools request that does not carry the session's bound runner's token.

    Applies on single-user servers too: another local process could otherwise get the
    app's DevTools secret.

    :raises OmnigentError: ``FORBIDDEN`` without the bound runner's tunnel token.
    """
    conversation = await asyncio.to_thread(conversations.get_conversation, session_id)
    allowed = getattr(request.app.state, "runner_tunnel_tokens", None)
    if conversation is None or not has_bound_runner_proof(
        request.headers.get(RUNNER_TUNNEL_TOKEN_HEADER), conversation.runner_id, allowed
    ):
        raise OmnigentError(
            "Only the session's runner may ask for the owner's browser.",
            code=ErrorCode.FORBIDDEN,
        )


def _shared_session(
    session_id: str, conversations: ConversationStore, permissions: PermissionStore
) -> bool:
    """Whether anyone besides the owner can add input to *session_id*'s session tree."""
    conversation = conversations.get_conversation(session_id)
    if conversation is None:
        return False
    root_id = conversation.root_conversation_id or conversation.id
    owner = conversations.get_session_owner(root_id, owner_only=True)
    if owner is None:
        return True
    return _shared_with_editors(root_id, owner, permissions)
