public import CoreGraphics
public import Foundation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// An agent driving a browser tab, local or remote: the strip badges the tab.
nonisolated public enum TabAgentControl: Hashable, Sendable {
  /// The agent acted on the page in the last few seconds.
  case active
  /// The agent holds the page but has not acted recently.
  case idle
  /// The agent requested a human step on this page.
  case needsYou
  /// The user took over; the agent waits.
  case user

  /// What VoiceOver and the tooltip say.
  public var label: String {
    switch self {
    case .active, .idle: "Agent is controlling this tab"
    case .user: "You're in control"
    case .needsYou: "Agent needs you in this tab"
    }
  }
}

/// One tab in the strip.
nonisolated public struct TabItemState: Identifiable, Hashable, Sendable {
  /// Stable tab id.
  public var id: String
  /// What it shows.
  public var kind: TabKind
  /// The title (session title, terminal name, page title).
  public var title: String
  /// Context under the title in the overview, for example the owning session.
  public var subtitle: String?
  /// Its status.
  public var status: TabStatus
  /// Pinned tabs are icon-only, on the left.
  public var isPinned: Bool
  /// A page is playing audio.
  public var isPlayingAudio: Bool
  /// The content cannot be edited here (an agent's browser, a read-only terminal).
  public var isReadOnly: Bool
  /// Whether Duplicate is offered.
  public var canDuplicate: Bool
  /// What Copy Link copies; `nil` hides it.
  public var link: URL?
  /// A page's favicon (PNG), shown instead of the kind's icon.
  public var favicon: Data?
  /// A browser profile's color, shown as a dot on the icon.
  public var profileColor: NativeColor?
  /// The session's status line for the tooltip, for example `Waiting for you · 2 requests`
  /// (``SessionStatusLine``); `nil` uses the status's own label.
  public var statusDetail: String?
  /// Whether the tab can be closed, torn off or replaced. A session's primary chat cannot: it
  /// leaves only with its session.
  public var isClosable = true
  /// The tabs that belong together (a session's); the group's leader stays first among them.
  public var groupID: String?
  /// The tab leads its group (a session's primary chat).
  public var leadsGroup = false
  /// The pane showing the tab while the window is split; `nil` when it is not.
  public var pane: TabPane?
  /// The numbered pane displaying this tab in a split workspace.
  public var paneNumber: Int?
  /// A session's primary chat the viewer may rename: its menu offers Rename Session.
  public var canRenameSession = false
  /// Whether a window of its own can show the tab: Move Tab to New Window and dragging it off
  /// the strip are offered. A host sets `false` for a tab that only its window can show.
  public var canMoveToNewWindow = true
  /// Whether a session's primary chat shows its transcript or its agent's terminal, where the
  /// tab carries that switch; `nil` for every other tab and a session with no terminal view.
  public var viewMode: SessionViewMode?
  /// An agent driving the tab's page, local or remote.
  public var agentControl: TabAgentControl?

  /// Creates a tab.
  /// - Parameters:
  ///   - id: Tab id.
  ///   - kind: What it shows.
  ///   - title: Title.
  ///   - subtitle: Context line.
  ///   - status: Status.
  ///   - isPinned: Pinned.
  ///   - isPlayingAudio: Playing audio.
  ///   - isReadOnly: Read only.
  ///   - canDuplicate: Offers Duplicate.
  ///   - link: Copy Link target.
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

  /// The title, or the kind's noun when the title is empty.
  public var displayTitle: String { title.isEmpty ? kind.label : title }
}

extension NativeViewContext {
  /// The window's tab strip sits in the titlebar row (Mac, iPad at regular width), so a screen
  /// leaves its title, status and view-mode controls to the tab and keeps only a compact
  /// trailing cluster in the toolbar.
  public var tabsInTitlebar: Bool {
    get { self[TabsInTitlebarOption.self] }
    set { self[TabsInTitlebarOption.self] = newValue }
  }

  private enum TabsInTitlebarOption: NativeContextKey {
    static let defaultValue: Bool = false
  }
}

