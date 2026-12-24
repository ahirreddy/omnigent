import CoreGraphics
public import Foundation
public import Observation
public import OmnigentUIComponents

/// One session's tabs, like a browser's: open or focus, close and reopen, pin, duplicate,
/// reorder, select by position or cycle, and split into two panes.
///
/// A window keeps one store per session (``SessionTabGroups``), so tabs are scoped per session:
/// its primary chat (``AppTabContent/chat``), side chats, terminals and the browser tabs opened
/// from it. The primary chat cannot be closed, replaced or duplicated: it leaves only
/// with its session (``removeSessions(_:)``, when the session is archived or deleted). It is
/// selected and moved like any other tab, so another tab can be the session's selected one, but
/// it stays first among its session's tabs in the same pane and pin group, and moving it carries
/// them along.
///
/// Pinned tabs always come first. In a split window each pane has its own tabs (the left pane's
/// first in ``tabs``) and its own selected tab; ``selectedID`` is the focused pane's. A tab's
/// content is built the first time it is shown (``materialized``), so a restored window costs
/// nothing until its tabs are shown. Every change calls ``onChange`` so the window can save.
@Observable
public final class TabStore {
  /// Where a new tab goes.
  public enum Placement: Sendable {
    /// Right after the selected tab (after the pinned tabs when a pinned tab is selected).
    case afterSelected
    /// At the end of the strip (of the focused pane, when split).
    case end
    /// After all existing tabs, in the trailing pane when the strip is split.
    case endOfStrip
  }

  /// How many closed tabs Reopen Closed Tab remembers.
  public static let closedLimit = 25

  #if os(iOS)
    @ObservationIgnored weak var previews: TabPreviewCapture?
  #endif

  /// Tabs in strip order: per pane (left first), pinned first.
  public internal(set) var tabs: [AppTab]
  /// The selected tab: the focused pane's, when split.
  public internal(set) var selectedID: String? {
    willSet {
      #if os(iOS)
        if newValue != selectedID, let selectedID { previews?.capture(selectedID) }
      #endif
    }
    didSet { if let selectedID, selectedID != oldValue { noteShown(selectedID) } }
  }
  /// Tabs in the order they were last selected, the most recent first.
  @ObservationIgnored public internal(set) var recentIDs: [String] = []
  /// Closed tabs, oldest first.
  public internal(set) var closed: [AppTab]
  /// Tabs whose content has been built: shown at least once since launch or restore.
  public internal(set) var materialized: Set<String> = []
  /// The split view, when the window has two panes.
  public internal(set) var split: Split?
  private(set) var tilingEnabled: Bool
  @ObservationIgnored var alternatePanes: SavedTabPanes?

  /// A workspace divided into rows and columns, keyed by visible tab.
  public internal(set) var layout: PaneLayout<String>?
  /// Tabs whose work settled while they were out of view, as Warp's unread dot; showing a tab
  /// clears it. Not saved: a restored window starts read.
  public private(set) var unread: Set<String> = []
  /// A shell tab whose close waits for "Close shell?": closing it ends the shell.
  public var closingShell: String? {
    didSet { if closingShell == nil { pendingCloseTabs = [] } }
  }
  /// In-flight host launches keyed by the local tab that requested the stream.
  var openingRemoteBrowsers: [String: UUID] = [:]
  /// An explicit launch failure belongs to the New Tab page that can retry it.
  var remoteBrowserLaunchErrors: [String: String] = [:]
  var pendingCloseTabs: [String] = []
  var dismissedSideChats: Set<String> = []
  @ObservationIgnored var stoppingSideChats: Set<String> = []
  @ObservationIgnored var stopSideChat: (@MainActor (String) async -> Bool)?

  /// The tabs that were busy at the last ``noteBusy(_:)``.
  @ObservationIgnored private var busy: Set<String> = []

  /// A split window: which tabs are in the right pane, the other pane's tab and the divider.
  public struct Split: Hashable, Sendable {
    /// The right pane's tabs; every other tab is in the left pane.
    public var trailing: Set<String>
    /// The focused pane, whose tab is ``TabStore/selectedID``.
    public var focused: TabPane
    /// The tab the other pane shows.
    public var otherSelectedID: String?
    /// The left pane's share of the width.
    public var fraction: Double
  }

