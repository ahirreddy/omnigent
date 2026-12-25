// Standalone workspace tab host for native Apple embedded WebKit views.
// Renders a single workspace view (Files, Diffs/Changes, Pull Requests, Tasks,
// Agents, or Search) without the full AppShell or ChatPage, and delegates
// cross-tab opens and title updates to the native host bridge.

import { Suspense, useCallback, useEffect, useMemo, useState } from "react";

import { RenderErrorBoundary } from "@/components/RenderErrorBoundary";
import { Toaster } from "@/components/ui/sonner";
import { SessionDescendantRuns } from "@/components/workflows/WorkflowRunRow";
import { useActiveRootSessionId, useSession } from "@/hooks/useSession";
import type { ChangedSort } from "@/lib/changedSort";
import { isFeatureEnabled } from "@/lib/capabilities";
import { useServerInfo } from "@/lib/CapabilitiesContext";
import { readFilesPanelPreferences, writeFilesPanelPreferences } from "@/lib/filesPanelPreferences";
import { useNavigate, useParams, useSearchParams } from "@/lib/routing";
import {
  commentSelectionLines,
  type CommentSelectionRequest,
} from "@/shell/commentSelectionHandoff";
import { ContentSearchPanel } from "@/shell/ContentSearchPanel";
import {
  FileViewerContext,
  type FilePosition,
  type OpenFileOptions,
  type PullRequestsTarget,
  type ShowPullRequestsOptions,
} from "@/shell/FileViewerContext";
import { SubagentPanelOpenerContext } from "@/shell/subagentPanelOpener";
import { SubagentsPanel } from "@/shell/SubagentsPanel";
import { TasksPanel } from "@/shell/TasksPanel";
import { useWorkspaceResources } from "@/shell/useWorkspaceResources";
import { LazyFileActionHost, LazyGoToFileHost } from "@/shell/workspaceTabsRouting";
import type { OpenOptions } from "@/shell/workspaceTabs/planOpen";
import type {
  LineRange,
  PullRequestView,
  WorkspaceLink,
  WorkspacePlace,
} from "@/shell/workspaceTabs/workspacePlace";
import { WorkspacePlaceView } from "@/shell/workspaceTabs/placeViews/WorkspacePlaceView";
import { useChatStore } from "@/store/chatStore";

type EmbeddedKind = "files" | "changes" | "pulls" | "pull" | "tasks" | "agents" | "search";

const VALID_PR_VIEWS: readonly PullRequestView[] = ["summary", "comments", "commits", "changes"];

interface NativeHostMessage {
  type: string;
  [key: string]: unknown;
}

function postNativeHost(message: NativeHostMessage): boolean {
  try {
    const webkit = (
      window as unknown as {
        webkit?: { messageHandlers?: { omnigentHost?: { postMessage: (msg: unknown) => void } } };
      }
    ).webkit;
    const handler = webkit?.messageHandlers?.omnigentHost;
    if (!handler) return false;
    handler.postMessage(message);
    return true;
  } catch {
    return false;
  }
}

function parsePositiveInt(raw: string | null): number | undefined {
  if (!raw) return undefined;
  const parsed = Number.parseInt(raw, 10);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : undefined;
}

function parseLineRange(params: URLSearchParams): LineRange | undefined {
  const start = parsePositiveInt(params.get("line"));
  if (start === undefined) return undefined;
  const end = parsePositiveInt(params.get("endLine"));
  const column = parsePositiveInt(params.get("column"));
  return {
    start,
    ...(end !== undefined && end >= start ? { end } : {}),
    ...(column !== undefined ? { column } : {}),
  };
}

