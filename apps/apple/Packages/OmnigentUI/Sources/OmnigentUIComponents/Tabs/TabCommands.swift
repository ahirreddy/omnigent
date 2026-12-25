import CoreGraphics
import Foundation
public import Observation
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
    if let closeTab {
      closeTab()
      return true
    }
    return count >= 1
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
    self.newTab = newTab
    self.closeTab = closeTab
    self.reopenClosedTab = reopenClosedTab
    self.selectTab = selectTab
    self.selectNextTab = selectNextTab
    self.selectPreviousTab = selectPreviousTab
    self.togglePinned = togglePinned
    self.duplicateTab = duplicateTab
    self.moveTabToNewWindow = moveTabToNewWindow
    self.showAllTabs = showAllTabs
    self.openBrowser = openBrowser
    self.toggleTerminal = toggleTerminal
    self.count = count
  }
}

extension NativeViewContext {
  /// Tab commands for the key window.
  public var tabCommands: TabCommandActions? {
    get { self[TabCommandsOption.self] }
    set { self[TabCommandsOption.self] = newValue }
  }
  private enum TabCommandsOption: NativeContextKey {
    static let defaultValue: TabCommandActions? = nil
  }

  /// Page-local Back action consulted before window history.
  public var pageBack: PageBackAction? {
    get { self[PageBackOption.self] }
    set { self[PageBackOption.self] = newValue }
  }
  private enum PageBackOption: NativeContextKey { static let defaultValue: PageBackAction? = nil }

  /// Shared tracker for tab strip drags and workspace pane drop targets.
  public var tabDragTracker: TabDragTracker? {
    get { self[TrackerKey.self] }
    set { self[TrackerKey.self] = newValue }
  }
  private enum TrackerKey: NativeContextKey { static let defaultValue: TabDragTracker? = nil }
}

/// Page-local Back navigation action.
public struct PageBackAction {
  /// Performs Back navigation within the current page.
  public let perform: @MainActor () -> Void

  /// Creates a page-local Back action.
  public init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
}

extension OmnigentCommands {
  func close(_ actions: TabCommandActions?) -> [WindowMenuCommand] {
    let close = actions?.closeTab ?? ((actions?.count ?? 0) == 0 ? closeWindow : nil)
    var items = [WindowMenuCommand("Close Tab", AppShortcuts.closeTab, close)]
    if let closeWindow {
      items.append(.init("Close Window", AppShortcuts.closeWindow, closeWindow))
    }
    return items
  }

  static func tabs(_ actions: TabCommandActions?) -> [WindowMenuCommand] {
    var items: [WindowMenuCommand] = [
      .init("Reopen Closed Tab", AppShortcuts.reopenClosedTab, actions?.reopenClosedTab),
      .divider,
      .init("Show Next Tab", AppShortcuts.nextTab, actions?.selectNextTab),
      .init("Show Previous Tab", AppShortcuts.previousTab, actions?.selectPreviousTab),
      .init("Show All Tabs", AppShortcuts.showAllTabs, actions?.showAllTabs),
      .divider,
    ]
    for index in 0..<9 {
      let title = index == 8 ? "Select Last Tab" : "Select Tab \(index + 1)"
      var select: (@MainActor () -> Void)?
      if let actions, actions.count > (index == 8 ? 0 : index) {
        select = { actions.selectTab(index) }
      }
      items.append(.init(title, AppShortcuts.selectTab(index), select))
    }
    items += [
      .divider,
      .init("Show Terminal", AppShortcuts.showTerminal, actions?.toggleTerminal),
      .init("New Shell", AppShortcuts.newShell, actions?.newShell),
      .init("Pin or Unpin Tab", nil, actions?.togglePinned),
      .init("Duplicate Tab", nil, actions?.duplicateTab),
    ]
    if let move = actions?.moveTabToNewWindow {
      items.append(.init("Move Tab to New Window", nil, move))
    }
    if let actions, actions.supportsSplit {
      let title = actions.hasNumberedLayout ? "Swap with Next Pane" : "Move Tab to Other Pane"
      items.append(.init(title, nil, actions.moveTabToOtherPane))
    }
    return items
  }