/// A window's tabs.
nonisolated public struct TabsState: Hashable, Sendable {
  /// Every tab, pinned first, in strip order.
  public var tabs: [TabItemState]
  /// The selected tab.
  public var selectedID: String?
  /// Recently closed tabs, most recent first, for Reopen Closed Tab and the overview.
  public var recentlyClosed: [TabItemState]
  /// Why the tabs could not be saved or restored, shown in the strip.
  public var issue: String?
  /// The two panes, when the window is split; ``selectedID`` is the focused pane's tab.
  public var split: TabSplitState?
  /// Current workspace panes, including the single pane before the first split.
  public var paneLayout: PaneLayout<String>?

  /// Creates the state.
  /// - Parameters:
  ///   - tabs: Tabs in order.
  ///   - selectedID: Selected tab.
  ///   - recentlyClosed: Closed tabs, most recent first.
  ///   - issue: A save or restore problem.
  ///   - split: The panes, when split.
  ///   - paneLayout: The visible panes in the arrangement preview.
  public init(
    tabs: [TabItemState] = [], selectedID: String? = nil,
    recentlyClosed: [TabItemState] = [], issue: String? = nil, split: TabSplitState? = nil,
    paneLayout: PaneLayout<String>? = nil
  ) {
    self.tabs = tabs
    self.selectedID = selectedID
    self.recentlyClosed = recentlyClosed
    self.issue = issue
    self.split = split
    self.paneLayout = paneLayout
  }

  /// Pinned tabs, in order.
  public var pinned: [TabItemState] { tabs.filter(\.isPinned) }
  /// Unpinned tabs, in order.
  public var unpinned: [TabItemState] { tabs.filter { !$0.isPinned } }
  /// The selected tab.
  public var selected: TabItemState? { tabs.first { $0.id == selectedID } }
  /// Tabs whose work is in progress (``TabStatus/isBusy``).
  public var busyIDs: Set<String> { Set(tabs.filter(\.status.isBusy).map(\.id)) }

  /// The tabs of one pane, in order; every tab when the window is not split.
  /// - Parameter pane: The pane.
  /// - Returns: Its tabs.
  public func tabs(in pane: TabPane) -> [TabItemState] {
    guard split != nil else { return tabs }
    return tabs.filter { ($0.pane ?? .leading) == pane }
  }
}

/// One of a split window's two panes.
nonisolated public enum TabPane: String, Hashable, Sendable, Codable, CaseIterable {
  /// The left pane (the window's only pane when it is not split).
  case leading
  /// The right pane.
  case trailing

  /// The other pane.
  public var other: Self { self == .leading ? .trailing : .leading }

  /// "Left" or "Right", for menus and accessibility.
  public var label: String { self == .leading ? "Left" : "Right" }
}

/// A split window: each pane's tab, which pane has focus, and the left pane's share of the width.
nonisolated public struct TabSplitState: Hashable, Sendable {
  /// The narrowest a pane may get; narrower windows show only the focused pane.
  public static let minimumPaneWidth: CGFloat = 320
  /// The left pane's share is kept within this range.
  public static let fractionRange: ClosedRange<Double> = 0.2...0.8

  /// The tab the left pane shows.
  public var leadingID: String?
  /// The tab the right pane shows.
  public var trailingID: String?
  /// The pane with keyboard focus; the menus act on its tab.
  public var focused: TabPane
  /// The left pane's share of the width.
  public var fraction: Double

  /// Creates the state.
  /// - Parameters:
  ///   - leadingID: The left pane's tab.
  ///   - trailingID: The right pane's tab.
  ///   - focused: The focused pane.
  ///   - fraction: The left pane's share.
  public init(
    leadingID: String?, trailingID: String?, focused: TabPane = .leading, fraction: Double = 0.5
  ) {
    self.leadingID = leadingID
    self.trailingID = trailingID
    self.focused = focused
    self.fraction = Self.clamp(fraction)
  }

  /// The tab a pane shows.
  /// - Parameter pane: The pane.
  /// - Returns: Its tab id.
  public func activeID(_ pane: TabPane) -> String? {
    pane == .leading ? leadingID : trailingID
  }

  /// A share kept within ``fractionRange``.
  /// - Parameter fraction: The requested share.
  /// - Returns: The share to use.
  public static func clamp(_ fraction: Double) -> Double {
    guard fraction.isFinite else { return 0.5 }
    return min(fractionRange.upperBound, max(fractionRange.lowerBound, fraction))
  }

  /// Whether `width` points fit both panes at their minimum.
  /// - Parameter width: The content width.
  /// - Returns: `true` when both panes fit.
  public static func fits(width: CGFloat) -> Bool {
    width >= minimumPaneWidth * 2 + TabSplitMetrics.divider
  }
}

/// Split view sizes.
nonisolated enum TabSplitMetrics {
  /// The divider's visible width.
  static let divider: CGFloat = 1
  /// The divider's draggable width: a 44 pt target on touch.
  #if os(macOS)
    static let handle: CGFloat = 9
  #else
    static let handle: CGFloat = 44
  #endif
}

