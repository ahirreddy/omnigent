# Native Apple apps handoff (2026-11-29)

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

- `apple-native-scaffold` includes upstream main at `c3ef3b84d3`, merged in `937f359a5f`.
  The native composer accepts MP4, MOV and WebM when the server offers file delivery.
  The merged Claude hooks, session resources, feature flags and database migrations passed
  their affected Python suites. The core tests include receipt reconciliation after reconnect.
- `browser-tunnel` and `remote-browser-provision-2` merged in `2095b2525f`. The remote runner
  can reach the Mac browser through the session tunnel or install a browser host on demand.
  Browser host 0.1.0 is published for Linux x86-64, Linux arm64 and macOS arm64. The runner
  pins each asset's SHA-256 and size in `omnigent/runner/browser_provisioning/host_release.json`.
- Native Chromium extension management is on the main branch in `995f9abeb0`. Content
  scripts, a toolbar action, a popup and an options page ran in the embedded browser. The
  private profile remained clean.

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
`omni_tests.rs`, `harness_tests.rs` and `tests.rs`. The merged Rust suite passed.

## Verification on November 29

- All 130 named Mac UI workflows passed across the full run and focused reruns. These included
  attaching a photo from the system picker, opening a conversation from its notification, and
  creating a saved-workflow automation. The Mac application UI package passed all 1,221
  cases together on the integrated checkout at `09157b1e53`.
- The affected Python suites passed 2,521 tests with 13 skips. The combined Rust suite passed
  3,218 tests with one ignored. Newer changes also have focused host, rendering and editor tests.
- Reloading restores answered questions and plan cards. Projects can be muted, Inbox can mark
  all read, and session lists preserve nesting and show the creator. Chat shows messages sent
  to other sessions, linked PR references and attachment upload progress with Cancel and Retry.
- Accepted sends reconcile by server receipt across reconnects. The composer uses the harness
  for immediate or queued input. History prefetch and caching preserve scroll position. The
  latest three tool rows retain their positions as tools finish.
- On the Mac, right-click a tab for Split Right or Split Down, or drag a tab to any pane edge.
  Terminal links follow the pane’s link-opening preference. Control-0 resets text size.
- A newly opened nested session routes file uploads to its inherited host. The native
  workspace discovers side chats opened on other clients without moving focus and remembers
  dismissed tabs on reopen.
- The native Gadget library follows the selected server’s capabilities. On servers that check
  shares one at a time, Shared with you lists previously opened links that still grant access.
- Native pull requests cover the 50 operations served by the public workspace host. Changing
  the comparison base restores the corresponding discussions and viewed marks. Protected
  images follow the active viewer’s grants and share a bounded cache across open PR pages.
- A new named compute host joined a selected development server, accepted a prompt and returned
  the fixture model’s reply. The same host identity and a directory under its home survived
  stop/start. Live resource readings, extension of the lease, restart and port forwarding in
  both directions were exercised.
- Agent control of the Mac browser passed with the real Chrome DevTools MCP, both locally and
  via the session tunnel. A signed Mac app displayed an H.264 stream from a remote Chromium
  host, accepted input while the user held control, and returned that exact tab to the agent.
- In the native Video Settings popover, a viewer could inspect the stream. Taking control
  enabled rate, quality, codec and scale changes. Switching H.264 to JPEG and back preserved
  the page and its input. With a 60 fps target, the animated fixture delivered 58 fps at the
  remote host and 21 fps during a separate native viewer run through the test tunnel.
- The mounted Mac composer drew all 900 edited text states at about 120 per second. A
  screen capture measured 105–109 visible glyph changes per second on the virtual display.
- Local Chromium presented 2,502 frames on a 120 Hz virtual display with zero compositor
  drops. Active animation ran at 117–119 fps. Input reached a frame in 6 ms median and
  10 ms at the 95th percentile. A separate 60 Hz run presented 1,310 frames with zero
  drops. Sustained cadence on a physical display and hardware decode on a physical mobile
  device still require hardware verification. Platform entitlements and provider-specific
  checks are tracked in [the follow-up list](follow-ups.md).