  /// Called after every change to the tabs, the selection, the split or the closed stack.
  @ObservationIgnored public var onChange: (@MainActor () -> Void)?
  /// When the tabs last changed; `nil` while they are as they were made or restored, so an
  /// untouched store never overwrites tabs another window saved since.
  @ObservationIgnored public internal(set) var changedAt: Date?
  /// Called with each tab that leaves the window (closed or replaced, not torn off), so its live
  /// content (a browser page) can be released. Returns the tab to remember for Reopen Closed
  /// Tab, for example with the page's final restore state.
  @ObservationIgnored public var willClose: (@MainActor (AppTab) -> AppTab)?

  /// Creates a store.
  /// - Parameters:
  ///   - snapshot: Restored tabs.
  ///   - tilingEnabled: Whether the window supports arranging tabs into nested panes.
  public init(_ snapshot: TabWindowSnapshot = TabWindowSnapshot(), tilingEnabled: Bool = false) {
    self.tilingEnabled = tilingEnabled
    tabs = []
    closed = []
    load(snapshot)
  }

  func setTilingEnabled(_ enabled: Bool) {
    guard tilingEnabled != enabled else { return }
    let previous = SavedTabPanes(snapshot, tiling: tilingEnabled)
    let next = alternatePanes ?? previous.forMode(enabled)
    alternatePanes = previous
    tilingEnabled = enabled
    restorePanes(next)
    changed()
  }

  /// The selected tab.
  public var selected: AppTab? { tabs.first { $0.id == selectedID } }

  /// The tabs on screen: the selected one and, when split, the other pane's.
  public var visibleIDs: Set<String> {
    if let layout { return Set(layout.keys) }
    return Set([selectedID, split?.otherSelectedID].compactMap(\.self))
  }

  /// The window's state to save.
  public var snapshot: TabWindowSnapshot {
    var saved = TabWindowSnapshot(
      tabs: tabs, selectedID: selectedID, closed: closed,
      split: split.map {
        TabSplitSnapshot(
          trailingIDs: tabs.map(\.id).filter($0.trailing.contains), focused: $0.focused,
          otherSelectedID: $0.otherSelectedID, fraction: $0.fraction)
      }, layout: layout, dismissedSideChats: dismissedSideChats)
    saved.alternatePanes = alternatePanes
    return saved
  }

  /// The split view's state for the strip and the panes.
  public var splitState: TabSplitState? {
    guard let split else { return nil }
    let leading = split.focused == .leading ? selectedID : split.otherSelectedID
    let trailing = split.focused == .trailing ? selectedID : split.otherSelectedID
    return TabSplitState(
      leadingID: leading, trailingID: trailing, focused: split.focused, fraction: split.fraction)
  }

  /// Sessions that a built tab needs open (their conversation, terminals and workspace).
  public var liveSessionIDs: Set<String> {
    Set(tabs.filter { materialized.contains($0.id) }.flatMap(\.content.openSessionIDs))
  }

  /// The tab with `id`.
  /// - Parameter id: Tab id.
  /// - Returns: The tab.
  public func tab(_ id: String) -> AppTab? {
    tabs.first { $0.id == id }
  }

  /// Whether a tab can be closed, torn off or replaced: every tab but a session's primary chat.
  /// - Parameter id: The tab.
  /// - Returns: `false` for a primary chat or a tab that is not open.
  public func canClose(_ id: String) -> Bool {
    guard let tab = tab(id) else { return false }
    return !tab.content.isPrimaryChat
  }

  /// The pane showing a tab, when the window is split.
  /// - Parameter id: The tab.
  /// - Returns: Its pane, or `nil` when the window is not split.
  public func pane(of id: String) -> TabPane? {
    guard let split else { return nil }
    return split.trailing.contains(id) ? .trailing : .leading
  }

  /// Replaces every tab with a restored window, for example once the window learns its server.
  /// - Parameter snapshot: The restored tabs.
  public func restore(_ snapshot: TabWindowSnapshot) {
    let previous = tabs
    load(snapshot)
    for tab in previous where !tabs.contains(where: { $0.id == tab.id }) { _ = retire(tab) }
    changed()
  }

  // MARK: Opening