  static func split(_ actions: TabCommandActions?) -> [WindowMenuCommand] {
    guard let actions, actions.supportsSplit else { return [] }
    var items: [WindowMenuCommand] = []
    if let split = actions.splitPane {
      items.append(.init("Split Right", nil, { split(.columns) }, symbol: "rectangle.split.2x1"))
      items.append(.init("Split Down", nil, { split(.rows) }, symbol: "rectangle.split.1x2"))
    }
    func focus(_ pane: TabPane) -> (@MainActor () -> Void)? {
      guard let focus = actions.focusPane else { return nil }
      return { focus(pane) }
    }
    return items + [
      .init(
        actions.isSplit ? "Hide Split View" : "Show Split View", AppShortcuts.toggleSplit,
        actions.toggleSplit),
      .init(
        actions.hasNumberedLayout ? "Focus Previous Pane" : "Focus Left Pane",
        AppShortcuts.focusLeftPane, focus(.leading)),
      .init(
        actions.hasNumberedLayout ? "Focus Next Pane" : "Focus Right Pane",
        AppShortcuts.focusRightPane, focus(.trailing)),
    ]
  }
}

/// Shared menu entry representation for tab context menus and new-tab menus.
public enum TabMenuEntry {
  /// Leaf command item with title, optional metadata, and handler.
  public struct Item {
    let title: String
    var subtitle: String?
    var symbol: String?
    var identifier: String?
    var help: String?
    var enabled = true
    let run: @MainActor () -> Void

    /// Creates a menu command item.
    public init(
      title: String, symbol: String? = nil, identifier: String? = nil, help: String? = nil,
      enabled: Bool = true, run: @escaping @MainActor () -> Void
    ) {
      self.title = title
      self.symbol = symbol
      self.identifier = identifier
      self.help = help
      self.enabled = enabled
      self.run = run
    }
  }

  case action(Item)
  case submenu(String, [Self], symbol: String? = nil, identifier: String? = nil)
  case divider
}

extension TabContextMenu {
  func commands(copy: CopyAction) -> [TabMenuEntry] {
    var entries: [TabMenuEntry] = [
      .action(
        .init(
          title: tab.isPinned ? "Unpin Tab" : "Pin Tab", symbol: tab.isPinned ? "pin.slash" : "pin"
        ) {
          actions.setPinned(tab.id, !tab.isPinned)
        })
    ]
    if tab.canDuplicate {
      entries.append(
        .action(
          .init(title: "Duplicate Tab", symbol: "plus.square.on.square") {
            actions.duplicate(tab.id)
          }))
    }
    if tab.canRenameSession, let rename = actions.renameSession {
      entries.append(
        .action(
          .init(
            title: "Rename Session\u{2026}", symbol: "pencil", identifier: "tab-menu-rename-session"
          ) {
            rename(tab.id)
          }))
    }
    if let mode = tab.viewMode, let setMode = actions.setViewMode {
      let other: SessionViewMode = mode == .chat ? .terminal : .chat
      entries.append(
        .action(
          .init(
            title: "Show \(other.title)", symbol: other.systemImage,
            identifier: "tab-menu-view-mode"
          ) {
            setMode(tab.id, other)
          }))
    }
    if tab.canMoveToNewWindow, let move = actions.moveToNewWindow {
      entries.append(
        .action(
          .init(
            title: "Move Tab to New Window", symbol: "macwindow.badge.plus", enabled: tab.isClosable
          ) {
            move(tab.id)
          }))
    }
    entries += panes
    if let link = tab.link {
      entries.append(
        .action(
          .init(title: "Copy Link", symbol: "link") {
            copy(link.absoluteString, confirmation: "Link copied")
          }))
    }
    return entries + closeCommands
  }

  private var closeCommands: [TabMenuEntry] {
    var entries: [TabMenuEntry] = [
      .divider,
      .action(
        .init(title: "Close Tab", symbol: "xmark", enabled: tab.isClosable) {
          actions.close(tab.id)
        }),
      .action(
        .init(title: "Close Other Tabs", enabled: actions.canCloseGroup(tab.id)) {
          actions.closeOthers(tab.id)
        }),
    ]
    if let close = actions.closeAll {
      entries.append(
        .action(.init(title: "Close All Tabs", enabled: actions.canCloseGroup(nil), run: close)))
    }
    entries.append(
      .action(
        .init(title: "Close Tabs to the Right", enabled: canCloseToRight) {
          actions.closeToRight(tab.id)
        }))
    return entries
  }

