"""Which CDP methods an agent may call through the scoped proxy.

The proxy forwards ordinary page-session traffic. PageScope filters extension frames and
execution contexts. The tables name the
exceptions: browser-level methods it emulates or forwards, methods refused
because they reach beyond the session's tabs (the profile's cookie jar, cache,
downloads, extensions, passkeys, the browser process), and actuating methods it
refuses while the user holds the tab.
"""

from __future__ import annotations

import dataclasses
from collections.abc import Mapping
from typing import Any, Final

# Browser-level methods forwarded unchanged; every other browser-level method
# that the proxy does not emulate is refused.
BROWSER_FORWARDED_METHODS: Final[frozenset[str]] = frozenset(
    {
        "Browser.getVersion",
        "Target.getBrowserContexts",
    }
)

# Domains refused on every session: they act on the whole profile or process.
REFUSED_DOMAINS: Final[frozenset[str]] = frozenset(
    {"Autofill", "Extensions", "PWA", "Tethering", "WebAuthn"}
)

# Individual methods refused on every session for the same reason.
REFUSED_METHODS: Final[frozenset[str]] = frozenset(
    {
        "Browser.close",
        "Browser.crash",
        "Browser.crashGpuProcess",
        "Browser.grantPermissions",
        "Browser.resetPermissions",
        "Browser.setDownloadBehavior",
        "Browser.setPermission",
        "Network.clearBrowserCache",
        "Network.clearBrowserCookies",
        "Network.deleteCookies",
        "Network.getAllCookies",
        "Network.setCookie",
        "Network.setCookies",
        "Page.setDownloadBehavior",
        "Storage.clearCookies",
        "Storage.clearDataForOrigin",
        "Storage.clearDataForStorageKey",
        "Storage.getCookies",
        "Storage.setCookies",
        "Target.attachToBrowserTarget",
        "Target.createBrowserContext",
        "Target.disposeBrowserContext",
        "Target.exposeDevToolsProtocol",
        "Target.openDevTools",
        "Target.sendMessageToTarget",
        "Target.setRemoteLocations",
    }
)

# Methods that change what the user sees or does, refused while the user holds
# the tab. Reads (snapshots, console, network, evaluation) keep working.
ACTUATING_DOMAINS: Final[frozenset[str]] = frozenset({"Input"})
ACTUATING_METHODS: Final[frozenset[str]] = frozenset(
    {
        "Browser.setContentsSize",
        "DOM.setFileInputFiles",
        "Emulation.setCPUThrottlingRate",
        "Emulation.setDeviceMetricsOverride",
        "Emulation.setEmulatedMedia",
        "Emulation.setGeolocationOverride",
        "Emulation.setTouchEmulationEnabled",
        "Emulation.setUserAgentOverride",
        "Network.emulateNetworkConditions",
        "Network.emulateNetworkConditionsByRule",
        "Page.close",
        "Page.handleJavaScriptDialog",
        "Page.navigate",
        "Page.navigateToHistoryEntry",
        "Page.reload",
        "Page.resetNavigationHistory",
        "Target.closeTarget",
    }
)

USER_IN_CONTROL_MESSAGE: Final[str] = (
    "user_in_control: the user has taken over this tab; wait for hand-back. Do not act on "
    "it until they hand it back, then take a fresh snapshot."
)

# Shown to the agent as an open JavaScript dialog on the tab while the user holds it:
# chrome-devtools-mcp refuses input tools on a page with an open dialog and quotes its text.
USER_IN_CONTROL_DIALOG_MESSAGE: Final[str] = (
    "user_in_control: the user has taken control of this tab; wait for hand-back. Nothing "
    "you send reaches the page until then; do not dismiss this."
)


def method_domain(method: str) -> str:
    """Return the CDP domain of *method*, e.g. ``"Input"`` for ``"Input.dispatchKeyEvent"``."""
    return method.split(".", 1)[0]


def is_refused(method: str) -> bool:
    """Whether *method* is refused on every session because it reaches beyond the tab."""
    return method in REFUSED_METHODS or method_domain(method) in REFUSED_DOMAINS


def is_actuating(method: str) -> bool:
    """Whether *method* acts on the page and must wait while the user holds the tab."""
    return method in ACTUATING_METHODS or method_domain(method) in ACTUATING_DOMAINS


def refused_message(method: str) -> str:
    """The error text for a refused *method*."""
    return (
        f"{method} is not available to agents: it reaches beyond this session's tabs "
        "(profile cookies, cache, downloads, extensions or the browser itself)."
    )


_URL_WHITESPACE: Final = str.maketrans("", "", "\t\r\n")