  /// Opens `content`, or focuses the tab already showing it when the content is one per
  /// window (a session's chat, a terminal). A new tab opens in the focused pane.
  /// - Parameters:
  ///   - content: What to show.
  ///   - placement: Where a new tab goes.
  ///   - select: Select it (otherwise it opens in the background).
  ///   - title: A title to show before the content is built.
  ///   - browserState: Browser restore state.
  ///   - browserLinkSessionID: The nested conversation a browser link belongs to.
  /// - Returns: The tab.
  @discardableResult
  public func open(
    _ content: AppTabContent, placement: Placement = .afterSelected, select: Bool = true,
    title: String? = nil, browserState: Data? = nil, browserLinkSessionID: String? = nil
  ) -> AppTab {
    if content.focusesExisting, let existing = tabs.first(where: { $0.content == content }) {
      if select { self.select(existing.id) }
      return existing
    }
    var tab = AppTab(content: content, title: title, browserState: browserState)
    tab.browserLinkSessionID = browserLinkSessionID
    insert(tab, placement: placement)
    if select {
      self.select(tab.id)
    } else {
      changed()
    }
    return tab
  }

  /// Uses the requested tab when it is still open; otherwise adds a tab.
  @discardableResult
  func open(_ content: AppTabContent, replacing id: String?, browserState: Data?) -> AppTab {
    if let id, let tab = replace(id, with: content, browserState: browserState) { return tab }
    return open(content, browserState: browserState)
  }

  /// Shows `content` in the selected tab when it is the new-tab page or `replaceable` allows its
  /// kind, focuses an existing tab for one-per-window content, and otherwise opens a tab. A
  /// primary chat is never replaced, so another session's chat opens beside it.
  /// - Parameters:
  ///   - content: What to show.
  ///   - replaceable: Whether the selected tab's content may be replaced.
  /// - Returns: The tab.
  @discardableResult
  public func navigate(
    to content: AppTabContent, replacing replaceable: (AppTabContent) -> Bool = { _ in false }
  ) -> AppTab {
    if let current = selected, current.content == .newTab || replaceable(current.content),
      let replaced = replace(current.id, with: content)
    {
      return replaced
    }
    return open(content)
  }

  /// Changes what a tab shows, keeping its place and pinning. A one-per-window content that is
  /// already open elsewhere is focused instead, and this tab closes when it was a new-tab page.
  /// A primary chat keeps its content: `content` opens in a tab of its own instead.
  /// - Parameters:
  ///   - id: The tab.
  ///   - content: The new content.
  ///   - title: A title to show until the content is built.
  ///   - browserState: Browser restore state.
  /// - Returns: The tab now showing `content`, or `nil` when `id` is not open.
  @discardableResult
  public func replace(
    _ id: String, with content: AppTabContent, title: String? = nil, browserState: Data? = nil
  ) -> AppTab? {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    if tabs[index].content.isPrimaryChat, tabs[index].content != content {
      return open(content, title: title, browserState: browserState)
    }
    if content.focusesExisting,
      let existing = tabs.first(where: { $0.content == content && $0.id != id })
    {
      if tabs[index].content == .newTab { remove(at: index, remember: false) }
      select(existing.id)
      return existing
    }
    let old = tabs[index]
    tabs[index].content = content
    tabs[index].title = title
    tabs[index].browserState = browserState
    if old.content != content {
      tabs[index].browserLinkSessionID = nil
      _ = retire(old)
    }
    materialized.insert(id)
    tabs = arranged(tabs)
    changed()
    return tab(id)
  }

