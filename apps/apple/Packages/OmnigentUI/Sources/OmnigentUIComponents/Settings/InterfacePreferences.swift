public import Foundation

/// Device preferences for links, sub-agents, the new-session picker and the right panel, under
/// the web's keys. Settings writes them; the consumers read them with `@AppStorage` or
/// ``read(_:)``.
nonisolated public enum InterfacePreferences {
  /// `omnigent:open-links-in-app`: web links from chat open in an in-app browser tab.
  public static let openLinksInAppKey = "omnigent:open-links-in-app"
  /// `omnigent:open-subagents-in-panel` (the web's key): a sub-agent opens in a new window.
  public static let openSubagentsInPanelKey = "omnigent:open-subagents-in-panel"
  /// `omnigent:hide-unconfigured-harnesses`: the new-session picker hides harnesses that are
  /// not set up on the selected host.
  public static let hideUnconfiguredHarnessesKey = "omnigent:hide-unconfigured-harnesses"
  /// `omnigent:default-workspace-panel`: whether a chat opens with the right panel shown.
  public static let workspacePanelKey = "omnigent:default-workspace-panel"
  /// Enables recursive tiling for workspace tabs on this device.
  public static let tabTilingKey = "omnigent:tab-tiling"
  /// Whether opening the workspace panel grows its Mac window.
  public static let widenWindowForInspectorKey = "widen_window_for_right_sidebar"
  /// `omnigent:default-workspace-tab`: the right panel's first tab.
  public static let defaultWorkspaceTabKey = "omnigent:default-workspace-tab"
  /// `omnigent:harness-icon`: how a session row and the new-session agent menu draw the harness's
  /// mark (``HarnessIconStyle``).
  public static let harnessIconKey = "omnigent:harness-icon"
  /// `omnigent:project-kanban-board` (the web's key): a project opens its board, where the server
  /// offers one. On unless turned off.
  public static let projectBoardKey = "omnigent:project-kanban-board"
  /// `omnigent:session-row-quick-actions` (the web's key): hovering a session row shows its Pin
  /// and Archive buttons beside More. On unless turned off.
  public static let sessionRowQuickActionsKey = "omnigent:session-row-quick-actions"

  /// A Boolean preference; unset reads as `false`, as on the web.
  /// - Parameters:
  ///   - key: The key.
  ///   - defaults: The store.
  /// - Returns: The value.
  public static func read(_ key: String, defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: key)
  }
}

/// Whether a chat opens with the right panel shown (`open`) or hidden (`collapsed`, the web's
/// default).
nonisolated public enum WorkspacePanelDefault: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Shown.
  case open
  /// Hidden.
  case collapsed

  /// The value itself.
  public var id: Self { self }

  /// The label.
  public var title: String {
    switch self {
    case .open: "Open"
    case .collapsed: "Collapsed"
    }
  }

  /// The stored value, or the default for a missing or unknown one.
  /// - Parameter defaults: The store.
  /// - Returns: The value.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: InterfacePreferences.workspacePanelKey).flatMap(Self.init) ?? .collapsed
  }

  /// Whether a chat that has not shown or hidden the panel itself shows it. Where the panel is a
  /// sheet (compact width) it would cover the chat and its composer, so it stays closed there.
  /// - Parameter isSheet: The panel shows as a sheet rather than a column.
  /// - Returns: Whether the panel shows.
  public func showsPanel(isSheet: Bool) -> Bool {
    self == .open && !isSheet
  }
}

/// The right panel's first tab, under the web's values (`files`, `changes`, `github`,
/// `subagents`).
nonisolated public enum DefaultWorkspaceTab: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// Files.
  case files
  /// Changes.
  case changes
  /// Pull requests.
  case github
  /// Agents.
  case subagents

  /// The value itself.
  public var id: Self { self }

  /// The inspector tab it opens.
  public var inspectorTab: InspectorTab {
    switch self {
    case .files: .files
    case .changes: .changes
    case .github: .pullRequests
    case .subagents: .agents
    }
  }

  /// The label.
  public var title: String { inspectorTab.title }

  /// The stored value, or Files for a missing or unknown one.
  /// - Parameter defaults: The store.
  /// - Returns: The value.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: InterfacePreferences.defaultWorkspaceTabKey).flatMap(Self.init)
      ?? .files
  }
}

/// Which view a terminal-backed chat opens in (`omnigent:default-transcript-view`): its chat, or
/// the agent's terminal. A view chosen in a window stays as its tab.
nonisolated public enum TranscriptViewDefault: String, Hashable, Sendable, CaseIterable,
  Identifiable
{
  /// The chat transcript (the web's default).
  case chat
  /// The agent's terminal.
  case terminal

  /// The `UserDefaults` key.
  public static let key = "omnigent:default-transcript-view"

  /// The value itself.
  public var id: Self { self }

  /// The label.
  public var title: String {
    switch self {
    case .chat: "Chat"
    case .terminal: "Terminal"
    }
  }

  /// The stored value, or Chat for a missing or unknown one.
  /// - Parameter defaults: The store.
  /// - Returns: The value.
  public static func stored(in defaults: UserDefaults = .standard) -> Self {
    defaults.string(forKey: key).flatMap(Self.init) ?? .chat
  }
}
