import CoreGraphics
public import Foundation
public import Observation
public import OmnigentUIComponents

/// One session's tabs, like a browser's.
@Observable
public final class TabStore {
  /// Where a new tab goes.
  public enum Placement: Sendable {
    case afterSelected
    case end
    case endOfStrip
  }

  /// How many closed tabs Reopen Closed Tab remembers.
  public static let closedLimit = 25

  @ObservationIgnored weak var previews: TabPreviewCapture?

  /// Tabs in strip order: per pane (left first), pinned first.
  public internal(set) var tabs: [AppTab]
  /// The selected tab: the focused pane's, when split.
  public internal(set) var selectedID: String? {
    willSet {
      if newValue != selectedID, let selectedID { previews?.capture(selectedID) }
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
  /// Tabs whose work settled while they were out of view, as Warp's unread dot.
  public private(set) var unread: Set<String> = []
  /// A shell tab whose close waits for "Close shell?": closing it ends the shell.
  public var closingShell: String? {
    didSet { if closingShell == nil { pendingCloseTabs = [] } }
  }
  var openingRemoteBrowsers: [String: UUID] = [:]
  var remoteBrowserLaunchErrors: [String: String] = [:]
  var pendingCloseTabs: [String] = []
  var dismissedSideChats: Set<String> = []
  @ObservationIgnored var stoppingSideChats: Set<String> = []
  @ObservationIgnored var stopSideChat: (@MainActor (String) async -> Bool)?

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
  /// When the tabs last changed.
  @ObservationIgnored public internal(set) var changedAt: Date?
  /// Called with each tab that leaves the window, so its live content can be released.
  @ObservationIgnored public var willClose: (@MainActor (AppTab) -> AppTab)?

  /// Creates a store.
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
  public func tab(_ id: String) -> AppTab? { tabs.first { $0.id == id } }

  /// Whether a tab can be closed, torn off or replaced: every tab but a session's primary chat.
  public func canClose(_ id: String) -> Bool { tab(id).map { !$0.content.isPrimaryChat } ?? false }

  /// The pane showing a tab, when the window is split.
  public func pane(of id: String) -> TabPane? {
    split.map { $0.trailing.contains(id) ? .trailing : .leading }
  }

  /// Replaces every tab with a restored window, for example once the window learns its server.
  public func restore(_ snapshot: TabWindowSnapshot) {
    let previous = tabs
    load(snapshot)
    for tab in previous where !tabs.contains(where: { $0.id == tab.id }) { _ = retire(tab) }
    changed()
  }

  // MARK: Opening

  /// Opens `content`, or focuses the tab already showing it when the content is one per window.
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

  @discardableResult
  func open(_ content: AppTabContent, replacing id: String?, browserState: Data?) -> AppTab {
    if let id, let tab = replace(id, with: content, browserState: browserState) { return tab }
    return open(content, browserState: browserState)
  }

  /// Shows `content` in the selected tab when it is the new-tab page or `replaceable` allows its
  /// kind, focuses an existing tab for one-per-window content, and otherwise opens a tab.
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

  /// Changes what a tab shows, keeping its place and pinning.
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
  public func contentChanged() { changed() }

  /// Records which tabs are busy (a turn running, a page loading, a terminal printing).
  public func noteBusy(_ current: Set<String>) {
    guard current != busy else { return }
    let settled = busy.subtracting(current).subtracting(visibleIDs)
    busy = current
    let newlyUnread = settled.intersection(Set(tabs.map(\.id))).subtracting(unread)
    if !newlyUnread.isEmpty { unread.formUnion(newlyUnread) }
  }

  /// Adds tabs that came from another window (a tear-off) and selects the first.
  public func adopt(_ moved: [AppTab]) {
    for tab in moved where !tabs.contains(where: { $0.id == tab.id }) {
      insert(tab, placement: .end)
    }
    if let first = moved.first { select(first.id) } else { changed() }
  }

  // MARK: Selecting

  /// Selects a tab, focusing its pane in a split window, and builds its content.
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
  public func select(position: Int) {
    let index = position >= 8 ? tabs.count - 1 : position
    if tabs.indices.contains(index) { select(tabs[index].id) }
  }

  /// Selects the next tab, wrapping around.
  public func selectNext() { cycle(by: 1) }

  /// Selects the previous tab, wrapping around.
  public func selectPrevious() { cycle(by: -1) }

  private func cycle(by step: Int) {
    guard !tabs.isEmpty else { return }
    let current = tabs.firstIndex { $0.id == selectedID } ?? 0
    select(tabs[(current + step + tabs.count) % tabs.count].id)
  }

  // MARK: Internals

  func insert(_ tab: AppTab, placement: Placement) {
    if let id = tab.content.discoverableChildID { dismissedSideChats.remove(id) }
    if placement == .endOfStrip || split?.focused == .trailing { split?.trailing.insert(tab.id) }
    let bounds = segment(of: tab, in: tabs)
    let index: Int =
      switch placement {
      case .end, .endOfStrip: bounds.upperBound
      case .afterSelected:
        (tabs.firstIndex { $0.id == selectedID }).map { $0 + 1 } ?? bounds.upperBound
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

  // MARK: Closing

  /// Closes a tab, remembering it for Reopen Closed Tab.
  public func close(_ id: String) {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    if let child = tabs[index].content.discoverableChildID { dismissedSideChats.insert(child) }
    remove(at: index, remember: tabs[index].content != .newTab)
  }

  /// Closes a tab the user asked to close.
  public func requestClose(_ id: String) {
    if case .terminal = tab(id)?.content {
      if closingShell == nil { closingShell = id }
    } else if case .sideChatSession(_, let childID?) = tab(id)?.content, let stopSideChat {
      guard stoppingSideChats.insert(id).inserted else { return }
      Task {
        defer { stoppingSideChats.remove(id) }
        guard await stopSideChat(childID), tab(id)?.content.conversationID == childID else {
          return
        }
        close(id)
      }
    } else {
      close(id)
    }
  }

  /// Closes a confirmed shell tab. Reopen Closed Tab does not offer it: its shell is gone.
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
  public func closeOthers(_ id: String) {
    guard tab(id) != nil else { return }
    requestCloseGroup(tabs.filter { $0.id != id })
    select(id)
  }

  /// Requests closure of all unpinned tabs in this session, keeping its primary chat.
  public func closeAll() { requestCloseGroup(tabs) }

  /// Closes the unpinned tabs to the right of `id`, except the primary chats.
  public func closeToRight(_ id: String) {
    if let index = tabs.firstIndex(where: { $0.id == id }) {
      requestCloseGroup(Array(tabs[(index + 1)...]))
    }
  }

  var bulkClosableIDs: Set<String> {
    Set(tabs.filter { !$0.isPinned && !$0.content.isPrimaryChat }.map(\.id))
  }

  private func requestCloseGroup(_ candidates: [AppTab]) {
    let closable = bulkClosableIDs
    var shells: [String] = []
    for tab in candidates where closable.contains(tab.id) {
      if case .terminal = tab.content { shells.append(tab.id) } else { requestClose(tab.id) }
    }
    guard closingShell == nil, let first = shells.first else { return }
    pendingCloseTabs = shells
    closingShell = first
  }

  func requestedTabs(_ id: String) -> [AppTab] {
    (pendingCloseTabs.isEmpty ? [id] : pendingCloseTabs).compactMap(tab)
  }

  /// Closes every closable tab whose content matches, for example a deleted terminal.
  public func closeAll(where matches: (AppTabContent) -> Bool) {
    for tab in tabs where matches(tab.content) { close(tab.id) }
  }

  /// Removes the sessions' tabs, their primary chats among them, without remembering them.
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

  /// Removes a tab without remembering it, for a tear-off; the other window adopts it.
  public func detach(_ id: String) -> AppTab? {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    let tab = tabs[index]
    remove(at: index, remember: false, retiring: false)
    return tab
  }

  // MARK: Arranging

  /// Pins or unpins a tab.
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

  /// Moves a tab to `index` in the strip (its final position), kept within its pane and pin group.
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
    remaining.insert(contentsOf: block, at: min(max(index, bounds.lowerBound), bounds.upperBound))
    tabs = arranged(remaining)
    if tabs.map(\.id) != before { changed() }
  }

  /// Opens a copy of a tab right after it. A primary chat has no copy.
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

  func remove(at index: Int, remember: Bool, retiring: Bool = true, notify: Bool = true) {
    var tab = tabs.remove(at: index)
    finishRemoteBrowserLaunch(tab.id)
    if retiring {
      tab = retire(tab)
    } else {
      clearRemoteBrowserLaunchError(tab.id)
      previews?.forget(tab.id)
    }
    materialized.remove(tab.id)
    if let layout {
      let remaining = layout.removing(tab.id)
      self.layout = if case .split = remaining { remaining } else { nil }
      if selectedID == tab.id {
        selectedID = remaining.map { $0.focus(retaining: tab.id, from: layout) } ?? tabs.first?.id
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
    previews?.forget(tab.id)
    clearRemoteBrowserLaunchError(tab.id)
    return willClose?(tab) ?? tab
  }

  // MARK: Pane Layout

  var splitLayout: PaneLayout<String>? {
    guard tilingEnabled else { return nil }
    if let layout { return layout }
    guard let state = splitState, let left = state.leadingID, let right = state.trailingID else {
      return nil
    }
    return .split(
      axis: .columns, ratio: PaneLayout<String>.clamped(state.fraction),
      first: .pane(left), second: .pane(right))
  }

  var currentLayout: PaneLayout<String>? {
    tilingEnabled ? (splitLayout ?? selectedID.map { .pane($0) }) : nil
  }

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

  func showTab(_ id: String, inPane target: String) {
    guard id != target, tab(id) != nil, let tree = currentLayout, tree.keys.contains(target) else {
      return
    }
    let next = tree.keys.contains(id) ? tree.swapping(id, target) : tree.replacing(target, with: id)
    setLayout(next, focus: id)
  }

  func hidePane(_ id: String) {
    guard let tree = currentLayout, tree.keys.contains(id), let remaining = tree.removing(id)
    else { return }
    setLayout(remaining, focus: remaining.focus(retaining: selectedID ?? id, from: tree))
  }

  func adjacentPane(to id: String, toward direction: TabPane) -> String? {
    guard let keys = layout?.keys, let index = keys.firstIndex(of: id) else { return nil }
    return keys[(index + (direction == .trailing ? 1 : -1) + keys.count) % keys.count]
  }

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