  /// Updates a tab's cached title or browser state (for the strip and the next restore).
  /// - Parameters:
  ///   - id: The tab.
  ///   - title: The current title.
  ///   - browserState: The current browser restore state; `nil` leaves it.
  public func record(_ id: String, title: String?, browserState: Data? = nil) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    var tab = tabs[index]
    tab.title = title
    if let browserState { tab.browserState = browserState }
    guard tab != tabs[index] else { return }
    tabs[index] = tab
    changed()
  }

  /// A tab's live content changed in a way worth saving (a page navigated).
  public func contentChanged() {
    changed()
  }

  /// Records which tabs are busy (a turn running, a page loading, a terminal printing). A tab
  /// out of view whose work stopped since the last call becomes unread.
  /// - Parameter current: The busy tabs now.
  public func noteBusy(_ current: Set<String>) {
    guard current != busy else { return }
    let settled = busy.subtracting(current).subtracting(visibleIDs)
    busy = current
    let open = Set(tabs.map(\.id))
    let newlyUnread = settled.intersection(open).subtracting(unread)
    if !newlyUnread.isEmpty { unread.formUnion(newlyUnread) }
  }

  /// Adds tabs that came from another window (a tear-off) and selects the first.
  /// - Parameter moved: The tabs, in order.
  public func adopt(_ moved: [AppTab]) {
    for tab in moved where !tabs.contains(where: { $0.id == tab.id }) {
      insert(tab, placement: .end)
    }
    if let first = moved.first { select(first.id) } else { changed() }
  }

  // MARK: Selecting

  /// Selects a tab, focusing its pane in a split window, and builds its content.
  /// - Parameter id: The tab.
  public func select(_ id: String) {
    guard tabs.contains(where: { $0.id == id }) else { return }
    if !materialized.contains(id) { materialized.insert(id) }
    if let layout, let selectedID, !layout.keys.contains(id) {
      self.layout = layout.replacing(selectedID, with: id)
    }
    if let split, let pane = pane(of: id), pane != split.focused {
      self.split?.otherSelectedID = selectedID
      self.split?.focused = pane
      selectedID = id
      changed()
      return
    }
    guard selectedID != id else { return }
    selectedID = id
    changed()
  }

  /// Selects by position, 0-based; 8 or more selects the last tab (Command-9).
  /// - Parameter position: The position.
  public func select(position: Int) {
    guard !tabs.isEmpty else { return }
    let index = position >= 8 ? tabs.count - 1 : position
    guard tabs.indices.contains(index) else { return }
    select(tabs[index].id)
  }

  /// Selects the next tab, wrapping around.
  public func selectNext() { cycle(by: 1) }

  /// Selects the previous tab, wrapping around.
  public func selectPrevious() { cycle(by: -1) }

  private func cycle(by step: Int) {
    guard !tabs.isEmpty else { return }
    let current = tabs.firstIndex { $0.id == selectedID } ?? 0
    let next = (current + step + tabs.count) % tabs.count
    select(tabs[next].id)
  }

  // MARK: Internals

  func insert(_ tab: AppTab, placement: Placement) {
    if let id = tab.content.discoverableChildID { dismissedSideChats.remove(id) }
    if placement == .endOfStrip || split?.focused == .trailing {
      split?.trailing.insert(tab.id)
    }
    let bounds = segment(of: tab, in: tabs)
    var index: Int
    switch placement {
    case .end, .endOfStrip:
      index = bounds.upperBound
    case .afterSelected:
      index = (tabs.firstIndex { $0.id == selectedID }).map { $0 + 1 } ?? bounds.upperBound
    }
    tabs.insert(tab, at: min(max(index, bounds.lowerBound), bounds.upperBound))
    tabs = arranged(tabs)
  }

  func changed(locally: Bool = true) {
    // Showing a tab reads it; a closed one has nothing left to read.
    let read = unread.subtracting(visibleIDs).intersection(Set(tabs.map(\.id)))
    if read != unread { unread = read }
    if locally { changedAt = .now }
    onChange?()
  }
}

// MARK: - Closing

// Closing, reopening and arranging tabs.
extension TabStore {
  // MARK: Closing

  /// Closes a tab, remembering it for Reopen Closed Tab. The tab to its right is selected, or
  /// the one to its left when it was last. A primary chat stays open.
  /// - Parameter id: The tab.
  public func close(_ id: String) {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    if let child = tabs[index].content.discoverableChildID { dismissedSideChats.insert(child) }
    remove(at: index, remember: tabs[index].content != .newTab)
  }

  /// Closes a tab the user asked to close. A shell tab asks first (``closingShell``), since
  /// closing it ends the shell, as the web's "Close shell?".
  /// - Parameter id: The tab.
  public func requestClose(_ id: String) {
    if case .terminal = tab(id)?.content {
      if closingShell == nil { closingShell = id }
    } else if case .sideChatSession(_, let childID?) = tab(id)?.content, let stopSideChat {
      guard stoppingSideChats.insert(id).inserted else { return }
      Task {
        defer { stoppingSideChats.remove(id) }
        guard await stopSideChat(childID),
          tab(id)?.content.conversationID == childID
        else { return }
        close(id)
      }
    } else {
      close(id)
    }
  }

