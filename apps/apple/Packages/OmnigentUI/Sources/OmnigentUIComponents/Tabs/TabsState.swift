public import CoreGraphics
public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Agent browser control state shown as a badge on the tab.
nonisolated public enum TabAgentControl: Hashable, Sendable {
  /// Agent acted on the page recently.
  case active
  /// Agent holds the page without recent activity.
  case idle
  /// Agent requested human input on this page.
  case needsYou
  /// User took control of the page.
  case user

  /// Accessibility and tooltip label for this control state.
  public var label: String {
    switch self {
    case .active, .idle: "Agent is controlling this tab"
    case .user: "You're in control"
    case .needsYou: "Agent needs you in this tab"
    }
  }

  var badgeSymbol: String {
    switch self {
    case .needsYou: "hand.raised.fill"
    case .user: "person.fill"
    case .active, .idle: "cursorarrow.rays"
    }
  }
}

/// State for a single tab in the strip.
nonisolated public struct TabItemState: Identifiable, Hashable, Sendable {
  /// Stable tab identifier.
  public var id: String
  /// Kind of content displayed in the tab.
  public var kind: TabKind
  /// Tab title.
  public var title: String
  /// Optional secondary context shown in the overview.
  public var subtitle: String?
  /// Current activity or attention status.
  public var status: TabStatus
  /// Whether the tab is pinned to the leading icon rail.
  public var isPinned: Bool
  /// Whether the tab is playing audio.
  public var isPlayingAudio: Bool
  /// Whether the tab content is read-only.
  public var isReadOnly: Bool
  /// Whether Duplicate Tab is offered.
  public var canDuplicate: Bool
  /// Link copied by Copy Link, if available.
  public var link: URL?
  /// Optional PNG favicon shown instead of the kind symbol.
  public var favicon: Data?
  /// Optional browser profile color dot.
  public var profileColor: NativeColor?
  /// Optional status detail line shown in tooltips.
  public var statusDetail: String?
  /// Whether the tab can be closed, torn off, or replaced.
  public var isClosable = true
  /// Identifier shared by tabs belonging to the same session group.
  public var groupID: String?
  /// Whether this tab leads its session group.
  public var leadsGroup = false
  /// Pane showing this tab in a classic split.
  public var pane: TabPane?
  /// Numbered pane showing this tab in a tiled layout.
  public var paneNumber: Int?
  /// Whether Rename Session is offered in the tab menu.
  public var canRenameSession = false
  /// Whether the tab can move to a new window.
  public var canMoveToNewWindow = true
  /// Chat or Terminal view mode for tabs that host a mode switch.
  public var viewMode: SessionViewMode?
  /// Agent control badge for browser tabs.
  public var agentControl: TabAgentControl?

  /// Creates a tab item state.
  public init(
    id: String, kind: TabKind, title: String, subtitle: String? = nil, status: TabStatus = .none,
    isPinned: Bool = false, isPlayingAudio: Bool = false, isReadOnly: Bool = false,
    canDuplicate: Bool = true, link: URL? = nil
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.subtitle = subtitle
    self.status = status
    self.isPinned = isPinned
    self.isPlayingAudio = isPlayingAudio
    self.isReadOnly = isReadOnly
    self.canDuplicate = canDuplicate
    self.link = link
  }

  /// Title, falling back to the tab kind label when empty.
  public var displayTitle: String { title.isEmpty ? kind.label : title }
}

extension NativeViewContext {
  /// Whether the tab strip sits in the window titlebar.
  public var tabsInTitlebar: Bool {
    get { self[TabsInTitlebarOption.self] }
    set { self[TabsInTitlebarOption.self] = newValue }
  }
  private enum TabsInTitlebarOption: NativeContextKey { static let defaultValue = false }

  /// Whether this view belongs to the active pane of a split window.
  public var isActiveTabPane: Bool {
    get { self[IsActiveTabPaneOption.self] }
    set { self[IsActiveTabPaneOption.self] = newValue }
  }
  private enum IsActiveTabPaneOption: NativeContextKey { static let defaultValue = true }