function embedUrlForPlace(sessionId: string, place: WorkspacePlace): string | null {
  const encodedId = encodeURIComponent(sessionId);
  const params = new URLSearchParams();
  switch (place.kind) {
    case "files": {
      if (place.path) params.set("path", place.path);
      if (place.line) {
        params.set("line", String(place.line.start));
        if (place.line.end !== undefined) params.set("endLine", String(place.line.end));
        if (place.line.column !== undefined) params.set("column", String(place.line.column));
      }
      if (place.comment) params.set("comment", place.comment);
      const q = params.toString();
      return `/embed/workspace/${encodedId}/files${q ? `?${q}` : ""}`;
    }
    case "changes": {
      if (place.path) params.set("path", place.path);
      if (place.line) {
        params.set("line", String(place.line.start));
        if (place.line.end !== undefined) params.set("endLine", String(place.line.end));
      }
      if (place.range) {
        params.set("base", place.range.base);
        if (place.range.head) params.set("head", place.range.head);
      }
      if (place.fileTab) params.set("fileTab", "1");
      const q = params.toString();
      return `/embed/workspace/${encodedId}/changes${q ? `?${q}` : ""}`;
    }
    case "pulls":
      return `/embed/workspace/${encodedId}/pulls`;
    case "pull": {
      params.set("url", place.url);
      if (place.view && place.view !== "summary") params.set("view", place.view);
      if (place.commit) params.set("commit", place.commit);
      if (place.path) params.set("path", place.path);
      if (place.line) params.set("line", String(place.line.start));
      const q = params.toString();
      return `/embed/workspace/${encodedId}/pull?${q}`;
    }
    case "tasks":
      return `/embed/workspace/${encodedId}/tasks`;
    case "agents":
      return `/embed/workspace/${encodedId}/agents`;
    case "search": {
      if (place.query) params.set("q", place.query);
      const q = params.toString();
      return `/embed/workspace/${encodedId}/search${q ? `?${q}` : ""}`;
    }
    default:
      return null;
  }
}