  /// Closes a confirmed shell tab. Reopen Closed Tab does not offer it: its shell is gone.
  /// - Parameter id: The tab.
  /// - Returns: The shell's session and terminal, to end it.
  @discardableResult
  public func closeShell(_ id: String) -> (sessionID: String, terminalID: String)? {
    closingShell = nil
    guard let index = tabs.firstIndex(where: { $0.id == id }),
      case .terminal(let sessionID, let terminalID) = tabs[index].content
    else { return nil }
    remove(at: index, remember: false)
    return (sessionID, terminalID)
  }

  /// Closes every unpinned tab except `id` and the primary chats.
  /// - Parameter id: The tab to keep.
  public func closeOthers(_ id: String) {
    guard tab(id) != nil else { return }
    requestCloseGroup(tabs.filter { $0.id != id })
    select(id)
  }

  /// Requests closure of all unpinned tabs in this session, keeping its primary chat.
  public func closeAll() {
    requestCloseGroup(tabs)
  }

  /// Closes the unpinned tabs to the right of `id`, except the primary chats.
  /// - Parameter id: The tab.
  public func closeToRight(_ id: String) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    requestCloseGroup(Array(tabs[(index + 1)...]))
  }

  /// The primary chat and pinned tabs stay in the session after a bulk close.
  var bulkClosableIDs: Set<String> {
    Set(tabs.filter { !$0.isPinned && !$0.content.isPrimaryChat }.map(\.id))
  }

  private func requestCloseGroup(_ candidates: [AppTab]) {
    let closable = bulkClosableIDs
    var shells: [String] = []
    for tab in candidates where closable.contains(tab.id) {
      if case .terminal = tab.content {
        shells.append(tab.id)
      } else {
        requestClose(tab.id)
      }
    }
    guard closingShell == nil, let first = shells.first else { return }
    pendingCloseTabs = shells
    closingShell = first
  }

  /// The tabs to close together if the current check or confirmation succeeds.
  func requestedTabs(_ id: String) -> [AppTab] {
    (pendingCloseTabs.isEmpty ? [id] : pendingCloseTabs).compactMap { tab($0) }
  }

  /// Closes every closable tab whose content matches, for example a deleted terminal.
  /// - Parameter matches: Which contents to close.
  public func closeAll(where matches: (AppTabContent) -> Bool) {
    for tab in tabs where matches(tab.content) { close(tab.id) }
  }

  /// Removes the sessions' tabs, their primary chats among them, without remembering them:
  /// the sessions were archived or deleted.
  /// - Parameter sessionIDs: The sessions.
  public func removeSessions(_ sessionIDs: Set<String>) {
    let before = closed.count
    closed.removeAll { $0.content.sessionID.map(sessionIDs.contains) ?? false }
    var removed = closed.count != before
    while let index = tabs.firstIndex(where: {
      $0.content.sessionID.map(sessionIDs.contains) ?? false
    }) {
      remove(at: index, remember: false, notify: false)
      removed = true
    }
    if removed { changed() }
  }

  /// Reopens the most recently closed tab, or a specific tab from history.
  /// - Parameter id: The closed tab to select. Omitting it selects the most recent tab.
  /// - Returns: The reopened tab, or `nil` when its history entry is gone.
  @discardableResult
  public func reopenClosed(_ id: String? = nil) -> AppTab? {
    guard let id = id ?? closed.last?.id,
      let index = closed.lastIndex(where: { $0.id == id })
    else { return nil }
    let tab = closed.remove(at: index)
    if tab.content.focusesExisting, let existing = tabs.first(where: { $0.content == tab.content })
    {
      select(existing.id)
      return existing
    }
    insert(tab, placement: .afterSelected)
    select(tab.id)
    return tab
  }

  /// Removes a tab without remembering it, for a tear-off; the other window adopts it. A
  /// primary chat cannot leave.
  /// - Parameter id: The tab.
  /// - Returns: The tab, or `nil` when it is not open or cannot leave.
  public func detach(_ id: String) -> AppTab? {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    let tab = tabs[index]
    remove(at: index, remember: false, retiring: false)
    return tab
  }

  // MARK: Arranging

  /// Pins or unpins a tab. Pinning moves it to the end of its pane's pinned tabs; unpinning to
  /// the start of the others.
  /// - Parameters:
  ///   - id: The tab.
  ///   - pinned: Pinned.
  public func setPinned(_ id: String, _ pinned: Bool) {
    guard let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].isPinned != pinned
    else { return }
    var tab = tabs.remove(at: index)
    tab.isPinned = pinned
    let bounds = segment(of: tab, in: tabs)
    tabs.insert(tab, at: pinned ? bounds.upperBound : bounds.lowerBound)
    tabs = arranged(tabs)
    changed()
  }

  /// Moves a tab to `index` in the strip (its final position), kept within its pane and pin
  /// group. A primary chat brings its session's tabs in that group along; a session's other
  /// tabs never pass its primary chat.
  /// - Parameters:
  ///   - id: The tab.
  ///   - index: The final position.
  public func move(_ id: String, to index: Int) {
    guard let tab = tab(id) else { return }
    let before = tabs.map(\.id)
    var block = [tab]
    if tab.content.isPrimaryChat, let session = tab.content.sessionID {
      block += tabs.filter {
        $0.id != id && $0.content.sessionID == session && rank($0) == rank(tab)
      }
    }
    let ids = Set(block.map(\.id))
    var remaining = tabs.filter { !ids.contains($0.id) }
    let bounds = segment(of: tab, in: remaining)
    let target = min(max(index, bounds.lowerBound), bounds.upperBound)
    remaining.insert(contentsOf: block, at: target)
    tabs = arranged(remaining)
    if tabs.map(\.id) != before { changed() }
  }

  /// Opens a copy of a tab right after it. A primary chat has no copy.
  /// - Parameters:
  ///   - id: The tab.
  ///   - browser: For a browser tab, the new page's id and state from the browser host.
  /// - Returns: The copy.
  @discardableResult
  public func duplicate(_ id: String, browser: (id: UUID, state: Data?)? = nil) -> AppTab? {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    let original = tabs[index]
    var content = original.content
    var state = original.browserState
    if case .browser = content {
      guard let browser else { return nil }
      content = .browser(browserID: browser.id)
      state = browser.state
    }
    let copy = AppTab(
      content: content, isPinned: original.isPinned, title: original.title, browserState: state)
    tabs.insert(copy, at: index + 1)
    if pane(of: id) == .trailing { split?.trailing.insert(copy.id) }
    tabs = arranged(tabs)
    select(copy.id)
    return copy
  }
}