  /// Whether this tab offers the session terminal view switch.
  public var offersTerminalView: Bool {
    get { self[OffersTerminalViewOption.self] }
    set { self[OffersTerminalViewOption.self] = newValue }
  }
  private enum OffersTerminalViewOption: NativeContextKey { static let defaultValue = true }

  /// Reader for live tab status tooltip details.
  public var tabStatusDetails: TabStatusDetails? {
    get { self[TabStatusDetailsOption.self] }
    set { self[TabStatusDetailsOption.self] = newValue }
  }
  private enum TabStatusDetailsOption: NativeContextKey {
    static let defaultValue: TabStatusDetails? = nil
  }
}

/// Complete tab strip and split layout state for a window.
nonisolated public struct TabsState: Hashable, Sendable {
  /// All open tabs in strip order, pinned first.
  public var tabs: [TabItemState]
  /// Selected tab identifier.
  public var selectedID: String?
  /// Recently closed tabs, most recent first.
  public var recentlyClosed: [TabItemState]
  /// Persistence or restore error shown in the strip.
  public var issue: String?
  /// Active classic two-pane split state, if any.
  public var split: TabSplitState?
  /// Current workspace tiled pane layout, if any.
  public var paneLayout: PaneLayout<String>?

  /// Creates the window's tab state.
  public init(
    tabs: [TabItemState] = [], selectedID: String? = nil, recentlyClosed: [TabItemState] = [],
    issue: String? = nil, split: TabSplitState? = nil, paneLayout: PaneLayout<String>? = nil
  ) {
    self.tabs = tabs
    self.selectedID = selectedID
    self.recentlyClosed = recentlyClosed
    self.issue = issue
    self.split = split
    self.paneLayout = paneLayout
  }

  /// Pinned tabs in strip order.
  public var pinned: [TabItemState] { tabs.filter(\.isPinned) }
  /// Unpinned tabs in strip order.
  public var unpinned: [TabItemState] { tabs.filter { !$0.isPinned } }
  /// Currently selected tab.
  public var selected: TabItemState? { tabs.first { $0.id == selectedID } }
  /// Identifiers of tabs with busy status.
  public var busyIDs: Set<String> { Set(tabs.filter(\.status.isBusy).map(\.id)) }

  /// Tabs belonging to `pane`, or all tabs when unsplit.
  public func tabs(in pane: TabPane) -> [TabItemState] {
    split == nil ? tabs : tabs.filter { ($0.pane ?? .leading) == pane }
  }

  var numberedPanes: [TabItemState] {
    guard split == nil, case .split = paneLayout else { return [] }
    return tabs.filter { $0.paneNumber != nil }.sorted {
      ($0.paneNumber ?? 0) < ($1.paneNumber ?? 0)
    }
  }
}

/// One pane in a two-pane split window.
nonisolated public enum TabPane: String, Hashable, Sendable, Codable, CaseIterable {
  /// Left pane.
  case leading
  /// Right pane.
  case trailing

  /// The opposite pane.
  public var other: Self { self == .leading ? .trailing : .leading }
  /// Human-readable side label.
  public var label: String { self == .leading ? "Left" : "Right" }
}

/// Two-pane split state including active tabs, focused pane, and split ratio.
nonisolated public struct TabSplitState: Hashable, Sendable {
  /// Minimum width in points for each pane.
  public static let minimumPaneWidth: CGFloat = 320
  /// Allowed split ratio range.
  public static let fractionRange: ClosedRange<Double> = 0.2...0.8

  /// Leading pane tab identifier.
  public var leadingID: String?
  /// Trailing pane tab identifier.
  public var trailingID: String?
  /// Focused pane receiving keyboard commands.
  public var focused: TabPane
  /// Leading pane width fraction.
  public var fraction: Double

  /// Creates a two-pane split state.
  public init(
    leadingID: String?, trailingID: String?, focused: TabPane = .leading, fraction: Double = 0.5
  ) {
    self.leadingID = leadingID
    self.trailingID = trailingID
    self.focused = focused
    self.fraction = Self.clamp(fraction)
  }

  /// Active tab ID in `pane`.
  public func activeID(_ pane: TabPane) -> String? { pane == .leading ? leadingID : trailingID }

  /// Clamps `fraction` into ``fractionRange``, defaulting non-finite values to `0.5`.
  public static func clamp(_ fraction: Double) -> Double {
    fraction.isFinite ? min(fractionRange.upperBound, max(fractionRange.lowerBound, fraction)) : 0.5
  }

  /// Whether `width` fits both panes at ``minimumPaneWidth``.
  public static func fits(width: CGFloat) -> Bool {
    width >= minimumPaneWidth * 2 + TabSplitMetrics.divider
  }
}