extension NativeViewContext {
  /// The view is in the focused pane of a split window (or the only pane), so it publishes its
  /// menu commands. The other pane's views stay quiet.
  public var isActiveTabPane: Bool {
    get { self[IsActiveTabPaneOption.self] }
    set { self[IsActiveTabPaneOption.self] = newValue }
  }

  private enum IsActiveTabPaneOption: NativeContextKey {
    static let defaultValue: Bool = true
  }
  /// The tab offers its session's terminal view (the Chat/Terminal mode and Option-Command-\\):
  /// only a session's primary chat does.
  public var offersTerminalView: Bool {
    get { self[OffersTerminalViewOption.self] }
    set { self[OffersTerminalViewOption.self] = newValue }
  }

  private enum OffersTerminalViewOption: NativeContextKey {
    static let defaultValue: Bool = true
  }
}

/// What the tab strip, the overview and the commands can do. The host owns the model; every
/// action names the tab by id.
public struct TabActions {
  /// Select a tab.
  public var select: @MainActor (String) -> Void
  /// Close a tab.
  public var close: @MainActor (String) -> Void
  /// Open a new tab (the new-tab page).
  public var newTab: @MainActor () -> Void
  /// Move a tab to an index in the whole strip; the host keeps pinned tabs first.
  public var move: @MainActor (String, Int) -> Void
  /// Pin or unpin a tab.
  public var setPinned: @MainActor (String, Bool) -> Void
  /// Duplicate a tab.
  public var duplicate: @MainActor (String) -> Void
  /// Close every other unpinned tab.
  public var closeOthers: @MainActor (String) -> Void
  /// Closes the current session's unpinned, closable tabs.
  public var closeAll: (@MainActor () -> Void)?
  /// Whether a bulk close has a target after excluding the tab to keep.
  public var canCloseGroup: @MainActor (String?) -> Bool = { _ in true }
  /// Close the unpinned tabs to the right.
  public var closeToRight: @MainActor (String) -> Void
  /// Reopen the most recently closed tab; `nil` when none is closed.
  public var reopenClosed: (@MainActor () -> Void)?
  /// Reopen one entry from the recently closed list.
  public var reopenTab: (@MainActor (String) -> Void)?
  /// Tear a tab off into a new window; `nil` where the platform has no windows.
  public var moveToNewWindow: (@MainActor (String) -> Void)?
  /// Show a tab in a pane, splitting the window when it is not; `nil` where the window cannot
  /// split (compact widths).
  public var showInPane: (@MainActor (String, TabPane) -> Void)?
  /// Show or hide the two tab groups in a classic split.
  public var toggleSplit: (@MainActor () -> Void)?
  /// Split a tab or place it against the edge of a visible tab.
  public var splitPane: (@MainActor (String, TerminalSplitAxis) -> Void)?
  /// Move a tab to the specified edge of a visible tab.
  public var movePane: (@MainActor (String, String, TabPaneEdge) -> Void)?
  /// Show an open tab in a pane, swapping when both are visible.
  public var showTabInPane: (@MainActor (String, String) -> Void)?
  /// Remove a pane while keeping its tab available.
  public var hidePane: (@MainActor (String) -> Void)?
  /// Apply a new arrangement of the visible panes and keep one focused.
  public var arrangePanes: (@MainActor (PaneLayout<String>, String) -> Void)?
  /// Resize a divider by its path from the root.
  public var resizePane: (@MainActor ([Int], Double) -> Void)?
  /// The tab receiving keyboard input.
  public var focusedTabID: String?
  /// Focus a pane of a split window.
  public var focusPane: (@MainActor (TabPane) -> Void)?
  /// Set the left pane's share of the width.
  public var setSplitFraction: (@MainActor (Double) -> Void)?
  /// What the + button's menu offers in the shown session, read when the button draws; `nil`
  /// makes + open the new-tab page (``newTab``), as Command-T does.
  public var newTabMenu: (@MainActor () -> NewTabOptions)?
  /// Rename the session of a chat tab (``TabItemState/canRenameSession``); `nil` hides it.
  public var renameSession: (@MainActor (String) -> Void)?
  /// Show a chat tab's transcript or its agent's terminal (``TabItemState/viewMode``); `nil`
  /// hides the tab's switch.
  public var setViewMode: (@MainActor (String, SessionViewMode) -> Void)?

  /// Creates the actions.
  /// - Parameters:
  ///   - select: Select.
  ///   - close: Close.
  ///   - newTab: New tab.
  ///   - move: Reorder.
  ///   - setPinned: Pin or unpin.
  ///   - duplicate: Duplicate.
  ///   - closeOthers: Close others.
  ///   - closeToRight: Close to the right.
  ///   - reopenClosed: Reopen closed.
  ///   - moveToNewWindow: Tear off.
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
}