extension TabStore {
  func remove(
    at index: Int, remember: Bool, retiring: Bool = true, notify: Bool = true
  ) {
    var tab = tabs.remove(at: index)
    finishRemoteBrowserLaunch(tab.id)
    if retiring {
      tab = retire(tab)
    } else {
      clearRemoteBrowserLaunchError(tab.id)
      #if os(iOS)
        previews?.forget(tab.id)
      #endif
    }
    materialized.remove(tab.id)
    if let layout {
      let remaining = layout.removing(tab.id)
      if case .split = remaining { self.layout = remaining } else { self.layout = nil }
      if selectedID == tab.id {
        selectedID =
          remaining.map { $0.focus(retaining: tab.id, from: layout) }
          ?? tabs.first?.id
      }
    } else if let split {
      leaveSplit(tab.id, at: index, split: split)
    } else if selectedID == tab.id {
      selectedID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
      if let selectedID { materialized.insert(selectedID) }
    }
    if remember {
      closed.append(tab)
      if closed.count > Self.closedLimit { closed.removeFirst() }
    }
    if notify { changed() }
  }

  func retire(_ tab: AppTab) -> AppTab {
    #if os(iOS)
      previews?.forget(tab.id)
    #endif
    clearRemoteBrowserLaunchError(tab.id)
    return willClose?(tab) ?? tab
  }
}

// MARK: - Pane Layout

