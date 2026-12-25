import CoreGraphics
import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import CoreTransferable
  import UniformTypeIdentifiers
#endif
/// Menu bar and keyboard tab commands for the active window.
public struct TabCommandActions {
  /// Opens a new tab.
  public var newTab: @MainActor () -> Void
  /// Closes the selected tab.
  public var closeTab: (@MainActor () -> Void)?
  /// Reopens the most recently closed tab.
  public var reopenClosedTab: (@MainActor () -> Void)?
  /// Selects a tab by 0-based index (8 selects the last tab).
  public var selectTab: @MainActor (Int) -> Void
  /// Selects the next tab.
  public var selectNextTab: (@MainActor () -> Void)?
  /// Selects the previous tab.
  public var selectPreviousTab: (@MainActor () -> Void)?
  /// Pins or unpins the selected tab.
  public var togglePinned: (@MainActor () -> Void)?
  /// Duplicates the selected tab.
  public var duplicateTab: (@MainActor () -> Void)?
  /// Moves the selected tab to a new window.
  public var moveTabToNewWindow: (@MainActor () -> Void)?
  /// Opens the tab overview.
  public var showAllTabs: (@MainActor () -> Void)?
  /// Opens a browser tab.
  public var openBrowser: (@MainActor () -> Void)?
  /// Toggles between chat and terminal mode.
  public var toggleTerminal: (@MainActor () -> Void)?
  /// Open tab count.
  public var count: Int
  /// Whether the window supports split panes.
  public var supportsSplit = false
  /// Whether the window is currently split.
  public var isSplit = false
  /// Whether pane navigation uses numbered tiled layouts.
  public var hasNumberedLayout = false
  /// Splits the selected pane right or down.
  public var splitPane: (@MainActor (TerminalSplitAxis) -> Void)?
  /// Shows or hides the split workspace.
  public var toggleSplit: (@MainActor () -> Void)?
  /// Focuses a split pane.
  public var focusPane: (@MainActor (TabPane) -> Void)?
  /// Moves the selected tab to the other pane.
  public var moveTabToOtherPane: (@MainActor () -> Void)?
  /// Starts a shell in the selected session.
  public var newShell: (@MainActor () -> Void)?
  /// Navigates back in history.
  public var goBack: (@MainActor () -> Void)?
  /// Navigates forward in history.
  public var goForward: (@MainActor () -> Void)?
  /// Handles Close Tab, falling through to Close Window only when no tabs are open.
  @MainActor public func handleCloseTab() -> Bool {
    guard let closeTab else { return count >= 1 }
    closeTab()
    return true
  }
  /// Creates tab command actions.
  public init(
    newTab: @escaping @MainActor () -> Void = {}, closeTab: (@MainActor () -> Void)? = nil,
    reopenClosedTab: (@MainActor () -> Void)? = nil,
    selectTab: @escaping @MainActor (Int) -> Void = { _ in },
    selectNextTab: (@MainActor () -> Void)? = nil,
    selectPreviousTab: (@MainActor () -> Void)? = nil,
    togglePinned: (@MainActor () -> Void)? = nil, duplicateTab: (@MainActor () -> Void)? = nil,
    moveTabToNewWindow: (@MainActor () -> Void)? = nil, showAllTabs: (@MainActor () -> Void)? = nil,
    openBrowser: (@MainActor () -> Void)? = nil, toggleTerminal: (@MainActor () -> Void)? = nil,
    count: Int = 0
  ) {
    (self.newTab, self.closeTab, self.reopenClosedTab) = (newTab, closeTab, reopenClosedTab)
    self.selectTab = selectTab
    (self.selectNextTab, self.selectPreviousTab) = (selectNextTab, selectPreviousTab)
    self.togglePinned = togglePinned
    (self.duplicateTab, self.moveTabToNewWindow) = (duplicateTab, moveTabToNewWindow)
    (self.showAllTabs, self.openBrowser) = (showAllTabs, openBrowser)
    (self.toggleTerminal, self.count) = (toggleTerminal, count)
  }
}
extension NativeViewContext {
  /// Tab commands for the key window.
  public var tabCommands: TabCommandActions? {
    get { self[CmdKey.self] }
    set { self[CmdKey.self] = newValue }
  }
  private enum CmdKey: NativeContextKey { static let defaultValue: TabCommandActions? = nil }
  var pageBack: PageBackAction? {
    get { self[BackKey.self] }
    set { self[BackKey.self] = newValue }
  }
  private enum BackKey: NativeContextKey { static let defaultValue: PageBackAction? = nil }
  var tabDragTracker: TabDragTracker? {
    get { self[TrackerKey.self] }
    set { self[TrackerKey.self] = newValue }
  }
  private enum TrackerKey: NativeContextKey { static let defaultValue: TabDragTracker? = nil }
}
struct PageBackAction {
  let perform: @MainActor () -> Void
  init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
}
extension OmnigentCommands {
  func close(_ acts: TabCommandActions?) -> [WindowMenuCommand] {
    let close = acts?.closeTab ?? ((acts?.count ?? 0) == 0 ? closeWindow : nil)
    return [WindowMenuCommand("Close Tab", AppShortcuts.closeTab, close)]
      + (closeWindow.map { [.init("Close Window", AppShortcuts.closeWindow, $0)] } ?? [])
  }
  static func tabs(_ acts: TabCommandActions?) -> [WindowMenuCommand] {
    let numbered: [WindowMenuCommand] = (0..<9).map { idx in
      let sel: (@MainActor () -> Void)? =
        if let acts, acts.count > (idx == 8 ? 0 : idx) { { acts.selectTab(idx) } } else { nil }
      return .init(
        idx == 8 ? "Select Last Tab" : "Select Tab \(idx + 1)", AppShortcuts.selectTab(idx), sel)
    }
    var items: [WindowMenuCommand] =
      [
        .init("Reopen Closed Tab", AppShortcuts.reopenClosedTab, acts?.reopenClosedTab), .divider,
        .init("Show Next Tab", AppShortcuts.nextTab, acts?.selectNextTab),
        .init("Show Previous Tab", AppShortcuts.previousTab, acts?.selectPreviousTab),
        .init("Show All Tabs", AppShortcuts.showAllTabs, acts?.showAllTabs), .divider,
      ] + numbered + [
        .divider, .init("Show Terminal", AppShortcuts.showTerminal, acts?.toggleTerminal),
        .init("New Shell", AppShortcuts.newShell, acts?.newShell),
        .init("Pin or Unpin Tab", nil, acts?.togglePinned),
        .init("Duplicate Tab", nil, acts?.duplicateTab),
      ]
    if let move = acts?.moveTabToNewWindow {
      items.append(.init("Move Tab to New Window", nil, move))
    }
    if let acts, acts.supportsSplit {
      items.append(
        .init(
          acts.hasNumberedLayout ? "Swap with Next Pane" : "Move Tab to Other Pane", nil,
          acts.moveTabToOtherPane))
    }
    return items
  }
  static func split(_ acts: TabCommandActions?) -> [WindowMenuCommand] {
    guard let acts, acts.supportsSplit else { return [] }
    let splits: [WindowMenuCommand] =
      acts.splitPane.map { act in
        [
          .init("Split Right", nil, { act(.columns) }, symbol: "rectangle.split.2x1"),
          .init("Split Down", nil, { act(.rows) }, symbol: "rectangle.split.1x2"),
        ]
      } ?? []
    let focus: (TabPane) -> (@MainActor () -> Void)? = { pane in
      acts.focusPane.map { act in { @MainActor in act(pane) } }
    }
    let left = acts.hasNumberedLayout ? "Focus Previous Pane" : "Focus Left Pane"
    let right = acts.hasNumberedLayout ? "Focus Next Pane" : "Focus Right Pane"
    return splits + [
      .init(
        acts.isSplit ? "Hide Split View" : "Show Split View", AppShortcuts.toggleSplit,
        acts.toggleSplit), .init(left, AppShortcuts.focusLeftPane, focus(.leading)),
      .init(right, AppShortcuts.focusRightPane, focus(.trailing)),
    ]
  }
}
/// Shared menu entry representation for tab context menus and new-tab menus.
public enum TabMenuEntry {
  /// Leaf command item with title, optional metadata, and handler.
  public struct Item {
    let title: String
    var (subtitle, symbol): (String?, String?) = (nil, nil)
    var (identifier, help): (String?, String?) = (nil, nil)
    var enabled = true
    let run: @MainActor () -> Void
    /// Creates a menu command item.
    public init(
      title: String, symbol: String? = nil, identifier: String? = nil, help: String? = nil,
      enabled: Bool = true, run: @escaping @MainActor () -> Void
    ) {
      (self.title, self.symbol, self.identifier, self.help) = (title, symbol, identifier, help)
      (self.enabled, self.run) = (enabled, run)
    }
  }
  case action(Item)
  case submenu(String, [Self], symbol: String? = nil, identifier: String? = nil)
  case divider
}
struct TabContextMenu {
  let (tab, actions, canCloseToRight): (TabItemState, TabActions, Bool)
  var isSplit = false
  var numberedPanes: [TabItemState] = []
  func commands(copy: CopyAction) -> [TabMenuEntry] {
    var list: [TabMenuEntry] = []
    func add(
      _ title: String, _ sym: String? = nil, id: String? = nil, enabled: Bool = true,
      _ run: @escaping @MainActor () -> Void
    ) {
      list.append(
        .action(.init(title: title, symbol: sym, identifier: id, enabled: enabled, run: run)))
    }
    add(tab.isPinned ? "Unpin Tab" : "Pin Tab", tab.isPinned ? "pin.slash" : "pin") {
      actions.setPinned(tab.id, !tab.isPinned)
    }
    if tab.canDuplicate {
      add("Duplicate Tab", "plus.square.on.square") { actions.duplicate(tab.id) }
    }
    if tab.canRenameSession, let rename = actions.renameSession {
      add("Rename Session\u{2026}", "pencil", id: "tab-menu-rename-session") { rename(tab.id) }
    }
    if let mode = tab.viewMode, let setMode = actions.setViewMode {
      let other: SessionViewMode = mode == .chat ? .terminal : .chat
      add("Show \(other.title)", other.systemImage, id: "tab-menu-view-mode") {
        setMode(tab.id, other)
      }
    }
    if tab.canMoveToNewWindow, let move = actions.moveToNewWindow {
      add("Move Tab to New Window", "macwindow.badge.plus", enabled: tab.isClosable) {
        move(tab.id)
      }
    }
    if let split = actions.splitPane {
      add("Split Right", "rectangle.split.2x1") { split(tab.id, .columns) }
      add("Split Down", "rectangle.split.1x2") { split(tab.id, .rows) }
    }
    if !numberedPanes.isEmpty, let show = actions.showTabInPane {
      let kids: [TabMenuEntry] = numberedPanes.compactMap { dst in
        guard dst.id != tab.id, let num = dst.paneNumber else { return nil }
        return .action(.init(title: "Pane \(num) · \(dst.displayTitle)") { show(tab.id, dst.id) })
      }
      list.append(.submenu(tab.paneNumber == nil ? "Show in Pane" : "Swap with Pane", kids))
    }
    if let move = actions.movePane, let focused = actions.focusedTabID, focused != tab.id {
      let kids: [TabMenuEntry] = TabPaneEdge.allCases.map { edge in
        .action(.init(title: edge.label) { move(tab.id, focused, edge) })
      }
      list.append(.submenu("Move Beside Focused Pane", kids))
    }
    if numberedPanes.isEmpty, let show = actions.showInPane {
      let dst: TabPane = isSplit ? (tab.pane ?? .leading).other : .trailing
      let title = isSplit ? "Move to \(dst.label) Pane" : "Open in Split View"
      add(title, "rectangle.split.2x1", id: isSplit ? "tab-menu-other-pane" : "tab-menu-split") {
        show(tab.id, dst)
      }
    }
    if let link = tab.link {
      add("Copy Link", "link") { copy(link.absoluteString, confirmation: "Link copied") }
    }
    list.append(.divider)
    add("Close Tab", "xmark", enabled: tab.isClosable) { actions.close(tab.id) }
    add("Close Other Tabs", enabled: actions.canCloseGroup(tab.id)) { actions.closeOthers(tab.id) }
    if let close = actions.closeAll {
      add("Close All Tabs", enabled: actions.canCloseGroup(nil), close)
    }
    add("Close Tabs to the Right", enabled: canCloseToRight) { actions.closeToRight(tab.id) }
    return list
  }
}
@Observable final class TabDragTracker {
  static let edgeShare = 0.3
  private(set) var draggedID: String?
  private(set) var draggedPane: TabPane?
  private(set) var location: CGPoint?
  private(set) var section: TabPane?
  @ObservationIgnored var contentFrame: CGRect = .zero
  @ObservationIgnored var tileLayout: PaneLayout<String>?
  @ObservationIgnored var isSplit = false
  var dividerX: CGFloat?
  var tileTarget: TabTileDrop? {
    guard let tileLayout, let loc = location, contentFrame.contains(loc) else { return nil }
    let rel = CGPoint(x: loc.x - contentFrame.minX, y: loc.y - contentFrame.minY)
    guard let drop = TabTileDrop.find(in: tileLayout, size: contentFrame.size, at: rel),
      drop.id != draggedID
    else { return nil }
    return drop
  }
  var target: TabPane? {
    if let section { return section }
    guard tileLayout == nil, let loc = location, contentFrame.width > 0, contentFrame.contains(loc)
    else { return nil }
    if isSplit {
      let pane: TabPane = loc.x < (dividerX ?? contentFrame.midX) ? .leading : .trailing
      return pane == draggedPane ? nil : pane
    }
    let share = (loc.x - contentFrame.minX) / contentFrame.width
    return share < Self.edgeShare ? .leading : (share > 1 - Self.edgeShare ? .trailing : nil)
  }
  func update(id: String, pane: TabPane?, location: CGPoint?, section: TabPane? = nil) {
    if draggedID != id { draggedID = id }
    if draggedPane != pane { draggedPane = pane }
    if self.location != location { self.location = location }
    if self.section != section { self.section = section }
  }
  func end() { (draggedID, draggedPane, location, section) = (nil, nil, nil, nil) }
}
nonisolated enum TabDropPayload {
  static let prefix = "omnigent-tab:"
  static func text(for id: String) -> String { prefix + id }
  static func tabID(in text: String) -> String? {
    text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : nil
  }
}
enum TabMetrics {
  static let height: CGFloat = platformValue(mac: 30, ios: 34)
  static let stripHeight: CGFloat = platformValue(mac: 38, ios: 44)
  static let (pinnedWidth, minWidth, compactMinWidth): (CGFloat, CGFloat, CGFloat) = (38, 140, 96)
  static let (sectionMinWidth, closeSize, touchTarget): (CGFloat, CGFloat, CGFloat) = (180, 20, 44)
  static let (maxWidth, selectedWidth, spacing): (CGFloat, CGFloat, CGFloat) = (224, 200, 2)
  static func pinnedGroupWidth(count: Int) -> CGFloat {
    CGFloat(count) * Self.pinnedWidth + CGFloat(max(0, count - 1)) * Self.spacing
  }
}
#if os(macOS)
  struct TabHoverDetails: Equatable {
    let (title, symbol, context): (String, String, String)
    let details: [String]
    init(_ tab: TabItemState, liveStatus: String?, hasSplit: Bool) {
      let web: [TabKind] = [.browser, .agentBrowser, .remoteBrowser]
      let site = web.contains(tab.kind) ? tab.link?.host(percentEncoded: false) : nil
      (title, symbol) = (tab.displayTitle, tab.kind.systemImage)
      let pane = tab.paneNumber.map { "Pane \($0)" } ?? (hasSplit ? "Outside the split" : nil)
      context = tabJoin([tab.kind.label, pane, tab.isPinned ? "Pinned" : nil], sep: " · ")
      let status = tab.statusDetail ?? liveStatus ?? tab.status.label
      var lines: [String] = []
      for case let line? in [tab.subtitle, site, status, tab.agentControl?.label]
      where !line.isEmpty && line != title && !lines.contains(line) { lines.append(line) }
      details = lines
    }
  }
  final class TabHoverAnchor: MacWindowEventMonitorView {
    var details: TabHoverDetails?
    private var (pending, card): (Task<Void, Never>?, TabHoverCardView?) = (nil, nil)
    private var obs: [any NSObjectProtocol] = []
    override var eventMask: NSEvent.EventTypeMask {
      [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
    }
    override func handleMonitorEvent(_ event: NSEvent) -> NSEvent? {
      if let owner = unsafe window, event.window === owner { dismiss() }
      return event
    }
    override func viewDidMoveToWindow() {
      dismiss()
      super.viewDidMoveToWindow()
      guard let win = unsafe window else { return }
      let onNote: @Sendable (Notification) -> Void = { [weak self] _ in
        MainActor.assumeIsolated { self?.dismiss() }
      }
      obs = [NSWindow.didResignKeyNotification, NSWindow.didResizeNotification].map {
        NotificationCenter.default.addObserver(
          forName: $0, object: win, queue: .main, using: onNote)
      }
      pending = Task { [weak self] in
        if (try? await Task.sleep(for: .milliseconds(600))) != nil { self?.show() }
      }
    }
    private func show() {
      guard let owner = unsafe window?.contentView, let details, !visibleRect.isEmpty else {
        return
      }
      let card = TabHoverCardView(details: details)
      owner.addSubview(card, positioned: .above, relativeTo: nil)
      self.card = card
      position(card, in: owner)
    }
    func updateCard() {
      guard let card, let details, let owner = unsafe card.superview else { return }
      card.show(details)
      position(card, in: owner)
    }
    private func position(_ card: TabHoverCardView, in owner: NSView) {
      card.fit(in: owner.bounds.width)
      let (size, box, lim) = (card.frame.size, convert(bounds, to: owner), owner.bounds)
      let posY = owner.isFlipped ? box.maxY : box.minY - size.height
      let dst = CGRect(
        x: max(lim.minX, min(box.minX, lim.maxX - size.width)),
        y: min(max(posY, lim.minY), lim.maxY - size.height), width: size.width, height: size.height)
      if card.frame != dst { card.frame = dst }
    }
    func dismiss() {
      for item in obs { NotificationCenter.default.removeObserver(item) }
      obs.removeAll()
      pending?.cancel()
      stop()
      tabDrop(&card)
      pending = nil
    }
  }
#else
  nonisolated struct TabReorderDrag: Codable, Transferable {
    let scope: UUID
    let tab: String
    static var transferRepresentation: some TransferRepresentation {
      CodableRepresentation(contentType: UTType(exportedAs: "ai.omnigent.tab-overview-card"))
        .visibility(.ownProcess)
      ProxyRepresentation(exporting: { (drag: Self) in TabDropPayload.text(for: drag.tab) })
        .visibility(.ownProcess)
    }
    static func source(in items: [Self], scope: UUID) -> String? {
      items.count == 1 && items[0].scope == scope ? items[0].tab : nil
    }
  }
#endif