  private var panes: [TabMenuEntry] {
    var entries: [TabMenuEntry] = []
    if let split = actions.splitPane {
      entries += [
        .action(
          .init(title: "Split Right", symbol: "rectangle.split.2x1") { split(tab.id, .columns) }),
        .action(.init(title: "Split Down", symbol: "rectangle.split.1x2") { split(tab.id, .rows) }),
      ]
    }
    if !numberedPanes.isEmpty, let show = actions.showTabInPane {
      let children: [TabMenuEntry] = numberedPanes.compactMap { target in
        guard target.id != tab.id, let number = target.paneNumber else { return nil }
        return .action(
          .init(title: "Pane \(number) · \(target.displayTitle)") { show(tab.id, target.id) })
      }
      entries.append(.submenu(tab.paneNumber == nil ? "Show in Pane" : "Swap with Pane", children))
    }
    if let move = actions.movePane, let focused = actions.focusedTabID, focused != tab.id {
      entries.append(
        .submenu(
          "Move Beside Focused Pane",
          TabPaneEdge.allCases.map { edge in
            .action(.init(title: edge.label) { move(tab.id, focused, edge) })
          }))
    }
    if numberedPanes.isEmpty, let show = actions.showInPane {
      let target: TabPane = isSplit ? (tab.pane ?? .leading).other : .trailing
      entries.append(
        .action(
          .init(
            title: isSplit ? "Move to \(target.label) Pane" : "Open in Split View",
            symbol: "rectangle.split.2x1",
            identifier: isSplit ? "tab-menu-other-pane" : "tab-menu-split"
          ) { show(tab.id, target) }))
    }
    return entries
  }
}

/// Tracks a tab dragged out of the strip for pane drop previews.
@Observable
public final class TabDragTracker {
  static let edgeShare = 0.3

  /// Dragged tab identifier while over the content area.
  public private(set) var draggedID: String?
  private(set) var draggedPane: TabPane?
  private(set) var location: CGPoint?
  private(set) var section: TabPane?
  @ObservationIgnored var contentFrame: CGRect = .zero
  @ObservationIgnored var tileLayout: PaneLayout<String>?
  @ObservationIgnored var isSplit = false
  var dividerX: CGFloat?

  /// Creates a tab drag tracker.
  public init() {}

  var tileTarget: TabTileDrop? {
    guard let tileLayout, let location, contentFrame.contains(location),
      let drop = TabTileDrop.find(
        in: tileLayout, size: contentFrame.size,
        at: CGPoint(x: location.x - contentFrame.minX, y: location.y - contentFrame.minY)),
      drop.id != draggedID
    else { return nil }
    return drop
  }

  /// Target pane for releasing the dragged tab, if any.
  public var target: TabPane? {
    if let section { return section }
    guard tileLayout == nil, let location, contentFrame.width > 0, contentFrame.contains(location)
    else {
      return nil
    }
    if isSplit {
      let pane: TabPane = location.x < (dividerX ?? contentFrame.midX) ? .leading : .trailing
      return pane == draggedPane ? nil : pane
    }
    let share = (location.x - contentFrame.minX) / contentFrame.width
    if share < Self.edgeShare { return .leading }
    return share > 1 - Self.edgeShare ? .trailing : nil
  }

  func update(id: String, pane: TabPane?, location: CGPoint?, section: TabPane? = nil) {
    if draggedID != id { draggedID = id }
    if draggedPane != pane { draggedPane = pane }
    if self.location != location { self.location = location }
    if self.section != section { self.section = section }
  }

  func end() {
    draggedID = nil
    draggedPane = nil
    location = nil
    section = nil
  }
}

nonisolated enum TabDropPayload {
  static let prefix = "omnigent-tab:"
  static func text(for id: String) -> String { prefix + id }
  static func tabID(in text: String) -> String? {
    text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : nil
  }
}

enum TabMetrics {
  static let height: CGFloat = TabPlatform.tabBarHeight
  static let stripHeight: CGFloat = TabPlatform.tabStripHeight
  static let pinnedWidth: CGFloat = 38
  static let minWidth: CGFloat = 140
  static let compactMinWidth: CGFloat = 96
  static let sectionMinWidth: CGFloat = 180
  static let closeSize: CGFloat = 20
  static let touchTarget: CGFloat = 44
  static let maxWidth: CGFloat = 224
  static let selectedWidth: CGFloat = 200
  static let spacing: CGFloat = 2

  static func pinnedGroupWidth(count: Int) -> CGFloat {
    CGFloat(count) * Self.pinnedWidth + CGFloat(max(0, count - 1)) * Self.spacing
  }
}

enum TabItemView {
  static func help(_ tab: TabItemState, liveStatus: String?) -> String {
    var parts = [tab.displayTitle]
    if let number = tab.paneNumber { parts.append("Pane \(number)") }
    if let subtitle = tab.subtitle { parts.append(subtitle) }
    if let status = tab.statusDetail ?? liveStatus ?? tab.status.label { parts.append(status) }
    return parts.joined(separator: " \u{00B7} ")
  }