extension TabStore {
  /// The numbered panes, independent of the tab selected in an unsplit workspace.
  var splitLayout: PaneLayout<String>? {
    guard tilingEnabled else { return nil }
    if let layout { return layout }
    if let state = splitState, let left = state.leadingID, let right = state.trailingID {
      return .split(
        axis: .columns, ratio: PaneLayout<String>.clamped(state.fraction),
        first: .pane(left), second: .pane(right))
    }
    return nil
  }

  /// Promote the original two-pane view when the user starts tiling its tabs.
  var currentLayout: PaneLayout<String>? {
    tilingEnabled ? (splitLayout ?? selectedID.map { .pane($0) }) : nil
  }

  /// Apply an arrangement only while its panes still belong to this view.
  func arrangePanes(_ tree: PaneLayout<String>, focus: String) {
    guard tilingEnabled, tree.isValid, Set(tree.keys) == visibleIDs, visibleIDs.contains(focus)
    else { return }
    setLayout(tree, focus: focus)
  }

  /// Start an empty pane so the user can choose its content.
  public func splitPane(_ id: String, axis: TerminalSplitAxis) {
    guard tilingEnabled, tab(id) != nil else { return }
    select(id)
    guard let tree = currentLayout else { return }
    let partner = open(.newTab, select: false)
    setLayout(tree.splitting(id, with: partner.id, axis: axis), focus: partner.id)
  }

  /// Move an open tab to an edge of another pane, collapsing its old position.
  public func movePane(_ id: String, beside anchor: String, edge: TabPaneEdge) {
    guard id != anchor, tab(id) != nil, let tree = currentLayout,
      tree.keys.contains(anchor), let rest = tree.removing(id)
    else { return }
    setLayout(rest.splitting(anchor, with: id, axis: edge.axis, before: edge.isBefore), focus: id)
  }

  /// Drop a tab into a pane. Two visible tabs exchange places.
  func showTab(_ id: String, inPane target: String) {
    guard id != target, tab(id) != nil, let tree = currentLayout,
      tree.keys.contains(target)
    else { return }
    let next = tree.keys.contains(id) ? tree.swapping(id, target) : tree.replacing(target, with: id)
    setLayout(next, focus: id)
  }

  /// Remove a pane while keeping its tab open.
  func hidePane(_ id: String) {
    guard let tree = currentLayout, tree.keys.contains(id), let remaining = tree.removing(id)
    else { return }
    setLayout(remaining, focus: remaining.focus(retaining: selectedID ?? id, from: tree))
  }

  /// The adjacent visible tab in pane-number order, wrapping at either end.
  func adjacentPane(to id: String, toward direction: TabPane) -> String? {
    guard let keys = layout?.keys, let index = keys.firstIndex(of: id) else { return nil }
    let step = direction == .trailing ? 1 : -1
    return keys[(index + step + keys.count) % keys.count]
  }

  /// Close the visible tab, or just its pane when the session owns the tab.
  func requestClosePane(_ id: String) {
    guard let tree = currentLayout, tree.keys.count > 1, tree.keys.contains(id) else { return }
    if canClose(id) { requestClose(id) } else { hidePane(id) }
  }

  /// Save the divider ratio at a path in the split tree.
  public func resizePane(at path: [Int], to ratio: Double) {
    guard let layout else { return }
    self.layout = layout.resizing(at: path, to: ratio)
    changed()
  }

  private func setLayout(_ tree: PaneLayout<String>, focus: String) {
    joinTabGroups()
    layout = tree.keys.count > 1 ? tree : nil
    selectedID = focus
    materialized.formUnion(tree.keys)
    changed()
  }
}

extension PaneLayout where Key == String {
  /// Keep the focused pane, or focus the pane that expanded under its old center.
  func focus(retaining key: String, from previous: Self) -> String {
    if case .pane(let only) = self { return only }
    let survivors = keys
    if survivors.contains(key) { return key }
    let area = CGRect(x: 0, y: 0, width: 1, height: 1)
    guard let old = previous.geometry(in: area).panes.first(where: { $0.key == key }) else {
      return survivors[0]
    }
    let center = CGPoint(x: old.frame.midX, y: old.frame.midY)
    return geometry(in: area).panes.first { $0.frame.contains(center) }?.key ?? survivors[0]
  }
}