def is_extension_url(url: object) -> bool:
    """Whether the browser URL names an extension resource."""
    if not isinstance(url, str):
        return False
    scheme, delimiter, _ = url.lstrip().partition(":")
    return bool(delimiter) and scheme.translate(_URL_WHITESPACE).lower() == "chrome-extension"


@dataclasses.dataclass
class PageScope:
    """Frames and execution contexts exposed by one attached CDP session."""

    _contexts: dict[int, str | None] = dataclasses.field(default_factory=dict)
    _hidden_contexts: set[int] = dataclasses.field(default_factory=set)
    _hidden_frames: set[str] = dataclasses.field(default_factory=set)

    def permits(self, params: Mapping[str, Any], method: str = "") -> bool:
        """Whether the request or event names a permitted frame and known page worlds."""
        frame = params.get("frameId")
        if isinstance(frame, str) and frame in self._hidden_frames:
            return False
        for key in ("contextId", "executionContextId"):
            if key in params:
                context = params[key]
                # WebAudio’s string contextId identifies an audio graph.
                if (
                    key == "contextId"
                    and isinstance(context, str)
                    and method_domain(method) == "WebAudio"
                ):
                    continue
                if type(context) is not int or context not in self._contexts:
                    return False
        if "uniqueContextId" in params:
            unique = params["uniqueContextId"]
            return isinstance(unique, str) and bool(unique) and unique in self._contexts.values()
        return True

    def created_isolated_world(self, context: object) -> bool:
        """Admit the caller's new isolated world while keeping previously hidden worlds private."""
        if type(context) is not int or context in self._hidden_contexts:
            return False
        self._contexts.setdefault(context, None)
        return True

    def _visible_frame(self, frame: Mapping[str, Any], parent_visible: bool = True) -> bool:
        frame_id, parent = frame.get("id"), frame.get("parentId")
        if not isinstance(frame_id, str):
            return False
        if (
            not parent_visible
            or not isinstance(frame.get("url"), str)
            or is_extension_url(frame.get("url"))
            or (isinstance(parent, str) and parent in self._hidden_frames)
        ):
            self._hidden_frames.add(frame_id)
            return False
        self._hidden_frames.discard(frame_id)
        return True

    def filter_frame_tree(self, tree: dict[str, Any], *, parent_visible: bool = True) -> bool:
        """Remove private frame subtrees and report whether the root may be shown."""
        frame = tree.get("frame")
        if not isinstance(frame, dict):
            return False
        visible = self._visible_frame(frame, parent_visible)
        children = tree.get("childFrames")
        if isinstance(children, list):
            tree["childFrames"] = [
                child
                for child in children
                if isinstance(child, dict)
                and self.filter_frame_tree(child, parent_visible=visible)
            ]
        return visible

    def exposes_event(self, method: str, params: Mapping[str, Any]) -> bool:
        """Update the world's lifetime and suppress events about extension or unknown worlds."""
        if method == "Page.frameNavigated":
            frame = params.get("frame")
            return isinstance(frame, dict) and self._visible_frame(frame)
        if method == "Page.frameAttached":
            frame_id, parent = params.get("frameId"), params.get("parentFrameId")
            if (
                isinstance(frame_id, str)
                and isinstance(parent, str)
                and parent in self._hidden_frames
            ):
                self._hidden_frames.add(frame_id)
                return False
        if method == "Page.frameDetached":
            frame_id = params.get("frameId")
            if isinstance(frame_id, str) and frame_id in self._hidden_frames:
                self._hidden_frames.remove(frame_id)
                return False
        if method == "Runtime.executionContextsCleared":
            self._contexts.clear()
            self._hidden_contexts.clear()
            return True
        if method == "Runtime.executionContextDestroyed":
            context = params.get("executionContextId")
            if type(context) is not int:
                return False
            self._hidden_contexts.discard(context)
            if context not in self._contexts:
                return False
            del self._contexts[context]
            return True
        if method == "Runtime.executionContextCreated":
            world = params.get("context")
            if not isinstance(world, dict) or type(context := world.get("id")) is not int:
                return False
            origin = world.get("origin")
            aux = world.get("auxData")
            if (
                not isinstance(origin, str)
                or is_extension_url(origin)
                or (isinstance(aux, dict) and not self.permits(aux))
            ):
                self._contexts.pop(context, None)
                self._hidden_contexts.add(context)
                return False
            self._hidden_contexts.discard(context)
            unique = world.get("uniqueId")
            self._contexts[context] = unique if isinstance(unique, str) else None
            return True
        details = params.get("exceptionDetails")
        return self.permits(params, method) and (
            not isinstance(details, dict) or self.permits(details)
        )