// MARK: - TabKind

/// What a tab shows. Picks its icon and its accessibility label.
nonisolated public enum TabKind: String, Hashable, Sendable, CaseIterable {
  /// The new-tab page (New session, Terminal, Browser).
  case newTab
  /// A session's conversation.
  case chat
  /// A user shell of a session.
  case terminal
  /// The session harness's own TUI (Claude Code, Codex and other native harnesses).
  case agentTerminal
  /// A side question and its answer, from the transcript.
  case sideChat
  /// A web page.
  case browser
  /// The page an agent is driving, read-only.
  case agentBrowser
  /// A browser running on the agent's machine, streamed as video.
  case remoteBrowser
  /// A session’s linked pull requests or one pull request.
  case pullRequest
  /// The new-session form.
  case newSession
  /// The Inbox.
  case inbox
  /// The Canvas.
  case canvas
  /// Automations.
  case automations
  /// Workflows.
  case workflows
  /// Usage.
  case usage
  /// An extension's page.
  case extensionPage
  /// A saved grid of sessions.
  case grid
  /// A project's board.
  case project

  /// The SF Symbol.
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

  /// A short noun for accessibility and the tab overview.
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

// MARK: - TabStatusDetails

/// The one status a tab shows next to its title, most urgent first.
nonisolated public enum TabStatus: Hashable, Sendable {
  /// Nothing to show.
  case none
  /// Pending decisions the user can answer.
  case needsYou
  /// The last turn failed, or the page could not load.
  case failed
  /// A turn is running.
  case running
  /// A page is loading.
  case loading
  /// A terminal is producing output.
  case terminalActivity
  /// Activity the user has not seen.
  case unread
  /// The terminal's program exited.
  case exited

  /// A short label for tooltips and accessibility; `nil` for ``none``.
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

  /// Work is in progress: a turn runs, a page loads or a terminal prints. A tab whose work
  /// settles while it is out of view becomes unread.
  public var isBusy: Bool {
    switch self {
    case .running, .loading, .terminalActivity: true
    case .none, .needsYou, .failed, .unread, .exited: false
    }
  }
}

/// Reads a tab's live status line for its tooltip (for example `Waiting for you · 2 requests`).
/// The tab reads it in its own body, so only the tab redraws when the line changes, not the
/// window that builds the strip's state.
public struct TabStatusDetails: Equatable {
  private let owner: ObjectIdentifier
  private let read: @MainActor (String) -> String?

  /// Creates the reader.
  /// - Parameters:
  ///   - owner: The object the reader reads from; readers with the same owner are equal.
  ///   - read: The status line of the tab with this id, or `nil` for the status's own label.
  public init(owner: AnyObject, read: @escaping @MainActor (String) -> String?) {
    self.owner = ObjectIdentifier(owner)
    self.read = read
  }

  /// The status line of a tab.
  /// - Parameter tabID: The tab.
  /// - Returns: The line, or `nil` when the tab has none.
  @MainActor public func detail(of tabID: String) -> String? { read(tabID) }

  /// Equal when they read from the same owner.
  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.owner == rhs.owner }
}

extension NativeViewContext {
  /// Reads the selected tab's status line for the strip's tooltip; `nil` uses
  /// ``TabItemState/statusDetail``.
  public var tabStatusDetails: TabStatusDetails? {
    get { self[TabStatusDetailsOption.self] }
    set { self[TabStatusDetailsOption.self] = newValue }
  }

  private enum TabStatusDetailsOption: NativeContextKey {
    static let defaultValue: TabStatusDetails? = nil
  }
}

// MARK: - TabThumbnails

/// A bounded, memory-only cache for pictures of visible tabs in the iOS overview.
@MainActor
public final class TabThumbnails {
  /// The shared capacity limit across windows. Each capture scope namespaces its own keys.
  public static let shared = TabThumbnails()

  /// The most pictures kept; the least recently captured go first.
  let capacity: Int
  /// The longest side a picture keeps, in pixels: enough for the zoom's first frame.
  let longestSide: CGFloat
  private var images: [String: CGImage] = [:]
  /// Tab ids, least recently captured first.
  private var order: [String] = []

  /// Creates an empty store.
  /// - Parameters:
  ///   - capacity: The most pictures kept.
  ///   - longestSide: The longest side a picture keeps, in pixels.
  public init(capacity: Int = 10, longestSide: CGFloat = 1_000) {
    self.capacity = max(1, capacity)
    self.longestSide = longestSide
  }