nonisolated enum TabSplitMetrics {
  static let divider: CGFloat = 1
  static let handle: CGFloat = TabPlatform.tabDividerHandleWidth
}

/// Tab strip, overview, and pane management callbacks.
public struct TabActions {
  /// Selects a tab by ID.
  public var select: @MainActor (String) -> Void
  /// Closes a tab by ID.
  public var close: @MainActor (String) -> Void
  /// Opens a new tab.
  public var newTab: @MainActor () -> Void
  /// Moves a tab to an index in the strip.
  public var move: @MainActor (String, Int) -> Void
  /// Pins or unpins a tab.
  public var setPinned: @MainActor (String, Bool) -> Void
  /// Duplicates a tab.
  public var duplicate: @MainActor (String) -> Void
  /// Closes all other unpinned tabs.
  public var closeOthers: @MainActor (String) -> Void
  /// Closes all unpinned, closable tabs in the current session.
  public var closeAll: (@MainActor () -> Void)?
  /// Whether bulk close has at least one target excluding the given tab.
  public var canCloseGroup: @MainActor (String?) -> Bool = { _ in true }
  /// Closes unpinned tabs to the right of the given tab.
  public var closeToRight: @MainActor (String) -> Void
  /// Reopens the most recently closed tab.
  public var reopenClosed: (@MainActor () -> Void)?
  /// Reopens a specific recently closed tab by ID.
  public var reopenTab: (@MainActor (String) -> Void)?
  /// Moves a tab into a new window.
  public var moveToNewWindow: (@MainActor (String) -> Void)?
  /// Shows a tab in a classic split pane.
  public var showInPane: (@MainActor (String, TabPane) -> Void)?
  /// Toggles classic split view visibility.
  public var toggleSplit: (@MainActor () -> Void)?
  /// Splits a tab along the given axis.
  public var splitPane: (@MainActor (String, TerminalSplitAxis) -> Void)?
  /// Places a tab beside an existing pane edge.
  public var movePane: (@MainActor (String, String, TabPaneEdge) -> Void)?
  /// Shows an open tab in a pane, swapping if already visible.
  public var showTabInPane: (@MainActor (String, String) -> Void)?
  /// Hides a pane while keeping its tab open.
  public var hidePane: (@MainActor (String) -> Void)?
  /// Applies a rearranged pane layout.
  public var arrangePanes: (@MainActor (PaneLayout<String>, String) -> Void)?
  /// Resizes a pane divider at a tree path.
  public var resizePane: (@MainActor ([Int], Double) -> Void)?
  /// Currently keyboard-focused tab ID.
  public var focusedTabID: String?
  /// Focuses a classic split pane.
  public var focusPane: (@MainActor (TabPane) -> Void)?
  /// Sets the classic split ratio.
  public var setSplitFraction: (@MainActor (Double) -> Void)?
  /// Supplies new-tab launcher options for the + button menu.
  public var newTabMenu: (@MainActor () -> NewTabOptions)?
  /// Renames the session for a chat tab.
  public var renameSession: (@MainActor (String) -> Void)?
  /// Switches a chat tab between transcript and terminal mode.
  public var setViewMode: (@MainActor (String, SessionViewMode) -> Void)?

