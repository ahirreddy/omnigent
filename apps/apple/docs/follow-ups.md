# Native apps: follow-up list

The running list of deferred and follow-up work for the native Apple apps and the Rust core.
Keep it current:
- add items when work is deferred;
- move finished items to "Done", with the date and the change that closed them;
- link the design doc that has the details instead of repeating them here.

## Browser: Apple passkeys and http/https

Details: [browser-engine-decision.md](browser-engine-decision.md), sections "Entitlements and the
Apple process" and "Recommendation and plan" (phase 1b).

- [ ] **Register `OmnigentMac` as a web browser.** Add `CFBundleURLTypes` for `http` and `https`
  to the Info.plist. Apple's passkey criteria expect it, and it also makes Omnigent selectable as
  the default browser in macOS. Deferred by the user on 2026-11-01; decide before the entitlement
  request.
- [ ] **Apply for the passkey entitlement.** Request `com.apple.developer.web-browser.public-key-credential`
  through "macOS Browsers Passkeys"
  (https://developer.apple.com/contact/request/macos-browsers-passkeys/). The Account Holder
  submits it for `ai.omnigent.mac.webhost`, probably `ai.omnigent.mac` too, and
  `ai.omnigent.mac.appstore` if the WKWebView edition needs passkeys for arbitrary sites. Until
  then, iCloud Keychain passkeys and Touch ID don't work in the Chromium browser. Security keys,
  Okta FastPass and 2FA codes work without it.
- [ ] **After approval:** enable the capability on the App ID and create a Developer ID
  provisioning profile for the host bundle. Add the Release-only host entitlements
  (`web-browser.public-key-credential`, `keychain-access-groups`
  `$(AppIdentifierPrefix)org.chromium.Chromium.webauthn`). The exact diff is in the doc.
- [ ] **Run the manual hardware checklist:** YubiKey with a PIN, iCloud Keychain passkeys,
  phone-as-passkey over Bluetooth, and Okta (see the doc's "Manual test checklist").

## Browser: CEF

- [ ] **Okta SSO extension:** it returned `NotSupported` for the Chromium host in the spike. Retest
  with a Developer ID-signed build, and compare with Google Chrome's
  `chrome://histograms/Enterprise.ExtensibleEnterpriseSSO`. If Okta flows need it, add a per-site
  WebKit fallback (`BrowserEngineKind`); the trade-off is that the tab uses WebKit cookies.
- [ ] **Managed allowlist** for local-network access, so organisations can pre-approve Okta
  FastPass's loopback probe.
- [ ] **WebKit WebAuthn:** the spike was inconclusive ("document is not focused"). Retest in a
  focused window.
- [x] **External links (2026-11-29):** clearing an older engine error preserves the tab’s
  notice when no application handles a link.
- [ ] **Prebuilt engine pipeline (phase 2):**
  - Stand up 2+ self-hosted Apple Silicon builders (64 GB RAM, 1 TB+ SSD, label
    `chromium-engine`).
  - Move `scripts/engine/chromium-engine.yml` to `.github/workflows/`.
  - Publish a first unpatched `omnigent.1` build to prove the pipeline, then pin
    `scripts/engine/omnigent-cef.lock`.
- [ ] **CEF patches (phase 2b):**
  - native back/forward history restore (today we rebuild history with placeholders)
  - tab freeze and discard hooks, with memory-pressure handling
  - renaming the WebAuthn keychain group to `ai.omnigent.mac.webhost.webauthn`
  - proprietary codecs (H.264, AAC), after a license review
  - Widevine, which needs a separate agreement with Google
- [ ] **Custom Chromium host (phase 3),** only if Chrome Web Store extensions or Chrome's own
  TabManager become requirements.
- [ ] **Known CEF limits, not yet scheduled:**
  - DevTools opens in a separate window
  - audio detection covers `<audio>`/`<video>` only
  - clearing site data is coarse
  - Chrome Enterprise device-trust checks can never pass outside Google Chrome

## Browser: Chrome extensions

Details: [../Packages/OmnigentWebLayer/DESIGN.md](../Packages/OmnigentWebLayer/DESIGN.md),
"Extensions (protocol 1.7)". Unpacked and imported extensions, toolbar popups, commands and the
agent shield work on stock CEF. Each item below needs a patched Chromium (or the custom host of
phase 3); none is worked around.

- [ ] `chrome.tabs` / `chrome.windows` / `chrome.tabGroups`: our views are not in Chrome's
  `BrowserList`, so `tabs.query` returns `[]` and popups that read "the current tab" fail.
- [ ] The omnibox keyword (`omnibox`): there is no Chrome omnibox to type it in.
- [ ] Context menus (`contextMenus`): items are created but never shown in our menus.
- [ ] Web Store installs and updates: no Chrome install UI; domain-restricted extensions need a
  signed-in Chrome to download (401), so they come in through "Import from Google Chrome".
- [ ] Commands get no `tab` argument (needs `chrome.tabs`), and `Extensions.triggerAction` needs a
  tab target.
- [ ] Content scripts run in user-profile tabs that agents drive; keeping them out per tab needs
  a hook in Chromium's script injection. The DevTools gate already keeps agents out of
  extensions' pages, frames and worlds.

## Agent browser over Chrome DevTools

Details: [agent-browser-mcp-design.md](agent-browser-mcp-design.md).

- [ ] The DevTools request route accepts a server-wide allow-listed runner tunnel token as
  an alternative to the session's bound runner credential. Strict per-runner binding when a
  server configures shared tunnel credentials remains open.

## Remote browser

Details: [remote-browser-design.md](remote-browser-design.md).

- [x] Compared every native remote keyboard code against Chromium 156.0.8078.80. The tables
  cover all 119 named Mac scancodes and 154 named USB keyboard-page usages. AppKit also sends
  Fn, and ISO keyboards can report usage 0x32 for the physical Backslash position.
- [ ] Confirm hardware H.264 decode on a physical iPhone/iPad (simulators have no hardware decoder;
  the renderer logs the VideoToolbox probe at launch).
- [x] Remote agent CDP and tab mapping, handoff and takeover. The Mac client displayed the
  remote tab, accepted native input under user control and returned it to the waiting agent.
- [x] Native video controls show the delivered rate and host-confirmed stream settings. The
  controlling viewer can change the frame-rate target, quality, codec and H.264 scale.
- [ ] Remaining remote-browser design work covers profiles and hardware encoders.
- [ ] **Share the CEF core between the OWL host and `browser-host/`.** M1 copied and adapted the
  portable parts of `WebHost/Sources` (popups, JS dialogs, IME, cursor mapping) instead of
  extracting them, to leave the Mac host untouched. Extract them into `browser-host/core` with
  both hosts building it.
- [x] **Agent-created tabs over CDP.** The runner maps `Target.createTarget` to the session’s
  browser tab directory. A real MCP-created Chromium tab painted on the Mac over H.264.
- [ ] **macOS host: `CefShutdown` stalls** while Chromium releases a Keychain handle (seen when
  launched from an agent shell). The watchdog now returns exit status 3 and reaps its helpers
  on timeout. This was verified by stalling a test network process. Normal shutdown with a
  persisted cookie profile and over SSH finished in under 0.4 s on the test Mac. The
  original Keychain-specific cause is still unconfirmed.
- [ ] **Re-run the M0 render and live bench on a 2-4 vCPU cloud VM** before fixing the CPU
  budget and the Linux display default (headless Ozone vs Xvfb).
- [ ] **Package the host** (G1): done: static libjpeg-turbo, `browser-host/scripts/build-bundle.sh`,
  on-demand install in the runner, `omnigent browser install|status`, license notices in every
  bundle, Linux bundles built on Debian 11 (`--container`, glibc 2.31 floor checked). Clean
  runners passed on linux-x86_64 (Ubuntu 22.04 and 24.04, Debian 12), linux-arm64 and
  darwin-arm64. Bundles for all three platforms are published and pinned by size and SHA-256
  in `host_release.json`. Remaining work:
  - Publish a replacement darwin bundle from the corrected build recipe. It compiles pinned
    libjpeg-turbo for macOS 13 and checks the deployment targets before packing.
  - CI that builds the bundles.
- [ ] **Chromium sandbox on Ubuntu 24.04.** Its AppArmor policy withholds capabilities inside
  user namespaces, so the host runs with `--no-sandbox` there. Ship an AppArmor profile for the
  host (with `--system-packages`) to keep the sandbox.
- [x] **Gate remote browser tabs on the server.** `/v1/info.remote_browser` (on with
  `agent_browser_devtools`) offers them; `OmnigentRemoteBrowser` still forces them for
  development.
- [x] **iOS remote tab input (E3).** Tapping a remote field opens its keyboard. Marked text,
  selection and committed input reach Chromium, and pinch zooms the video.
- [x] **macOS IME caret.** The candidate window follows the visible remote caret. When the host
  has no visible caret, it opens at the bottom of the page.
- [ ] **Video off the main thread:** frames hop to the main actor before
  `AVSampleBufferDisplayLayer` enqueue; move enqueue to a dedicated queue if main-thread stalls
  show up in frame age.

## Server (upstream omnigent)

- [x] **Edit approvals:** permission hooks, SDK tools and tool-call policy gates attach bounded
  path and line summaries before truncating the preview. Whole-file writes have no prior line
  count. Replace-all operations and comparisons beyond the work budget retain the reported path.
- [x] **Codex file-change approvals.** The native card lists the proposed files from the
  matching session, thread, turn and item. A replayed request can recover its live item from
  Codex. The card stays actionable when the app-server cannot supply the proposed files.
- [x] **Approval feedback:** harness hook cards advertise `params.accepts_feedback`. Claude and
  Devin permission approvals deliver denial text. Native clients keep the known hook and plan
  behavior for older servers and honor an explicit false on newer cards.
- [x] **Busy-session Queue and Send Now.** The composer offers only modes confirmed by the
  connected runner. Claude, Codex, Devin, Kimi, OpenCode and Pi can report native timing when
  their running harness supports it. A confirmed refusal keeps the message available for retry.
  An unconfirmed receipt retains its identity. Older and unsupported runners keep the draft
  editable until the turn ends.
- [x] **Runner restart:** a new binding and a tunnel reconnect skip the saved Stop marker.
  A runner that has to end a scaffold turn itself closes the response so the server saves
  the text shown before Stop. A later user message starts one new turn.
- [x] **Session delete:** the server returns the runner's resource-cleanup failure and keeps the
  session and its files so deletion can be retried after the browser becomes available.
- [x] **Message retry:** exact regular-session retries reuse a durable runner acceptance receipt.
  A confirmed refusal permits another attempt. An unknown delivery stays unresolved until the
  user can check the session. Concurrent retries share a dispatch, and an edited body gets a new item.

- [ ] **APNs push for phone supervision.** Device registration, the outbox and delivery for
  input requests and turn ends, with the identifier-only payload and the security model in
  [phone-supervision.md](phone-supervision.md) ("Server half"). Start from the NativeLab
  prototype (`mobile_notifications.py`, `mobile_apns.py`); move its outbox to the server
  database before running more than one process. Then register from the apps
  (`omnigent_core::notifications::push`) and add a Notification Service Extension for titles.
- [ ] **Device-link pairing tokens:** short-lived, single-use tokens in the pairing code for
  accounts and OIDC servers (phone-supervision.md, "Pairing tokens (v2)").
- [x] **Session updates snapshot.** Native paging, folder and pin changes now request rows
  for newly watched ids only. Opening or reconnecting the socket still requests a full snapshot.
  The web's shared socket retains full snapshots for joining tabs.
- [x] **One sidebar read.** On servers advertising `sidebar_snapshot`, native first paint
  reads the first sessions page, pins, projects, order and up to 16 open folder pages from
  `GET /v1/sidebar`. Folders beyond the limit and previously unseen legacy labels use normal
  folder paging. Older servers retain their existing reads.

## Native apps: loading

- [ ] **High priority — preserve the workspace when session updates disagree.** In one incident
  the updates WebSocket removed 80 watched IDs. The sidebar went from 79 sessions to zero,
  then eight. An authenticated list refresh restored 79 about 17 seconds later. A previous
  HTTP 500 had already recovered. Investigate why the server emitted the bulk removal.
  Cover this sequence and failed list reads (HTTP 499, 5xx, and network errors) during refresh
  and cold start, including a stale cancellation arriving after a successful retry. Verify that
  the same account recovers its tabs, panes, selection and drafts across a relaunch, and that
  sessions for which access was revoked stay inaccessible.

- [ ] **Reduce sequential `/v1/info` reads.** The core retains queue protocol support from
  connection discovery and shares overlapping feature reads, including remote New Tab, skills,
  creation and pull requests. A later read fetches current flags. Refreshing pages, settings
  or harness setup starts a fresh request that subsequent feature readers can join. Opening
  a session's journal and inspector reuses their successful panel read for up to 30 seconds
  on the same connection. A journal retry or connection refresh invalidates that handoff.
  Broader reuse across separate reads needs an invalidation signal for mutable capabilities.

## Apps

- [x] **Read state:** this device remembers its read and unread marks per server and account
  across relaunches. A failed write keeps the local mark until the server reports it.
- [ ] **Phone supervision on a physical iPhone:** approve from the Lock Screen end to end (Face
  ID, background launch, the saved sign-in), and check that `BGAppRefreshTask` runs. The
  Simulator can't verify either; see [phone-supervision.md](phone-supervision.md).
- [ ] **Sub-agents:** a running child's elapsed time uses the wall clock.
- [x] **iPhone:** the first populated transcript layout and a rotation keep the latest row
  above the decision dock and composer. A reader partway up keeps their row on resize.
- [ ] **iPhone and iPad collection transcript** (the default list; `stack` falls back):
  - [x] Previous and next user message buttons support Option-Command-Up/Down. Scrolling up
    reveals Jump to the first message, which reads earlier pages and lands at the beginning.
  - Check on a device: the bars' soft scroll-edge effect over the UIKit scroll view, and the
    rows sliding with the keyboard for a reader at the end.
- [ ] **iPhone and iPad text rows** (the collection list's default, `TranscriptCollectionTextView`;
  `-omnigent:message-text swiftui` falls back to SwiftUI rows). Drawn as text: settled answers
  and prompts that are one run of text, code blocks and tables that fit included. Still SwiftUI
  rows:
  - messages with a block only SwiftUI draws (display math, a diagram, an image, a table wider
    than the column), attachments, @-mentions, a long prompt's fold, Interrupted, a shared
    session author's avatar, and the latest answer (its action row); host those parts inside
    the text row, as the Mac's `TranscriptTableBlockView` and `TranscriptTableAccessoryView`;
  - CLI style (the Mac's `TranscriptTableCLICell` has no iOS counterpart yet);
  - [x] Code headers offer Wrap, Download and Copy. Turning Wrap off lets code scroll
    horizontally, and the preference survives row reuse.
  - a drawing taller than 16,384 pixels (about 5,400 pt at 3x) keeps its row SwiftUI's; split
    such a run into tiles instead.
  - [x] The rich transcript on Mac, iPhone and iPad follows Bold Text for prose and code.
    Changing it updates cached rows and table measurement.
  - Memory: drawings are kept under the shared 256 MB budget (`MessageTextRasters`); a long
    answer at 3x is tens of MB. Measure on a device and lower the budget for iPhone if needed.
  - Still drawn on the main thread: a message that scrolls into view before the prewarm has
    drawn it (messages citing workspace paths always, as the prewarm doesn't build them), and
    one a width change brings into view with no drawing at either width; no live run stands in.
  - Check on the iPhone 17 Pro (Debug build, no transcript arguments; the simulator draws at
    60 Hz, the phone at 120):
    - Scroll a long session fast both ways: no blank or late rows, no hitches in the Instruments
      Animation Hitches template, and text as sharp as the SwiftUI rows' (3x).
    - Long press a word in an answer and in a prompt: the word selects with handles over the
      drawing, drag the handles across lines, and the edit menu shows Copy, then Reply, Ask in
      Side Chat and Message (its submenu has Copy, Fork from Here, Copy Link, Share and Copy
      Message ID). Copy and paste into Notes: plain text, no list bullets, visible text.
    - Reply and Ask in Side Chat quote the selection into the composer or a side chat.
    - To select across messages on iPhone or iPad, choose Select Across Messages from the edit
      menu, the message menu or VoiceOver actions. Adjust the native text handles, use Earlier
      Message or Later Message to include more history, then choose Copy, Reply or Ask in Side Chat.
    - Long press a prompt's bubble padding and an answer's "Worked for" line: the message's
      context menu lifts the row. A tap ends a selection.
    - Tap a link in an answer: it opens (and a workspace file opens in the app).
    - A code block's Copy shows "Copied" and the code pastes; Download opens the file exporter.
      A table's Copy, Download and Expand menus work.
    - Settings › Accessibility › Larger Text at the largest sizes: rows lay out again at the
      new size without overlaps; compare with the stack list.
    - Light and dark mode switched with a session open: the drawn text, code surfaces and
      bubbles change color.
    - VoiceOver: swipe through an answer (headings say "heading", links are links and open,
      code blocks read "Code block, …" then Download, Copy and the code), and the actions rotor
      offers Copy, Fork from here, Copy link, Reply and Ask in side chat.
    - Rotate, and on iPad show and hide the sidebar: no row goes blank; each shows its old
      drawing, shrunk to fit when narrower, until its drawing at the new width lands a moment
      later, and the reader stays on the row they read.
    - Memory in Xcode's gauge after scrolling a 300-turn session end to end and back.
- [ ] **Onboarding (Mac):** offer the remote runner in "Where do you work today?" where
  Electron does (Databricks-managed servers only).
- [ ] **Invite links:** `https://…/register?invite=` links open in the browser; only
  `omnigent://host/register?invite=` links and pasted links reach the app. Opening the https form
  needs associated domains on the server.
- [x] **Harness account refresh.** Settings probes the selected, supported online host when
  opened or refreshed. Configured rows show the reported account. A failed probe keeps the
  last account and offers Retry. Harness details
  include MCP servers, skills and plugins where the host supports them.
- [x] **Harness credential choices.** Authenticate offers managed gateway setup for Claude,
  Codex and Pi where available, and personal sign-in for Claude and Codex. The host reports
  readiness after setup. API keys and custom gateway URLs remain available.
- [ ] **Split view on the unfolded Duo:** the hinge layout applies only when both sides of the
  crease are at least 320 pt in the detail column; with the sidebar shown it probably falls back
  to the fraction layout. Verify on hardware.
- [ ] **Test data:** remove the two "Tabs fixture" sessions from the integration server's
  database.
- [x] **Right panel, Pull Requests:** supports review threads and replies, title and description
  edits with attachments, provider account selection, a resizable file tree, split diffs,
  stored pull requests while the host is offline, and polling while checks run.
- [x] **Pull request base remote:** the inspector lets owners switch between eligible GitHub
  remotes reported by the workspace and shows the host-confirmed choice. Each pull request
  keeps its own account preference.
- [x] **Right panel, Agents:** the list uses the reported harness mark on the parent and on
  identified coding children. Other children keep their role icons. Add agent remains hidden
  in both clients.
- [x] **Mac transcript selection popup:** drag between displayed message text runs to quote them
  with Reply or Ask in side chat, or copy them. Folded prompts contribute their displayed preview
  and intervening wide tables contribute their cells. Hold a drag beyond the top or bottom edge
  to extend it through more messages in that pane.
- [x] **Mac tabs:** the titlebar measures the space beside New Tab and the session controls
  after AppKit lays them out, including when the number of viewers changes in a split.
- [ ] **Lint:** `SupportingScreens`, `AdapterTests` and `NativeAppE2EUITests` have pre-existing
  swift-format/lint findings.

- [x] **Mac sidebar:** Running and Needs you use the same native label style as the other
  navigation rows when focus moves between windows.
- [ ] **iOS sidebar:** the swipe actions still use system orange (Pin) and indigo (Archive).
- [ ] **Mac sidebar:** the Inbox badge counts sessions that need you (matching the Dock and menu
  bar); the web counts pending requests plus unseen comments.

- [x] **CLI composer:** the status line shares the agent, model and effort choices with the chat
  composer. The host control opens the bound host’s details and permitted connection actions, or
  the host picker when starting a session.
- [ ] **CLI style:** fold the non-message hover host (`cliActions`) into the shared
  `messageActionsHost` once it takes arbitrary actions.
- [x] **Message image attachments:** uploaded images use their session file; embedded raster
  images are read on demand by message and content index. Servers without the message-image
  route show an unavailable preview. Transcript rows and saved snapshots retain only references.
- [ ] **Markdown: file links** to paths outside the workspace are not linked: the web opens them
  in its viewer through `?base=host` reads, which the core's workspace paths refuse by design
  (`workspace/path.rs`). Needs host-absolute list and read in the core and the file viewer.
- [x] **CLI style on iOS:** the request list and detail opened from the dock use the
  terminal canvas in the active color scheme.
- [ ] **CLI style on iOS:** the unfolded iPhone Duo is untested; the Xcode 27.2 simulator has no
  unfold control (the inner display stays off).
- [ ] **iOS navigation bar:** scrolled to the top, a conversation's large title is not drawn (chat
  and CLI on iPhone), which leaves an empty band under the bar buttons. Suspect
  `TitlebarBackdrop`, which fills the top safe area.
- [ ] **Gallery device frames:** conversation pages put the touch composer over the home
  indicator, but on the simulators it sits above the bottom safe area (iPhone 17 Pro, folded
  Duo). The gallery's bottom inset does not reach the page's own `safeAreaInset`.

- [ ] **Gallery:** page and flow toolbars leak into the gallery window's toolbar; captures draw
  modals and the tab strip in place (Open in Window shows the real chrome).
- [ ] **Gallery:** add `initial…` parameters so it can preset server settings panes, Inbox
  selection and the palette query (they live in private view state).
- [ ] **Gallery:** export takes about 1 s per image (blur and shadow rasterization); render at 1x
  or in parallel. Tests' `RenderSupport` could reuse `CatalogExporter.render`.
- [ ] **UI review from the gallery:** sign-in screens use system blue instead of the Omnigent theme;
  "Tell the agent instead" with a shared draft opens in both the inline card and the dock.

- [x] **Tabs: primary chats accumulate.** Tabs are now scoped per session (`SessionTabGroups`):
  the strip shows the selected session's tabs only, and session-less pages have none.
- [x] **Browser commands in split view.** The visible, focused page owns the Browser menu,
  Find, and keyboard shortcuts. A mounted Mac test switched between two browser panes and chat,
  verified which page received each command, and kept both pages mounted.
- [x] **Tab grid pictures:** switching tabs or sessions retains the visible pane for the
  iPhone and iPad overview. Each window and viewer has a separate scope in the ten-picture
  memory cache. Browser, terminal, extension and combined-grid tabs use their icon and title.
- [x] **Tab grid search and reorder:** the iPhone and iPad overview filters title, subtitle and
  address and can move cards by dragging or by choosing Move Earlier or Move Later. Filtered
  moves keep the original tab-strip order as their reference.

- [ ] **iPhone Duo unfolded:** the Xcode 27.2 simulator can't unfold, so the unfolded posture
  (safe areas, size classes, the `.division` region, camera position, `ArrangementView`'s axis)
  is unverified; check on hardware or a later Xcode. Folded was measured: 466x678 pt, an 84 pt
  trailing status column, and `ArrangementView` stacking vertically 50/50.
- [ ] **Gallery:** status-bar SF Symbols (Wi-Fi, battery) don't render in exports.

- [ ] **Fork:** the Mac fork sheet has extra empty space below its content; take iPhone/iPad fork
  screenshots once the iOS re-render loop is fixed.

- [ ] **Flaky test:** `OmnigentTerminalUITests.ConfigAndInputTests.configParses` intermittently
  segfaults in `ghostty_config_new` (null dereference), likely a race in libghostty's global
  initialization when Swift Testing runs suites in parallel; serialize the suite or initialize once.

- [x] **Host reconnects:** terminal and remote browser panes keep the last frame visible for a
  three-second reconnect grace period, then offer a retry in place. An exhausted retry budget and
  unavailable host reads explain how to recover. Authentication and ended-session messages retain
  their specific actions.
- [x] **Tabs (Mac):** hovering a tab shows its full title, kind, visible pane number and
  available session, site or activity details. The preview stays inside the window and leaves
  selection, close, drag and context-menu gestures on the tab.
- [ ] **Sandboxes, not yet native:** the sandbox model preview (`inference_models`,
  `configuration_revision`), the Databricks git-credentials hint, the sandbox certificate preflight,
  remembering the last sandbox repositories, and re-checking a chosen profile's revision before
  launch (the server rejects a stale one). Verified against fake servers only: the local
  server has `sandbox_profiles` off.
- [x] **Share sheet:** the server's public access levels and a mobile QR code are available.
  A session code keeps the current permissions. A code for an open workspace file requires
  confirmed workspace sharing.
- [ ] **Share sheet people search:** the web gets suggestions from an embedder-provided directory.
  Native accepts a typed principal.
- [ ] **Archive Undo and worktrees:** after the server's grace the worktree is gone and Undo
  only warns; recreating it needs a runner launch with `existing_branch` for the unarchived
  session.
- [ ] **Sidebar edits, the hold after a saved write:** the core keeps showing a saved edit for
  12 s (`INTENT_HOLD_MS`, three of the list socket's 4 s rescans) so a list frame read before
  the write cannot put the old value back. Whether such a frame arrives after the answer in
  practice has not been measured; measure it against a real server and shorten or drop the hold.
- [ ] **Sidebar edits, in a real window:** edits that show before the server answers are covered
  by store and offscreen tests only. Not yet run in a macOS VM: archive then Undo while the
  server is slow, and a refused edit's alert with Retry.
- [ ] **Tests (Mac):** with the Mac UI tests trimmed to what needs real input, two things have no
  automated check: message actions (Copy, Fork) appearing only on hover, and the pane-focus
  shortcuts (Option-Command-Arrow). Cover them with a render test that forces the hover state and
  a test of the command table.
- [ ] **Gallery:** the iPad split page renders poorly in the gallery canvas.

- [ ] **Contrast:** under dark Increase Contrast the needs-you text goes nearly white in Dracula,
  Gruvbox and Nord; a lighter capsule fill would keep the hue. Selected-row text under dark
  Increase Contrast is 6.8-6.9:1 in Catppuccin and Nord (AA, not the 7:1 target).
- [ ] **System blue left:** the iPad keyboard-focus ring on the selected row, the inspector Agents
  list glyphs, and `BrowserSignInViews` alternative sign-in links.
- [ ] **Type:** move row metadata ("2y", server status) to `Theme.mutedText`; put the CLI's
  `CLIMetrics` gaps on the 4 pt grid.

- [ ] **iOS large titles** don't draw anywhere (the conversation band was replaced with inline titles;
  the sidebar's "Omnigent" band is still empty); possibly AppShell's nested NavigationStack.
- [ ] **Folded Duo UI tests:** XCUITest can't navigate (the outer display is captured rotated and the
  back button isn't found); Duo is verified by screenshots only.
- [x] **Read-only sessions:** a viewer can choose **Fork to continue** from the composer.
  The server checks read access before creating the viewer's own copy.
- [ ] **Split view under the titlebar:** a split pane's transcript stops at the toolbar, so the Mac
  draws its flat toolbar background over the panes instead of the soft scroll edge. Extending the
  panes under the bar (`ignoresSafeArea` with `safeAreaPadding`, or an open-top clip) moved the
  browser tab's chrome under the tab row, whose AppKit view ignores SwiftUI safe areas.
- [ ] **Glass in render tests:** `cacheDisplay` draws neither Liquid Glass nor its content, so
  offscreen renders flatten ``GlassSurface`` to a material (`flattensGlass`). System glass
  (toolbar items, `.glass` buttons) still draws nothing there; the gallery's
  `--gallery-capture window` shows the real thing.
- [ ] **Settings › Servers, not yet native:** connecting GitHub, Databricks and OAuth MCP services
  opens the server's web settings, because `/v1/connections/*/connect` needs the browser's
  cookie session; changing a member's role (the server has no role API: roles come from its
  admin list). Add Policy lists registry parameters by name (the core's JSON is unordered) and
  takes a models list as text (the web fills `x-enum-source: models` from its Claude models).
- [ ] **Device preferences without a consumer yet** (keys as on the web): Always steer
  (`omnigent:always-steer`, composer), Always use a worktree and Default base branch
  (`GitPreferences`, new-session form), Delete worktrees on archive (archive action), and "Show
  only the final answer" (`omnigent:fold-assistant-narration`): `TurnLayout` always folds a settled
  turn's progress messages, and the toggle needs a `TranscriptMemo` input plus a Codex
  final-answer marker the rows lack. Interface typography (size and family) has no native
  setting: the Mac app follows the system's text sizes, and Chat text size is under Transcript.
- [x] **In-app conversation links:** clicking the same web address returns to its open page in
  that conversation and browser profile. The query and fragment identify distinct pages.
- [ ] **Preferences, partly native:** the right panel has no pinned-tabs setting (its tabs are fixed).
- [x] **Composer:** `/mcp` shows the agent's servers and the session host's servers for its
  harness, including inherited hosts. It refreshes on return from sign-in or with Refresh.
  Registry services use the server's web sign-in or native MCP Settings for typed credentials.
- [x] **Composer history:** Up starts recall from an empty field. In a recalled prompt, Up at
  the beginning and Down at the end browse history. Within the text the arrows move the caret.
- [x] **File comments:** selecting a marked range, its gutter or a comment link opens the
  Comments panel beside or below the file. It selects the exact linked comment, including
  on Sent; comments sharing a line are individually selectable. The panel offers Edit,
  Resolve, Reopen, Delete, Address All and Copy Link according to permission.
- [ ] **File editor:** highlighting while editing and the web's Markdown toolbar (Normal,
  headings, quote, bold, italic, strikethrough, code, link, lists) are ported; the editor has no
  line numbers, and the toolbar has no table insert, undo/redo or copy buttons (the system's
  Undo and Copy work). Unsaved edits are asked about on window close and quit (Mac) and saved
  on tab close and when the scene goes to the background (iOS).
- [x] **Sidebar reload:** refresh preserves a loaded window beyond 1,000 ordinary sessions by
  following the server cursor. A failed page leaves the previous window visible for a retry.
- [x] **Sidebar search and quick filters:** Search all sessions carries the inline query into
  the server-backed title and message search. Running and Needs you can page past empty
  groups, looking through up to three pages automatically before waiting for Load more.
- [ ] **Canvas:** Return and Space open a card only with keyboard
  navigation on (System Settings), as a Mac's buttons take the focus.
- [x] **Fork notifications:** dismissing a running fork shows its progress in the window. A
  completed fork offers Open, a failure stays until dismissed, and reopening the same form
  rejoins its pending request.
- [ ] **Host import review (Mac):** only "This Mac" onboarding asks for the review. The web
  also reviews a remote runner, which native onboarding doesn't offer (see Onboarding above).
- [ ] **Session overview:** Files changed counts the Changes list as the host reports it. Confirm
  how untracked files contribute to the line counts.
- [x] **Settings › Archived:** retention uses the archive timestamp when the server supplies it.
  The project picker discovers archive memberships beyond the visible page, including legacy
  labels and archived-only projects. Selecting a project pages its own archived sessions.
- [x] **Shared conversations:** another contributor's prompt shows their initials and accessible
  name on Mac, iPhone and iPad, using the signed-in account and the session's grants.
- [x] **Files panel downloads:** Mac file rows offer a Download button. On iPhone or iPad,
  long-press a file and choose Download to save it to Files.
- [x] **Error card recovery:** Continue in another directory checks the chosen host and path before
  creating a fork. Compaction failures offer Fork Session. A pending sign-in fetches the live link
  and lets the reader copy its current code in both transcript styles.
- [ ] **Session view parity left:** show the sub-agent's name on its approval card, remember the
  right panel per session and hide the Pull Requests tab in workspaces without git.
- [ ] **Automations editor, still short of the web:** the folder is a typed path (no host folder
  browser), a project can only be picked (the web also creates one from a typed name), there is no
  timezone picker (the saved or device zone is kept), and a run's unread dot ignores this device's
  read marks. The run history reloads every 30 s rather than waiting on a started run's row.
- [ ] **Mac performance, next levers** (numbers and tools in [performance.md](performance.md)):
  opening a long session costs about 3 s of main-thread CPU in Debug and switching back to its
  tab about 1.5 s, because a tab's content is rebuilt (keep recent tabs alive, or fewer views per
  markdown block); streaming into a long session uses 30-40% of the main thread (the transcript
  body re-renders per delta).
- [ ] **Mac rendering, measured and left** (numbers in [performance.md](performance.md), "Left
  as it is", the eighth pass and the ninth):
  - A session's change that moves its row (it becomes the most recent, changes section, is
    pinned, enters or leaves the filter) still renders the sidebar list once, and the moved
    row twice. Two running sessions that pass each other in the order do it at each event.
    An outline that takes a move as a move, or an order that holds while a session runs,
    would avoid it; the second is a product choice.
  - Grouped by status or by last update, the sidebar builds its state for each list change
    to see whether a row regrouped. The core's index knows the order; it could report the
    section too.
  - A draft's first character and its last one deleted cost about twice a key (11-13 ms
    against 5-6 in the measured window, which has no menu bar). It is not the sidebar: the
    time is in the window's layout pass and the toolbar's items updating. Send's enabled
    state, its shortcut and its place in the pill were each measured and are not it; the
    placeholder was not measured.
  - A resize step still rebuilds the tab strip's toolbar item menu form (9-11% of a step's
    layout samples), which SwiftUI does for any toolbar item whose content changes. A strip
    drawn outside the toolbar item would not pay it; the strip, its drag region and the
    overflow behaviour then have to be rebuilt by hand.
  - A session or page switch renders every sidebar row on screen, not the two whose
    selection changed: `List(selection:)` runs the view that holds its binding. It needs
    rows SwiftUI can skip (no closures made in the list's body).
  - A tab switch between two chats is 45-80 ms, about three quarters of it SwiftUI's
    graph update for the tab that shows and an eighth the toolbar's items; no hidden chat
    and no row is laid out in it. Nothing found to take out.
  - A chat under its own terminal follows every window size (its tab is shown), where a
    chat behind another tab keeps its size until it shows.
  - `Apps/Omnigent-macOS/Sources/ServerWindowRoot.swift` hands the selection, the badge and
    the selected tab to `serverWindow(_:desktop:selection:status:onRoute:)`. The Mac app
    target builds with it; its hosted tests have not run (they run in a VM).
  - A chat left in Terminal mode drops its terminal surface while hidden (100-165 ms to come
    back), and Terminal back to Chat builds the composer again (about 250 ms).
  - A session that is not open renders its chat five to seven times and lays the window
    out in eight or more passes as its header, rows, turns and terminals arrive (tenth
    pass). One update for what arrives together would cut the passes; it changes how a
    session hydrates.
  - `ConversationStore.apply` digests every row for each delta (`digestRows`): 0.25 ms at
    603 rows against 0.005 ms at three, for a hidden chat as for the shown one. A digest
    kept per row, or the core not sending deltas for a session no window shows, would
    take it out.
  - A chat's rows body reads the rows inside SwiftUI's tracking the first time, so the
    first change after it is built renders the rows once more, hidden or not. A chat shown
    before the change's notice ran can publish the same rows twice.
  - A key that changes the composer's height lays out the shown tab's column; one that
    does not reaches the composer and the shown tab's outer layout once. Holding a height
    change inside the composer needs the transcript's bottom inset to stop following it.
  - iPhone and iPad keep three sessions open and three conversations built; a Mac keeps
    six and eight. Their memory with more was not measured.
  - The tenth pass's counts are from a hosted offscreen window; the list of what to
    measure in a real window is at the end of that pass in performance.md.
  - The twelfth pass's counts (the session's toolbar controls and right panel around the
    tabs) are from a hosted offscreen window. A chat to browser or terminal switch and the
    way back were not timed in a real window since; the eleventh pass had 190-350 ms, a
    third of it adding and removing the toolbar items the switch no longer touches.
  - iPad still shows each chat's own toolbar items and right panel, so its split has the
    panel between the panes and a page's pane shows no session controls. The Mac's window
    chrome (`sessionChrome(_:)`) would serve it; its panel column and sheet differ.
  - With a side chat or sub-agent tab focused, the Mac toolbar's session menu is the
    window's session's. The side chat's own Export, Copy Session ID and Archive are in no
    toolbar; its tab's menu renames it and Rename Session still acts on it.
  - A resize across 560 pt of detail column removes a terminal chat's Chat / Terminal
    switch from the toolbar and puts it back, and at the strip's 220 pt minimum a trailing
    item folds or shows again: 19-30 menu forms and item viewers moved, a hitch of a step
    each. A switch that stayed in the toolbar at compact width would fold instead.
  - A resize step lays the toolbar out twice where AppKit alone lays out once, both inside
    one window frame change (1-2 ms of a hosted step). Not the strip's SwiftUI size: a
    strip sized only by its anchor's constraint had the same two.
  - A terminal-style chat takes each resize step's width through the top of the
    transcript and back, so a step measures two viewports of rows. Holding the rows' width
    through a live resize leaves them short of the window's edge or clipped until it ends.
  - In a transcript of a thousand rows a resize step walks every row: `scrollTo` of the
    marker after the rows looks its id up through the `ForEach`, and the turn rail and
    `updateActiveTurn()` map every entry per visibility change. 74-93 ms a step hosted
    against 20 ms; under 2% of the real profile's samples.
  - A hidden tab that never showed follows the column's width class, so a session restored
    behind the window renders at a resize across the compact width.
  - The eleventh pass's counts are from a hosted offscreen window and the existing Release
    samples; what to measure in a real window is at the end of that pass in performance.md.
  - A file an agent changes reloads the kept chats whose session directory is the changed
    session's, holds it or is inside it. An agent that writes outside its own directory, into
    another open session's unrelated one, no longer reloads that session's panel. Deciding
    by the changed file's path, not the session's directory, would cover it.
- [ ] **Transcript read by an assistive client** (cause and numbers in
  [performance.md](performance.md), "A layout that never ended"). The rows are in a plain stack
  while VoiceOver, Voice Control, Accessibility Inspector or a UI test reads the window:
  - Every row is built at the first read: 0.82 s for 83 rows in Debug against 0.075 s lazy.
    Not measured for a session of a thousand rows, or in Release.
  - The reader's place moves once if the first read happens while they are scrolled up (the
    offset holds and the content above grows). The width-change restore in
    `TranscriptScrollState` could hold the place at the switch.
  - Rows are rebuilt at the switch, so state a row keeps itself (an expanded tool call) resets.
  - The other lazy stacks (`TurnRail`, the pages, the inspector) were not checked for the
    same loop.
  - Report the loop to Apple with the reduced case: a `LazyVStack` in a `ScrollView`, tall
    rows, a short last row and a 1 pt view after it, accessibility on, scrolled 140-600 pt
    above the end, then a layout.
