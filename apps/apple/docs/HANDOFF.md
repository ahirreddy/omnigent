# Handoff: native Apple apps (2026-11-28)

State of the `apple-native-scaffold` branch on `ahirreddy/omnigent`, for another agent to continue.
Read `apps/apple/AGENTS.md` and `apps/apple/README.md` first, then `follow-ups.md`.

## What the branch is

- Native Mac, iPhone and iPad clients for Omnigent. The Rust core in `client-core/` holds the
  protocol, the transcript reducer, decisions (question and approval cards), sync, caches and
  routing; `client-core/crates/omnigent-ffi` exposes it through UniFFI. SwiftUI and AppKit
  packages live in `apps/apple/Packages`, the apps in `apps/apple/Apps`, the embedded Chromium
  host in `apps/apple/WebHost` with `Packages/OmnigentWebLayer`, and the streamed remote browser
  host in `browser-host/`.
- Server and runner changes for agent browser control (Chrome DevTools MCP) are in
  `omnigent/runner/browser_devtools/`, behind the `agent_browser_devtools` feature flag. Design:
  `agent-browser-mcp-design.md`.
- Design rule from the owner: flows follow the web app (`web/`); the UI follows Mac conventions,
  system controls and color.

## Branches on the fork

- `apple-native-scaffold` at `25f298fba2`: upstream main merged at `e6b1623412` (261 commits).
  **Untested.** The last tested tip is `aae350a1db`. The merge kept both sides of four conflicts:
  - the feature flag lists keep `agent_browser_devtools` next to upstream's new flags;
  - in the Claude hook, `_read_hook_target` now records which header snapshot it started from,
    so the permission and elicitation hooks both renew a parked prompt's token through
    upstream's `_permission_hook_reauth`;
  - merge migration `b86f915dfc75` joins the two Alembic heads.
- `browser-tunnel` (`abe76e4edb`, 2 commits): a runner on another machine drives the Mac app's
  browser through the server, and only the session's bound runner gets the DevTools secret. Its
  last fast tier failed on an offline crate download in the test VM, not in a test; rerun, then
  merge.
- `remote-browser-provision-2` (`dc1bb7cb42`, 8 commits): the runner installs the remote CEF
  browser host on demand: a checksummed bundle with license notices, Linux bundles built on
  Debian 11 and refused if they need a newer glibc. The server advertises remote tabs only when it
  can offer them. Tests passed at `c7a28ef57f`; `dc1bb7cb42` adds one commit after that. The
  `browser-host-0.1.0` release upload waits for the owner's approval; after the upload, pin
  `host_release.json`.
- `chromium-extensions` (`092dd93b2c`): an unbuilt WIP snapshot of phase 2, which loads Chrome
  extensions in the embedded browser. The owner's constraint: no patched Chromium. If an
  extension needs one, drop it.

## What landed, 2026-11-04 to 2026-11-23

- **Transcript:** an NSTableView list with prerendered TextKit cells is the Mac default; text rows
  are the iOS default. Other work:
  - 120 Hz scrolling work, and a scroll gesture stays with the scroller it began in;
  - an offline message cache;
  - Working shows on send;
  - system notices, background tasks, sub-agent and task markers, and senders, as on the web.
- **Questions and approvals:** every question a harness can ask has a native card and the right
  reply. Codex (`request_user_input`, MCP forms and URL mode, command approvals with exec policy,
  persistence), Claude (AskUserQuestion with multi-select, previews and notes, permission
  suggestions, plan approval, MCP elicitations), Omni policy ASK and MCP forms, Pi, Devin,
  Cursor, Antigravity, Kiro, workflow questions, and sub-agent questions mirrored to the parent.
- **Parity sweeps (A to G):** these covered:
  - PRs: live checks, the diff tools, review threads;
  - automations and triggers, Workflows, Settings, custom agents;
  - the project kanban;
  - extensions pages, Omni Advisor, Canvas;
  - previews: CSV, Excel, Parquet, PDF, HTML and 3D;
  - Browser Annotate and Draw;
  - the floating New Agent panel, side chats, the terminal split;
  - reconnect and offline banners;
  - sidebar nesting and speed.