  /// Creates tab interaction handlers.
  public init(
    select: @escaping @MainActor (String) -> Void = { _ in },
    close: @escaping @MainActor (String) -> Void = { _ in },
    newTab: @escaping @MainActor () -> Void = {},
    move: @escaping @MainActor (String, Int) -> Void = { _, _ in },
    setPinned: @escaping @MainActor (String, Bool) -> Void = { _, _ in },
    duplicate: @escaping @MainActor (String) -> Void = { _ in },
    closeOthers: @escaping @MainActor (String) -> Void = { _ in },
    closeToRight: @escaping @MainActor (String) -> Void = { _ in },
    reopenClosed: (@MainActor () -> Void)? = nil,
    moveToNewWindow: (@MainActor (String) -> Void)? = nil
  ) {
    self.select = select
    self.close = close
    self.newTab = newTab
    self.move = move
    self.setPinned = setPinned
    self.duplicate = duplicate
    self.closeOthers = closeOthers
    self.closeToRight = closeToRight
    self.reopenClosed = reopenClosed
    self.moveToNewWindow = moveToNewWindow
  }

  func newTabEntries(store: UserDefaults, locale: Locale) -> (() -> [TabMenuEntry])? {
    guard let options = newTabMenu?(), options.actions.offersLaunchers(in: options.state) else {
      return nil
    }
    return {
      options.menuEntries(preferred: PreferredTerminal.stored(in: store), locale: locale) {
        store.set($0, forKey: PreferredTerminal.key)
      }
    }
  }
}

/// Content kind displayed by a tab.
nonisolated public enum TabKind: String, Hashable, Sendable, CaseIterable {
  case newTab, chat, terminal, agentTerminal, sideChat, browser, agentBrowser, remoteBrowser
  case pullRequest, newSession, inbox, canvas, automations, workflows, usage, extensionPage, grid,
    project

  /// SF Symbol name for this tab kind.
  public var systemImage: String {
    switch self {
    case .newTab: "plus.square.on.square"
    case .chat: "bubble.left.and.text.bubble.right"
    case .terminal: "terminal"
    case .agentTerminal: "sparkles.rectangle.stack"
    case .sideChat: "bubble.left.and.bubble.right"
    case .browser: "globe"
    case .agentBrowser: "globe.badge.chevron.backward"
    case .remoteBrowser: "network"
    case .pullRequest: "arrow.triangle.pull"
    case .newSession: "square.and.pencil"
    case .inbox: "tray"
    case .canvas: "square.grid.2x2"
    case .automations: "clock"
    case .workflows: "flowchart"
    case .usage: "creditcard"
    case .extensionPage: "puzzlepiece.extension"
    case .grid: "square.grid.2x2"
    case .project: "rectangle.split.3x1"
    }
  }

  /// Display noun for accessibility and overview rows.
  public var label: String {
    switch self {
    case .newTab: "New tab"
    case .chat: "Chat"
    case .terminal: "Terminal"
    case .agentTerminal: "Agent terminal"
    case .sideChat: "Side chat"
    case .browser: "Browser"
    case .agentBrowser: "Agent browser"
    case .remoteBrowser: "Remote browser"
    case .pullRequest: "Pull Requests"
    case .newSession: "New session"
    case .inbox: "Inbox"
    case .canvas: "Canvas"
    case .automations: "Automations"
    case .workflows: "Workflows"
    case .usage: "Usage"
    case .extensionPage: "Extension"
    case .grid: "Grid"
    case .project: "Project"
    }
  }
}

/// Priority-ordered status indicator shown on a tab.
nonisolated public enum TabStatus: Hashable, Sendable {
  case none, needsYou, failed, running, loading, terminalActivity, unread, exited

  /// Short label for tooltips and accessibility, or `nil` for ``none``.
  public var label: String? {
    switch self {
    case .none: nil
    case .needsYou: "Needs you"
    case .failed: "Failed"
    case .running: "Running"
    case .loading: "Loading"
    case .terminalActivity: "Active"
    case .unread: "Unread"
    case .exited: "Exited"
    }
  }

  /// Whether work is currently in progress.
  public var isBusy: Bool {
    switch self {
    case .running, .loading, .terminalActivity: true
    default: false
    }
  }

  @MainActor var pinnedDotColor: ThemeColor? {
    switch self {
    case .needsYou: Theme.attention
    case .unread: Theme.unread
    case .failed: Theme.failure
    case .running, .loading, .terminalActivity: Theme.running
    case .none, .exited: nil
    }
  }
}

