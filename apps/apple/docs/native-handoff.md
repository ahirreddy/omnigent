# Native Apple client handoff

Start in the `apple-native-scaffold` worktree. Read the [repository rules](../../../AGENTS.md),
[Apple rules](../AGENTS.md) and [build guide](../README.md). Some early documents describe a
SwiftUI shell. The current app entry points use AppKit on macOS and UIKit on iPhone and iPad.
The Electron app and the web-based iOS shell live separately under `web/`.

## Where to find the work list

- On the handoff Mac, open `HANDOFF-neon.md` at the worktree root for the machine state and
  `todo.md` for the working list. Start with **Active work and remaining verification**,
  **Open**, **Needs you** and **Done, waiting for your check**. The dated entries are history.
  Those files and `HANDOFF-local.md` stay local.
- [Native follow-ups](follow-ups.md) is the tracked backlog. It separates app work, browser
  work, server dependencies, product decisions and completed items.
- The [feature map](../../../feature-map/README.md) and the sources in `web/` document
  upstream behavior. Check the current implementation before relying on an old status note.

## How a conversation reaches the screen

1. **Window and account.** [OmnigentMacApp](../Apps/Omnigent-macOS/Sources/OmnigentMacApp.swift)
   starts `NSApplication` and its delegate. On mobile,
   [PhoneSceneDelegate](../Apps/Omnigent-iOS/Sources/OmnigentApp.swift) creates an
   `IOSRootView` per window. `OmnigentAppUI` connects the active server, navigation and
   tabs in `Screens/ServerRootView.swift`. Each window has its own selection and routing.
2. **Protocol and state.** In [client-core/crates](../../../client-core/crates),
   `omnigent-protocol` defines the wire types. `omnigent-core` owns reconciliation, transcript
   reduction, reconnect policy, auth flow and send/decision state. Both crates are independent
   of OS I/O and build for Wasm. `omnigent-ffi` exposes the core through UniFFI.
3. **OS services.** [OmnigentServices](../Packages/OmnigentServices) supplies URLSession
   HTTP, event streams, WebSockets, authentication, secure storage and timers. A paired
   phone uses the signed-in Mac for workspace access. Follow `PhoneRelayRoutes`,
   `PairedWorkspace` and `NearbyMacDiscovery` on the client, then `MacPhoneRelay` and
   `MacWorkspaceExchange` on the Mac. Route selection happens before sending a request.
   An admitted request must never be replayed on a fallback route.
4. **Swift state.** In [OmnigentStores](../Packages/OmnigentStores), `CoreEventRelay` batches
   core events in order for the main actor. `ConnectionStore` owns connection and session
   state. `ConversationStore` and `ComposerStore` expose the transcript, pending decisions,
   drafts and queue through Observation.
5. **Presentation and actions.** [OmnigentAppUI](../Packages/OmnigentAppUI) adapters map
   stores to view state and actions. Trace `Adapters/ConversationAdapter.swift` into
   `Transcript/ConversationScreen.swift` in [OmnigentUIComponents](../Packages/OmnigentUI/Sources/OmnigentUIComponents).
   For a send, follow the composer action back through `ComposerAdapter` and
   `ComposerStore+Queue.swift`. The core events then update the same native views.

## Source map

Package names below refer to [apps/apple/Packages](../Packages). The shared component paths
are relative to `OmnigentUI/Sources/OmnigentUIComponents`.

| Area | Entry points and behavior |
| --- | --- |
| Native views | `OmnigentPlatform` supplies `NativeViewContext`, `NativeValue`, `NativeLayoutView` and `NativeObservation`. Shared state and actions feed platform controls. |
| Sessions, projects and tabs | `SessionList/`, `ProjectBoard/`, `Tabs/`, `Adaptive/AppShell.swift` and `Adaptive/PhoneWorkspaceShell.swift`. In `OmnigentAppUI/Tabs/SessionTabsLifecycle.swift`, temporary absence suspends live pages. Confirmed archive or explicit removal can forget saved layout. |
| Chat | `Transcript/Table/` contains the Mac table and mobile collection views. See `Markdown/`, `Composer/` and `Decisions/` for text, queued messages and requests awaiting input. |
| Right sidebar | `Inspector/InspectorChrome.swift` keeps the conversation mounted. `InspectorColumnRelay.swift` connects the column to the shell. `Adaptive/SidebarSlide.swift` handles Mac transitions. `OmnigentWorkspaceUI` owns the file tree and its controls. |
| Terminal | `OmnigentTerminalStores` handles session I/O. `OmnigentTerminalUI` owns appearance, input and Ghostty surfaces. [fetch-ghostty.sh](../scripts/fetch-ghostty.sh) applies the ordered [patches](../scripts/ghostty-patches) to pinned source. Vendor output is generated. |
| Browsers | `OmnigentBrowser` owns local tabs and profiles. The Developer ID Mac build runs CEF in a separate [OWL web host](../Packages/OmnigentWebLayer/DESIGN.md). The App Store build uses WebKit. `OmnigentRemoteBrowser` handles streamed frames and input for a [remote browser](remote-browser-design.md). The [agent-side host](../../../browser-host) is separate from the Mac web host. |

## Testing and builds

On the handoff machine, **run tests in the Tart VMs**. The Mac is used for editing,
building and staging. The queue tools live outside this checkout. From the repo root,
preview a focused run without starting a VM or submitting a job.

```sh
TREE="$(git rev-parse --show-toplevel)"
Q="$HOME/src/omnigent-vm/vmq"
tart list --source local
"$Q" status
"$Q" quick --tree "$TREE" --only laptop --packages OmnigentUI \
  --filter 'InspectorPresentationTests|InspectorColumnRelayTests' --dry-run
```

1. Check worker readiness and any owner pause in the local handoff. Each submission snapshots
   HEAD and uncommitted work, including untracked files that Git would include. Review the
   snapshot scope before selecting workers. Always pass the intended worktree.
2. With available workers, remove `--dry-run`. `quick` waits for the result. By default it
   selects changed packages since HEAD. Use `--since HEAD~1` for the last commit or give the
   package and filter explicitly. A test filter can still require compilation of other targets.
3. Check the exit status, named tests and nonzero test count. Inspect `"$Q" log JOB_ID` for
   compilation failures, failed assertions and skipped tests. After editing, submit a new
   snapshot. Keep the job ID, revision, result and any unverified behavior with the work item.
4. Use the smallest relevant package check. Package tests live alongside each package under
   `Tests/`. App-hosted tests and native UI flows live under [Tests](../Tests). Run UI flows
   only when the behavior needs that boundary. Browser verification requires an explicit
   request for the current task.

Run `just apple-core` after FFI changes and `just apple-generate` after Tuist project changes.
Keep generated bindings, frameworks, workspaces and app bundles out of Git. For a requested
Mac release build, `just apple-install-local --release --stage-only` leaves the installed app
alone. Wait for an explicit swap request before replacing or relaunching it.