- **Browser:**
  - agents drive the local in-app browser and the remote browser through the full Chrome
    DevTools MCP;
  - a Browser chip lets the owner pick which browser the agent uses (`browser_switch`, with the
    owner's approval for this Mac);
  - Chromium tabs no longer freeze after a long hide;
  - large IPC messages arrive in the web layer.
- **Sidebar:** a session is colored whenever the managed sandbox it runs in (its own, or its
  family top's) is launching, waking or up. The list re-reads hosts when an owned session names
  a host the last read did not list, because a server announces a new host only to clients on its
  own replica.

## Question types: coverage

The core's `DecisionKind` (Approval, Choice, Form, ExternalPage, Unsupported) and
`PermissionOptions` cover every mode of the web's `ApprovalCard`. Producer fixtures live in
`client-core/crates/omnigent-core/src/decisions/`: `claude_tests.rs`, `codex_tests.rs`,
`omni_tests.rs`, `harness_tests.rs` and `tests.rs`. They have not been run against the merge yet.

## Open work, in order

1. **Test the merge.** Run:
   - the Rust core tests, every Swift package, and the Mac UI flows;
   - the Python tests where both sides changed code: the Claude native hook and bridge, Codex
     discovery and executor, runner dispatch and session resources, the executor adapter, feature
     flags, the tools registry, and the DB migrations.
2. **Parity gaps from the round-3 audit** of upstream `2cb6108999..e6b1623412`, all P1:
   - after a reload, rebuild a Claude `AskUserQuestion` call as an answered question card, and
     `ExitPlanMode` as an approved or declined plan card. The web does this in
     `answeredElicitationBlock` in `web/src/lib/itemsToBlocks.ts`; native shows a generic tool
     row. An answer ends at the next `", "<question>"="` or at the last quote;
   - mute a whole project (`project_mute` in `/v1/info`);
   - Inbox "Mark all as read";
   - "To…" rows for messages sent to other sessions;
   - link PR references in chat (a bare `#NUMBER` only to a PR the session links);
   - attachment upload progress with Cancel and Retry;
   - the creator of an agent-created session on its sidebar card.
3. **P2 parity:**
   - @-session mentions in a question's typed answer;
   - paste large text or files as chips;
   - undo restores a deleted mention;
   - save images from chat;
   - Open in GitHub in the file viewer;
   - Copy Markdown from the Markdown editor;
   - archived sessions in the palette's recents;
   - name a taken global shortcut and propose a free one;
   - the workspace tab context menu;
   - saved-workflow automation runs.
4. **Browser:**
   - merge `browser-tunnel` and `remote-browser-provision-2`;
   - release the host bundles;
   - finish extensions phase 2, or drop it;
   - the `browser_request_human` hand-off, where the agent asks a person to take over the
     browser; not started.
5. **Follow-ups** (`follow-ups.md`): Parquet ZSTD and LZO, the docked overview panel, Canvas edge
   cases, iOS browser-tool tests.

## How to build and verify

```sh
just ensure                                   # tools and git hooks
just apple-generate                           # Rust core, CEF, libghostty, Tuist
just core-test && just core-wasm-check        # Rust gate
just apple-build && just apple-build-appstore && just apple-build-ios
cd apps/apple && mise exec -- swiftlint lint --strict --config .swiftlint.yml
```

- Every Swift package: `swift test --package-path apps/apple/Packages/<Package>`.
- Mac UI tests take over the mouse and keyboard. The owner wants every test run in a VM, never on
  the Mac they work on.
- `just apple-install-local` builds and installs `Omnigent Native.app` (`ai.omnigent.mac.lab`).
  Don't install over a running copy without asking.
- Remote browser host: `browser-host/README.md`.

## Where things are documented

- Deferred work: `follow-ups.md` (check it first). Roadmap: `ui-ux-roadmap.md`, `ux-research/`.
- Browser: `agent-browser-mcp-design.md`, `remote-browser-design.md`,
  `browser-engine-decision.md`.
- Performance: `performance.md`. Real-app checklist: `verify-real-app.md`.