/// Live status line reader for selected tab tooltips.
public struct TabStatusDetails: Equatable {
  private let owner: ObjectIdentifier
  private let read: @MainActor (String) -> String?

  /// Creates a status detail reader scoped to `owner`.
  public init(owner: AnyObject, read: @escaping @MainActor (String) -> String?) {
    self.owner = ObjectIdentifier(owner)
    self.read = read
  }

  /// Returns the live status line for `tabID`, or `nil` when none is available.
  @MainActor public func detail(of tabID: String) -> String? { read(tabID) }

  /// Equal when reading from the same owner.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner == rhs.owner }
}

/// Bounded in-memory cache of tab preview thumbnails for the iOS overview.
@MainActor
public final class TabThumbnails {
  /// Shared thumbnail cache across windows.
  public static let shared = TabThumbnails()
  let capacity: Int
  let longestSide: CGFloat
  private var images: [String: CGImage] = [:]
  private var order: [String] = []

  /// Creates an empty bounded thumbnail store.
  public init(capacity: Int = 10, longestSide: CGFloat = 1_000) {
    self.capacity = max(1, capacity)
    self.longestSide = longestSide
  }

  /// Returns the cached picture for `tabID`, if present.
  public func image(for tabID: String) -> CGImage? { images[tabID] }

  /// Caches `image` for `tabID`, evicting the oldest entry past ``capacity``.
  public func store(_ image: CGImage, for tabID: String) {
    images[tabID] = image
    order.removeAll { $0 == tabID }
    order.append(tabID)
    while order.count > capacity { images[order.removeFirst()] = nil }
  }

  /// Removes a closed tab's cached picture.
  public func remove(_ tabID: String) {
    images[tabID] = nil
    order.removeAll { $0 == tabID }
  }

  func remove(namespace: String) {
    for id in order where id.hasPrefix(namespace) { remove(id) }
  }

  /// Returns the drawing scale keeping `size`'s longest side within ``longestSide`` and `screenScale`.
  public func scale(for size: CGSize, screenScale: CGFloat) -> CGFloat {
    let side = max(size.width, size.height)
    return side > 0 ? min(screenScale, longestSide / side) : 1
  }
}

/// Preferred shell terminal selection persisted in `UserDefaults`.
nonisolated public enum PreferredTerminal {
  /// UserDefaults key matching the web client.
  public static let key = "omnigent:preferred-shell"

  /// Resolves `preferred` if listed in `declared`, else the first declared terminal.
  public static func resolve(_ declared: [String], preferred: String?) -> String? {
    if let preferred, declared.contains(preferred) { return preferred }
    return declared.first
  }

  /// Returns the remembered preferred terminal name, if any.
  public static func stored(in defaults: UserDefaults = .standard) -> String? {
    defaults.string(forKey: key)
  }
}

enum TabCloseButton {
  static let help = "Close tab (Command-W)"
  static func label(_ title: String) -> String { "Close \(title)" }
  static func identifier(_ id: String) -> String { "tab-close-\(id)" }
}

struct TabFaceMarks: Equatable {
  let audio: Bool
  let status: TabStatus
  let close: Bool

  init(tab: TabItemState, selected: Bool, hovered: Bool) {
    close = !tab.isPinned && tab.isClosable && (selected || hovered)
    status = !tab.isPinned && (selected || !close) ? tab.status : .none
    audio = !tab.isPinned && tab.isPlayingAudio && (selected || (!close && status == .none))
  }
}

enum TabViewModeSwitch {
  static let side = TabPlatform.tabModeSwitchSide
  static let label = "Chat or Terminal"
  static let groupIdentifier = "session-view-mode"
  static let shown = "Shown"
  static let radius = Theme.Radius.small - 2
  static func identifier(_ side: SessionViewMode) -> String { "tab-view-mode-\(side.rawValue)" }
  static func help(_ side: SessionViewMode) -> String {
    "Show the session's \(side.title.lowercased()) (Option-Command-\\)"
  }
}