  /// A tab's picture, if it has one.
  /// - Parameter tabID: The tab.
  /// - Returns: Its last picture.
  public func image(for tabID: String) -> CGImage? { images[tabID] }

  /// Keeps a tab's new picture, dropping the oldest past ``capacity``.
  /// - Parameters:
  ///   - image: The picture.
  ///   - tabID: The tab.
  public func store(_ image: CGImage, for tabID: String) {
    images[tabID] = image
    order.removeAll { $0 == tabID }
    order.append(tabID)
    while order.count > capacity {
      images[order.removeFirst()] = nil
    }
  }

  /// Forgets a closed tab's picture.
  /// - Parameter tabID: The tab.
  public func remove(_ tabID: String) {
    images[tabID] = nil
    order.removeAll { $0 == tabID }
  }

  /// Removes the pictures belonging to one window and viewer.
  func remove(namespace: String) {
    for id in order where id.hasPrefix(namespace) { remove(id) }
  }

  /// The drawing scale for a view of `size` points, so its longest side stays within
  /// ``longestSide`` pixels and never above `screenScale`.
  /// - Parameters:
  ///   - size: The view's size in points.
  ///   - screenScale: The screen's scale.
  /// - Returns: The scale to draw at.
  public func scale(for size: CGSize, screenScale: CGFloat) -> CGFloat {
    let side = max(size.width, size.height)
    guard side > 0 else { return 1 }
    return min(screenScale, longestSide / side)
  }
}

// MARK: - PreferredTerminal

/// The terminal a new terminal starts as when none is named: the last one chosen while the
/// session declares it, else the session's first declared terminal (a native harness lists its
/// host's `$SHELL` first). One choice for every session, since the names are shells such as zsh,
/// bash and fish, under the web's key.
nonisolated public enum PreferredTerminal {
  /// The `UserDefaults` key, the web's `omnigent:preferred-shell`.
  public static let key = "omnigent:preferred-shell"

  /// The terminal to start among a session's declared ones.
  /// - Parameters:
  ///   - declared: The declared names, in declaration order.
  ///   - preferred: The remembered choice.
  /// - Returns: `preferred` when the session declares it, else the first name; `nil` for none.
  public static func resolve(_ declared: [String], preferred: String?) -> String? {
    if let preferred, declared.contains(preferred) { return preferred }
    return declared.first
  }

  /// The remembered choice.
  /// - Parameter defaults: The store.
  /// - Returns: The name, or `nil` when none was chosen.
  public static func stored(in defaults: UserDefaults = .standard) -> String? {
    defaults.string(forKey: key)
  }
}

// MARK: - TabPaneMenu

extension TabsState {
  /// Visible tabs in numbered pane order in a tiled workspace.
  var numberedPanes: [TabItemState] {
    guard split == nil, case .split = paneLayout else { return [] }
    return tabs.filter { $0.paneNumber != nil }
      .sorted { ($0.paneNumber ?? 0) < ($1.paneNumber ?? 0) }
  }
}

// MARK: - NewTabMenu

extension TabActions {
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

// MARK: - TabAgentBadge

extension TabAgentControl {
  var badgeSymbol: String {
    switch self {
    case .needsYou: "hand.raised.fill"
    case .user: "person.fill"
    case .active, .idle: "cursorarrow.rays"
    }
  }
}

// MARK: - TabCloseButton

enum TabCloseButton {
  static let help = "Close tab (Command-W)"
  static func label(_ title: String) -> String { "Close \(title)" }
  static func identifier(_ id: String) -> String { "tab-close-\(id)" }

}

// MARK: - TabFaceMarks

extension TabStatus {
  var pinnedDotColor: ThemeColor? {
    switch self {
    case .needsYou: Theme.attention
    case .unread: Theme.unread
    case .failed: Theme.failure
    case .running, .loading, .terminalActivity: Theme.running
    case .none, .exited: nil
    }
  }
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

// MARK: - TabViewModeSwitch

/// Metrics and accessible names shared by the native mode switches.
enum TabViewModeSwitch {
  /// One side's size: the tab's icon, with room to hit it.
  #if os(macOS)
    static let side = CGSize(width: 25, height: 22)
  #else
    static let side = CGSize(width: 22, height: 20)
  #endif

  static let label = "Chat or Terminal"
  static let groupIdentifier = "session-view-mode"
  static let shown = "Shown"
  static func identifier(_ side: SessionViewMode) -> String { "tab-view-mode-\(side.rawValue)" }
  static func help(_ side: SessionViewMode) -> String {
    "Show the session's \(side.title.lowercased()) (Option-Command-\\)"
  }

  static let radius = Theme.Radius.small - 2

}