  static func accessibilityLabel(_ tab: TabItemState) -> String {
    var parts = [tab.displayTitle]
    if let number = tab.paneNumber { parts.insert("Pane \(number)", at: 0) }
    if let agent = tab.agentControl { parts.append(agent.label) }
    return parts.joined(separator: ", ")
  }

  static func accessibilityValue(_ tab: TabItemState, isVisibleInOtherPane: Bool) -> String {
    var parts = [tab.kind.label]
    if tab.paneNumber == nil, let pane = tab.pane { parts.append("\(pane.label) pane") }
    if isVisibleInOtherPane { parts.append("Shown") }
    if let status = tab.status.label { parts.append(status) }
    if tab.isPinned { parts.append("Pinned") }
    if tab.isReadOnly { parts.append("Read only") }
    if tab.isPlayingAudio { parts.append("Playing audio") }
    return parts.joined(separator: ", ")
  }
}

struct TabContextMenu {
  let tab: TabItemState
  let actions: TabActions
  let canCloseToRight: Bool
  var isSplit = false
  var numberedPanes: [TabItemState] = []
}

#if os(macOS)
  struct TabHoverDetails: Equatable {
    let title: String
    let symbol: String
    let context: String
    let details: [String]

    init(_ tab: TabItemState, liveStatus: String?, hasSplit: Bool) {
      title = tab.displayTitle
      symbol = tab.kind.systemImage
      var context = [tab.kind.label]
      if let number = tab.paneNumber {
        context.append("Pane \(number)")
      } else if hasSplit {
        context.append("Outside the split")
      }
      if tab.isPinned { context.append("Pinned") }
      self.context = context.joined(separator: " · ")
      let site =
        [.browser, .agentBrowser, .remoteBrowser].contains(tab.kind)
        ? tab.link?.host(percentEncoded: false) : nil
      var lines: [String] = []
      for case let line? in [
        tab.subtitle, site, tab.statusDetail ?? liveStatus ?? tab.status.label,
        tab.agentControl?.label,
      ] where !line.isEmpty && line != title && !lines.contains(line) { lines.append(line) }
      details = lines
    }
  }

  enum TabHoverCard {
    final class Anchor: NSView {
      var details: TabHoverDetails?
      private var pending: Task<Void, Never>?
      private var card: Card?
      private var monitor: Any?
      private var observations: [any NSObjectProtocol] = []

      override func hitTest(_ point: NSPoint) -> NSView? { nil }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        dismiss()
        guard let ownerWindow = unsafe window else { return }
        let dismissForNotification: @Sendable (Notification) -> Void = { [weak self] _ in
          MainActor.assumeIsolated { self?.dismiss() }
        }
        for name in [NSWindow.didResignKeyNotification, NSWindow.didResizeNotification] {
          observations.append(
            NotificationCenter.default.addObserver(
              forName: name, object: ownerWindow, queue: .main, using: dismissForNotification))
        }
        pending = Task { [weak self] in
          guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
          self?.show()
        }
        monitor = NSEvent.addLocalMonitorForEvents(
          matching: [
            .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel,
            .keyDown,
          ]
        ) { [weak self] event in
          if let self, let owner = unsafe self.window, event.window === owner { dismiss() }
          return event
        }
      }

      private func show() {
        guard let owner = unsafe window?.contentView, let details, !visibleRect.isEmpty else {
          return
        }
        let card = Card(details: details)
        owner.addSubview(card, positioned: .above, relativeTo: nil)
        self.card = card
        position(card, in: owner)
      }

      func updateCard() {
        guard let card, let details, let owner = unsafe card.superview else { return }
        card.show(details)
        position(card, in: owner)
      }

      private func position(_ card: Card, in owner: NSView) {
        card.fit(in: owner.bounds.width)
        let size = card.frame.size
        let anchor = convert(bounds, to: owner)
        let bounds = owner.bounds
        let originX = min(anchor.minX, bounds.maxX - size.width)
        let originY = owner.isFlipped ? anchor.maxY : anchor.minY - size.height
        let frame = CGRect(
          x: max(bounds.minX, originX),
          y: min(max(originY, bounds.minY), bounds.maxY - size.height),
          width: size.width, height: size.height)
        if card.frame != frame { card.frame = frame }
      }

      func dismiss() {
        for observation in observations { NotificationCenter.default.removeObserver(observation) }
        observations.removeAll()
        pending?.cancel()
        pending = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        card?.removeFromSuperview()
        card = nil
      }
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
      guard items.count == 1, let item = items.first, item.scope == scope else { return nil }
      return item.tab
    }
  }
#endif
