/// The palette's actions, the web's first and with its labels, then the native ones, with their
/// current-session availability.
enum PaletteCatalog {
  static func entries(state: PaletteViewState, commands: SessionCommandActions) -> [PaletteEntry] {
    var entries = [
      PaletteEntry(
        id: "new", title: "New chat", detail: state.scope, symbol: "square.and.pencil",
        shortcut: AppShortcuts.text(AppShortcuts.newSession),
        keywords: ["new session", "compose", "start"], target: .newSession),
      PaletteEntry(
        id: "inbox", title: "Go to Inbox", detail: state.scope, symbol: "tray",
        keywords: ["notifications", "comments", "needs you"], target: .inbox),
      PaletteEntry(
        id: "settings", title: "Go to Settings", detail: "Preferences and servers",
        symbol: "gearshape", shortcut: AppShortcuts.text(AppShortcuts.settings),
        keywords: ["preferences", "configuration", "account"], target: .settings),
      PaletteEntry(
        id: "sidebar", title: "Toggle conversations sidebar", detail: "Window",
        symbol: "sidebar.left", shortcut: AppShortcuts.text(AppShortcuts.toggleSidebarAlias),
        keywords: ["sessions list", "left panel"], target: .toggleSidebar),
      PaletteEntry(
        id: "inspector", title: "Toggle workspace sidebar", detail: "Current session",
        symbol: "sidebar.right", shortcut: AppShortcuts.text(AppShortcuts.toggleInspector),
        isEnabled: commands.toggleInspector != nil,
        keywords: ["right panel", "files", "changes"], target: .toggleInspector),
      PaletteEntry(
        id: "find", title: "Find a session by name", detail: state.scope,
        symbol: "magnifyingglass", shortcut: AppShortcuts.text(AppShortcuts.findSession),
        target: .findSession),
      PaletteEntry(
        id: "next", title: "Go to next session that needs you", detail: state.scope,
        symbol: "hand.raised", isEnabled: state.hasNextRequest,
        keywords: ["request", "approval"], target: .nextRequest),
      PaletteEntry(
        id: "changes", title: "Open Changes", detail: "Current session",
        symbol: "doc.text.magnifyingglass", isEnabled: commands.openChanges != nil,
        keywords: ["diff"], target: .changes),
      PaletteEntry(
        id: "composer", title: "Focus chat input", detail: "Current session",
        symbol: "text.cursor", shortcut: AppShortcuts.text(AppShortcuts.focusComposer),
        isEnabled: commands.focusComposer != nil, keywords: ["composer"], target: .composer),
      PaletteEntry(
        id: "terminal", title: "Toggle Chat / Terminal view", detail: "Current session",
        symbol: "apple.terminal", shortcut: AppShortcuts.text(AppShortcuts.toggleViewMode),
        isEnabled: commands.toggleViewMode != nil, target: .toggleTerminal),
      searchSettings,
      PaletteEntry(
        id: "server", title: "Switch server", detail: "Configured servers", symbol: "server.rack",
        target: .switchServer),
    ]
    // The pages the server offers, after Go to Inbox as in the sidebar.
    let inbox = (entries.firstIndex { $0.id == "inbox" } ?? entries.count - 1) + 1
    entries.insert(contentsOf: pages(state), at: inbox)
    return entries + quickPickEntries(state, commands) + state.sidebarViewCommands
  }

  private static func quickPickEntries(
    _ state: PaletteViewState, _ commands: SessionCommandActions
  ) -> [PaletteEntry] {
    guard state.quickPickAvailable else { return [] }
    let feature = featureCommand(enabled: state.usesFuzzySearch)
    return state.usesFuzzySearch
      ? [feature] + FocusedPaletteCommand.entries(for: commands) : [feature]
  }

  private static func featureCommand(enabled: Bool) -> PaletteEntry {
    PaletteEntry(
      id: enabled ? "feature-flags" : "enable-quick-pick",
      title: enabled ? "Override UI feature flag…" : "Use QuickPick command palette",
      detail: "This device", symbol: "flag",
      keywords: ["flags", "features", "overrides", "palette"],
      target: enabled ? .featureOverrides : .enableQuickPick)
  }

  /// Search settings…, as the web's ⌘K offers it.
  private static let searchSettings = PaletteEntry(
    id: "search-settings", title: "Search settings\u{2026}",
    detail: "Settings and keyboard shortcuts", symbol: "magnifyingglass",
    keywords: ["preferences", "find a setting", "shortcut"], target: .searchSettings)

  /// Automations, Workflows and Usage, when the server offers them.
  private static func pages(_ state: PaletteViewState) -> [PaletteEntry] {
    var pages: [PaletteEntry] = []
    if state.showsAutomations {
      pages.append(
        PaletteEntry(
          id: "automations", title: "Go to Automations", detail: state.scope, symbol: "clock",
          keywords: ["scheduled", "recurring", "cron"], target: .automations))
    }
    if state.showsPullRequests {
      pages.append(
        PaletteEntry(
          id: "all-pull-requests", title: "Show all pull requests",
          detail: "This session", symbol: TabKind.pullRequest.systemImage, target: .pullRequests))
    }
    pages.append(contentsOf: state.pullRequestCommands)
    if state.canFinishReview {
      pages.append(
        PaletteEntry(
          id: "finish-review", title: "Finish Review…",
          detail: "Selected pull request", symbol: "checkmark.bubble", target: .finishReview))
    }
    if state.canDiscardReview {
      pages.append(
        PaletteEntry(
          id: "discard-review", title: "Discard Pending Review…",
          detail: "Selected pull request", symbol: "trash", target: .discardReview))
    }
    if state.showsWorkflows {
      pages.append(
        PaletteEntry(
          id: "workflows", title: "Go to Workflows", detail: state.scope, symbol: "flowchart",
          keywords: ["plan", "steps", "routine"], target: .workflows))
    }
    if state.showsUsage {
      pages.append(
        PaletteEntry(
          id: "usage", title: "Go to Usage", detail: state.scope, symbol: "creditcard",
          target: .usage))
    }
    return pages
  }
}