- [ ] **MCP services at launch:** the new-session MCPs menu signs in to an OAuth, GitHub or
  Databricks service through the server's web settings (Sign In on the Web), then reads the
  services again when the app comes back. The web signs in within a popup, but
  `/v1/connections/{provider}/connect` needs the browser's cookie session, so an in-app sign-in
  needs a server route that takes the app's token.
- [ ] **`/rewind` attachments:** a rewound prompt's files come back through the preview reader,
  so only the types it previews (images, PDF, text, JSON, CSV) return to the composer; the
  others are named in the warning to attach again.
- [ ] **Project boards** (the web's `project_kanban` home), parts not ported yet:
  - `/projects/<name>` links don't open a board; the link router has no project route.
  - The header's project icon isn't a picker of its own; Rename project sets it.
  - Other users' automation runs shared with the viewer don't join the default automation
    project's board: list rows carry no labels, so the core can't tell a shared run.
  - Left and Right on a selected project row don't collapse and expand its folder; its button
    does.
- [x] **Parquet previews:** v1 pages support both legacy `BIT_PACKED` and RLE definition and
  repetition levels. File tests cover Brotli, LZ4_RAW and Hadoop-framed LZ4. Encoding ID 1
  retains the unsupported-encoding message. Apache's Format IDL records that `GROUP_VAR_INT`
  was never used and omits it from the enum.
- [ ] **Browser Annotate and Draw, left** (web `63915cd179`; the Mac, iPhone and iPad tools
  are done, below):
  - Not ported from the outbox: matching a native terminal session's delivery receipts
    (pending ids) to a failed request, and a request that stalled and then arrived late is
    not marked sent (the outbox stops its send at the give-up). A window that closes leaves its
    unsent requests on disk for the next launch or sign-in; the web's other tabs adopt them at
    once.
  - Draw follows the page's own scrolling by reading where it sits four times a second, so a
    mark lags a page that scrolls itself by up to that long (zoom and the layer's own
    scrolling are read at once). On iPhone and iPad two fingers scroll the page but don't pinch
    it; pinching and the page's momentum after a fling aren't passed on.
  - The touch layer's tests (`DesignToolsTouchTests`) and the iPhone and iPad renders
    (`DesignToolsTouchRenderTests`) don't run yet: the `OmnigentBrowser` test target doesn't
    build for iOS (Mac-only files such as `FaviconTests`, `SystemTabFailureTests` and the
    Chromium tests' `OWLProtocol` imports, and `SystemSideEffects`, which is Mac-only). The
    library builds for the iOS Simulator; no iOS flow drives the tools.
  - The wheel over Annotate's layer is forwarded to the page so it scrolls; whether WebKit's
    and Chromium's own tracking areas still report the pointer's hover to the page under the
    layer was not checked (clicks and keys stop at the layer).
- [ ] **Floating New Agent panel (Mac, `floating_composer`):**
  - Only package tests and a render of its composer (`sweep-g-floating-panel`) cover it; no Mac
    flow drives the panel, the Carbon hot key or a launch behind it.
  - The web panel is a fixed-size window its composer fills; the native panel's height follows
    the composer (three lines at least), so it never shows the web's empty space below.
  - The web's "Show Omnigent from anywhere" row has no native counterpart, and the panel's row
    isn't in the Settings search (it shows only while a server turns the panel on).

## Product decisions

- [ ] Mac app name, given the existing Electron `Omnigent.app`.
- [ ] Sparkle EdDSA signing key.
- [ ] Ankit's co-author credit on the NativeLab import.
- [ ] Reusing the iOS bundle ID requires a version above 0.3.2.