function titleForPlace(place: WorkspacePlace): string {
  switch (place.kind) {
    case "files": {
      if (!place.path) return "Files";
      const parts = place.path.split("/").filter(Boolean);
      return parts[parts.length - 1] ?? "Files";
    }
    case "changes": {
      if (!place.path || !place.fileTab) return "Diffs";
      const parts = place.path.split("/").filter(Boolean);
      return `${parts[parts.length - 1] ?? place.path} (Diff)`;
    }
    case "pulls":
      return "Pull Requests";
    case "pull": {
      const match = /\/(\d+)(?:[/?#]|$)/.exec(place.url);
      const base = match ? `PR #${match[1]}` : "Pull Request";
      return place.commit ? `${base} · ${place.commit.slice(0, 7)}` : base;
    }
    case "tasks":
      return "Tasks";
    case "agents":
      return "Agents";
    case "search":
      return "Search";
    default:
      return "Workspace";
  }
}

function openPlaceInNativeHost(
  sessionId: string,
  place: WorkspacePlace,
  options?: { newTab?: boolean },
): boolean {
  switch (place.kind) {
    case "files":
      return postNativeHost({
        type: "openWorkspaceTab",
        sessionId,
        kind: "files",
        path: place.path ?? null,
        line: place.line?.start ?? null,
        comment: place.comment ?? null,
        newTab: options?.newTab === true,
      });
    case "changes":
      return postNativeHost({
        type: "openWorkspaceTab",
        sessionId,
        kind: "changes",
        path: place.path ?? null,
        line: place.line?.start ?? null,
        newTab: options?.newTab === true,
      });
    case "pulls":
      return postNativeHost({
        type: "openWorkspaceTab",
        sessionId,
        kind: "pulls",
        newTab: options?.newTab === true,
      });
    case "pull":
      return postNativeHost({
        type: "openWorkspaceTab",
        sessionId,
        kind: "pull",
        url: place.url,
        commit: place.commit ?? null,
        newTab: options?.newTab === true,
      });
    case "tasks":
      return postNativeHost({ type: "openWorkspaceTab", sessionId, kind: "tasks" });
    case "agents":
      return postNativeHost({ type: "openWorkspaceTab", sessionId, kind: "agents" });
    case "search":
      return postNativeHost({
        type: "openWorkspaceTab",
        sessionId,
        kind: "search",
        query: place.query ?? null,
      });
    case "agent":
      return postNativeHost({
        type: "openNative",
        path: `/c/${encodeURIComponent(place.id)}`,
      });
    default:
      return false;
  }
}

function buildPlace(kind: EmbeddedKind, params: URLSearchParams): WorkspacePlace {
  switch (kind) {
    case "files": {
      const path = params.get("path") ?? undefined;
      const line = parseLineRange(params);
      const comment = params.get("comment") ?? undefined;
      return {
        kind: "files",
        ...(path ? { path } : {}),
        ...(line ? { line } : {}),
        ...(comment ? { comment } : {}),
      };
    }
    case "changes": {
      const path = params.get("path") ?? undefined;
      const line = parseLineRange(params);
      const base = params.get("base");
      const head = params.get("head") ?? undefined;
      const fileTab = params.get("fileTab") === "1" ? true : undefined;
      return {
        kind: "changes",
        ...(path ? { path } : {}),
        ...(line ? { line } : {}),
        ...(base ? { range: { base, ...(head ? { head } : {}) } } : {}),
        ...(fileTab ? { fileTab } : {}),
      };
    }
    case "pulls":
      return { kind: "pulls" };
    case "pull": {
      const url = params.get("url") ?? "";
      if (!url) return { kind: "pulls" };
      const rawView = params.get("view") ?? "summary";
      const view: PullRequestView = VALID_PR_VIEWS.includes(rawView as PullRequestView)
        ? (rawView as PullRequestView)
        : "summary";
      const commit = params.get("commit") ?? undefined;
      const path = params.get("path") ?? undefined;
      const line = parseLineRange(params);
      return {
        kind: "pull",
        url,
        view,
        ...(commit ? { commit } : {}),
        ...(path ? { path } : {}),
        ...(line ? { line } : {}),
      };
    }
    case "tasks":
      return { kind: "tasks" };
    case "agents":
      return { kind: "agents" };
    case "search": {
      const query = params.get("q") ?? undefined;
      return { kind: "search", ...(query ? { query } : {}) };
    }
  }
}

export function EmbeddedWorkspacePane() {
  const { sessionId = "", kind: rawKind = "files" } = useParams<{
    sessionId: string;
    kind: string;
  }>();
  const [searchParams] = useSearchParams();
  const navigate = useNavigate();
  const serverInfo = useServerInfo();

  const kind: EmbeddedKind = (
    ["files", "changes", "pulls", "pull", "tasks", "agents", "search"].includes(rawKind)
      ? rawKind
      : "files"
  ) as EmbeddedKind;

  const { session } = useSession(sessionId || null);
  const rootSessionId = useActiveRootSessionId(kind === "agents" ? sessionId || null : null);

  // For Tasks, bind the chat store so native agent todos & live journal stream updates arrive.
  useEffect(() => {
    if (kind !== "tasks" || !sessionId) return;
    void useChatStore.getState().switchTo(sessionId);
    return () => {
      if (useChatStore.getState().conversationId === sessionId) {
        void useChatStore.getState().switchTo(null);
      }
    };
  }, [kind, sessionId]);

  const permissionLevel = session?.permissionLevel ?? null;
  const needsWorkspaceResources =
    kind === "files" ||
    kind === "changes" ||
    kind === "pulls" ||
    kind === "pull" ||
    kind === "search";
  const { environmentQuery, showFilesPanel, isChangedPath } = useWorkspaceResources({
    sessionId: needsWorkspaceResources ? sessionId : undefined,
    permissionLevel,
    shareWorkspaceFiles: session?.shareWorkspaceFiles,
  });

  const [sort, setSort] = useState<ChangedSort>(() => readFilesPanelPreferences().sort);
  const [showHidden, setShowHidden] = useState(true);
  const handleSortChange = useCallback((next: ChangedSort) => {
    setSort(next);
    writeFilesPanelPreferences({ ...readFilesPanelPreferences(), sort: next });
  }, []);

  const place = useMemo(() => buildPlace(kind, searchParams), [kind, searchParams]);
  const [localPlace, setLocalPlace] = useState<WorkspacePlace>(place);
  useEffect(() => {
    setLocalPlace(place);
  }, [place]);

  const [positionRequest, setPositionRequest] = useState<FilePosition | undefined>(() => {
    const line = parseLineRange(searchParams);
    return line ? { line: line.start, endLine: line.end, column: line.column } : undefined;
  });
  useEffect(() => {
    const line = parseLineRange(searchParams);
    setPositionRequest(
      line ? { line: line.start, endLine: line.end, column: line.column } : undefined,
    );
  }, [searchParams]);

  // Keep native tab title synced with in-tab navigation (e.g. chosen file or pull request).
  useEffect(() => {
    postNativeHost({
      type: "syncWorkspaceTitle",
      sessionId,
      title: titleForPlace(localPlace),
    });
  }, [sessionId, localPlace]);

  const handleNavigate = useCallback(
    (next: WorkspacePlace, options: { replace: boolean }) => {
      setLocalPlace(next);
      const url = embedUrlForPlace(sessionId, next);
      if (url) navigate(url, { replace: options.replace });
    },
    [navigate, sessionId],
  );

  const handleOpen = useCallback(
    (link: WorkspaceLink, options: OpenOptions) => {
      const targetSession = link.session ?? sessionId;
      const targetPlace = link.place;
      const sameSession = targetSession === sessionId;
      const wantsNewTab = options.disposition === "new";

      // Plain click in the Files tree navigates in-place inside the Files tab; ⌘-click opens a new tab.
      if (
        sameSession &&
        !wantsNewTab &&
        options.origin === "files-tree" &&
        targetPlace.kind === "files" &&
        localPlace.kind === "files"
      ) {
        handleNavigate(targetPlace, { replace: false });
        return;
      }

      // Clicking a PR inside the Pull Requests list opens in-place unless ⌘-clicked.
      if (
        sameSession &&
        !wantsNewTab &&
        targetPlace.kind === "pull" &&
        (localPlace.kind === "pulls" || localPlace.kind === "pull")
      ) {
        handleNavigate(targetPlace, { replace: false });
        return;
      }

      if (openPlaceInNativeHost(targetSession, targetPlace, { newTab: wantsNewTab })) {
        return;
      }
      handleNavigate(targetPlace, { replace: false });
    },
    [handleNavigate, localPlace.kind, sessionId],
  );

  const handleOpenFile = useCallback(
    (path: string, options?: OpenFileOptions) => {
      const line: LineRange | undefined =
        options?.line !== undefined
          ? {
              start: options.line,
              ...(options.endLine !== undefined ? { end: options.endLine } : {}),
              ...(options.column !== undefined ? { column: options.column } : {}),
            }
          : undefined;
      const target: WorkspacePlace = { kind: "files", path, ...(line ? { line } : {}) };
      if (!openPlaceInNativeHost(sessionId, target)) {
        handleNavigate(target, { replace: false });
      }
    },
    [handleNavigate, sessionId],
  );

  const handleCommentOnFile = useCallback(
    (request: CommentSelectionRequest) => {
      const pos = commentSelectionLines(request);
      const target: WorkspacePlace = {
        kind: "files",
        path: request.path,
        ...(pos ? { line: { start: pos.line, ...(pos.endLine ? { end: pos.endLine } : {}) } } : {}),
      };
      if (!openPlaceInNativeHost(sessionId, target)) {
        handleNavigate(target, { replace: false });
      }
    },
    [handleNavigate, sessionId],
  );

  const handleOpenGithubTab = useCallback(
    (prUrl?: string) => {
      const target: WorkspacePlace = prUrl
        ? { kind: "pull", url: prUrl, view: "summary" }
        : { kind: "pulls" };
      if (!openPlaceInNativeHost(sessionId, target)) {
        handleNavigate(target, { replace: false });
      }
    },
    [handleNavigate, sessionId],
  );

  const handleShowPullRequests = useCallback(
    (target: PullRequestsTarget, options: ShowPullRequestsOptions) => {
      const next: WorkspacePlace =
        target.kind === "pull"
          ? { kind: "pull", url: target.url, view: target.view ?? "summary" }
          : { kind: "pulls" };
      if (
        !openPlaceInNativeHost(sessionId, next, {
          newTab: options.background === true,
        })
      ) {
        handleNavigate(next, { replace: false });
      }
    },
    [handleNavigate, sessionId],
  );

  const handleOpenSubagent = useCallback((childSessionId: string): boolean => {
    return postNativeHost({
      type: "openNative",
      path: `/c/${encodeURIComponent(childSessionId)}`,
    });
  }, []);

  const fileViewerContextValue = useMemo(
    () => ({
      openFile: handleOpenFile,
      openGithubTab: handleOpenGithubTab,
      showPullRequests: handleShowPullRequests,
      isChangedPath,
      conversationId: sessionId || undefined,
      workspaceRoot: environmentQuery.data?.root ?? null,
      workspaceHome: environmentQuery.data?.home ?? null,
      sessionHostId: session?.hostId ?? null,
    }),
    [
      handleOpenFile,
      handleOpenGithubTab,
      handleShowPullRequests,
      isChangedPath,
      sessionId,
      environmentQuery.data?.root,
      environmentQuery.data?.home,
      session?.hostId,
    ],
  );

  const textSearchAvailable =
    showFilesPanel && isFeatureEnabled(serverInfo, "workspace_content_search");

  const renderBody = () => {
    if (!sessionId) {
      return (
        <div className="flex flex-1 items-center justify-center p-6 text-sm text-muted-foreground">
          No session selected.
        </div>
      );
    }
    switch (localPlace.kind) {
      case "files":
      case "changes":
      case "pulls":
      case "pull":
        return (
          <WorkspacePlaceView
            conversationId={sessionId}
            place={localPlace}
            filesTab={localPlace.kind === "files" && searchParams.get("fileTab") !== "1"}
            active
            keyboardTarget
            onNavigate={handleNavigate}
            onOpen={handleOpen}
            onCommentOnFile={handleCommentOnFile}
            files={{
              sort,
              onSortChange: handleSortChange,
              showHidden,
              onShowHiddenChange: setShowHidden,
              permissionLevel,
            }}
            position={positionRequest}
          />
        );
      case "tasks":
        return (
          <TasksPanel
            conversationId={sessionId}
            active
            renderWorkflowRuns={(workflowId) => (
              <SessionDescendantRuns sessionId={sessionId} workflowId={workflowId} />
            )}
          />
        );
      case "agents":
        return (
          <SubagentsPanel
            conversationId={sessionId}
            rootSessionId={rootSessionId ?? sessionId}
          />
        );
      case "search":
        return <ContentSearchPanel conversationId={sessionId} onFileSelect={handleOpenFile} />;
      default:
        return null;
    }
  };

  return (
    <FileViewerContext.Provider value={fileViewerContextValue}>
      <SubagentPanelOpenerContext.Provider value={handleOpenSubagent}>
        <div
          className="flex h-screen w-screen flex-col overflow-hidden bg-background text-foreground"
          data-testid="embedded-workspace-pane"
        >
          <RenderErrorBoundary name={kind} resetKey={`${sessionId}:${kind}`}>
            <Suspense fallback={null}>
              {needsWorkspaceResources && (
                <>
                  <LazyFileActionHost />
                  <LazyGoToFileHost
                    sessionId={sessionId || null}
                    openFile={handleOpenFile}
                    showTextSearch={() => {
                      openPlaceInNativeHost(sessionId, { kind: "search" });
                    }}
                    textSearch={textSearchAvailable}
                  />
                </>
              )}
              {renderBody()}
            </Suspense>
          </RenderErrorBoundary>
          <Toaster position="bottom-right" />
        </div>
      </SubagentPanelOpenerContext.Provider>
    </FileViewerContext.Provider>
  );
}