- A fresh Claude Code terminal and a fresh Codex terminal both changed the server’s reported
  model from their own model picker before sending a turn. Codex also reported its initial
  model and kept the new selection through a forwarder reconnect. The Codex app-server
  confirmed goal set, pause, resume and clear. Claude confirmed set and clear, including a
  cold read of its transcript. Its live pause tool was unavailable in the test profile.
- In the signed Mac app, two independent conversations kept their own goals and models.
  An unopened sidebar row followed a goal set and clear. A chat `/goal` command reached its
  session. After relaunch, a fresh terminal update changed the visible goal and model,
  including the model name while Smart Routing was enabled.
- From **⌘T → Remote Browser**, a signed Mac app opened a fresh tab on the session’s remote
  Chromium host. With the codec left on Automatic, the stream delivered 137 H.264 frames
  over eight seconds, including a keyframe. Text entered in the Mac tab reached a form
  on the remote host and changed the page title. The New Tab page and + menu expose
  other browser profiles separately. A second signed run delivered 163 H.264 frames in
  eight seconds. After the viewer handed control back, the session’s browser MCP read the
  same page title, field value and greeting. [Remote browser instructions](../README.md#open-a-remote-browser-with-live-video)
- All 1,235 Mac AppUI tests passed together, including launch refusal, retry in the original
  pane, restoration during a capability check and closing a tab during provisioning. The
  goal and model backend suites passed 350 tests. The combined Rust run passed 3,233 tests
  across the core, FFI and protocol with one opt-in server smoke test skipped.
- The native sidebar requests newly watched rows when opening a folder or paging. Reconnect
  restores the full watch set. Thirty server WebSocket tests and 27 native transport tests
  covered this change. Claude and Devin permission approvals also advertise when a written
  decline reaches the agent.

## Completion by priority

On Mac, choose **Layout** in the tab strip and select a pane to split it right or down.
Drop a tile on an edge to move it, or in the center to swap. The tab, pane header and layout
map share a number. A pane’s × closes its tab. For the primary chat, × closes its pane and
keeps the session tab available. Use Option-Command-Left or Right to cycle through numbered
panes, and **Tab → Swap with Next Pane** to exchange their contents. Browser commands follow
the focused pane. Signed guest tests exercised both drops and both close paths.

**Goals, model, effort and permissions.** In a Claude Code or Codex native session, enter
`/goal` in chat to open its controls, or `/goal <objective>` to set one. The
conversation and its sidebar row show the confirmed goal. A terminal clear removes
both indicators. The composer and inspector follow the running model and reasoning
effort. A permission change updates the mode control. Signed guest checks saw idle changes
from both real terminals before another turn. To verify, switch between two sessions, then reopen the first
after changing its model or clearing its goal in the terminal. Each conversation
should recover its own latest state. Use an updated server and owning runner for
durable goal and model reports. An older server can return a configured model on
first open before a terminal report arrives.

1. **Requested native workflows.** The signed Mac build at `09157b1e53` covers live Classic
   host management, the local and remote agent browsers, recursive pane splits, link handling,
   nested-session permissions, text sizing, and conversation rendering. The verification above
   records the hardware and frame rates actually measured.
2. **Upstream feature sweep.** The seven high-priority features and the 17 smaller entries in
   the original comparison have native implementations. The follow-up pass tested clicking
   a session mention in both a newly submitted answer and a restored card, opening failed
   image previews in the matching workspace, and canceling the shell confirmation when
   closing a group of tabs. Ordinary tabs closed and the shell stayed open. Scope checks
   prevent a child session from opening files through another session's viewer.
3. **Inherited follow-ups.** The server now records runner acceptance for regular messages
   with a stable ID. An exact retry of an accepted send or edit returns its receipt. A
   confirmed refusal permits another attempt. A lost runner response leaves delivery
   uncertain and requires reconciliation. This change includes a database migration and
   takes effect on an updated server. Stopping a turn preserves queued uploads. The native
   tab overview can also reopen a specific recently closed tab.

The [remaining follow-ups](follow-ups.md) include browser shutdown, mobile hardware tests,
enterprise sign-in, and product decisions such as registering as the system default browser.
The original parity checklist covers a narrower set of features than this longer list.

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
