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

/// What the key window's tabs can do from the menu bar and the keyboard. A `nil` action disables its item.
public struct TabCommandActions {
  /// New tab (Command-T).
  public var newTab: @MainActor () -> Void
  /// Close the selected tab (Command-W); `nil` when the window has no tab.
  public var closeTab: (@MainActor () -> Void)?
  /// Reopen the last closed tab (Shift-Command-T).
  public var reopenClosedTab: (@MainActor () -> Void)?
  /// Select the tab at a position, 0-based; 8 selects the last tab (Command-1 through 9).
  public var selectTab: @MainActor (Int) -> Void
  /// The next tab, wrapping (Control-Tab).
  public var selectNextTab: (@MainActor () -> Void)?
  /// The previous tab, wrapping (Control-Shift-Tab).
  public var selectPreviousTab: (@MainActor () -> Void)?
  /// Pin or unpin the selected tab.
  public var togglePinned: (@MainActor () -> Void)?
  /// Duplicate the selected tab.
  public var duplicateTab: (@MainActor () -> Void)?
  /// Move the selected tab to a new window.
  public var moveTabToNewWindow: (@MainActor () -> Void)?
  /// Show every tab in a list (Shift-Command-\\).
  public var showAllTabs: (@MainActor () -> Void)?
  /// Open a browser tab (Option-Command-B).
  public var openBrowser: (@MainActor () -> Void)?
  /// Show the selected session's terminal, or back to its chat (Control-`).
  public var toggleTerminal: (@MainActor () -> Void)?
  /// How many tabs are open, for enabling Command-1 through 9.
  public var count: Int
  /// Whether the window can split; the split items are hidden when it cannot (compact widths).
  public var supportsSplit = false
  /// Whether the window is split, for the toggle's title.
  public var isSplit = false
  /// Whether pane navigation follows the numbers in a tiled layout.
  public var hasNumberedLayout = false
  /// Split the selected pane right or down.
  public var splitPane: (@MainActor (TerminalSplitAxis) -> Void)?
  /// Show or hide the split workspace.
  public var toggleSplit: (@MainActor () -> Void)?
  /// Focus a pane (Option-Command-Left and Right Arrow); `nil` when the window is not split.
  public var focusPane: (@MainActor (TabPane) -> Void)?
  /// Move the selected tab to the other pane, splitting the window when it is not.
  public var moveTabToOtherPane: (@MainActor () -> Void)?
  /// Start a shell in the selected session and show it (Option-Command-T).
  public var newShell: (@MainActor () -> Void)?
  /// The page shown before this one, or a browser tab's previous page (Command-[).
  public var goBack: (@MainActor () -> Void)?
  /// The page Back left, or a browser tab's next page (Command-]).
  public var goForward: (@MainActor () -> Void)?

  /// Handles Close Tab, including a protected selection. An empty window may handle Close itself.
  @MainActor public func handleCloseTab() -> Bool {
    if let closeTab {
      closeTab()
      return true
    }
    return count >= 1
  }

  /// Creates the actions.
  /// - Parameters:
  ///   - newTab: New tab.
  ///   - closeTab: Close tab.
  ///   - reopenClosedTab: Reopen closed tab.
  ///   - selectTab: Select by position.
  ///   - selectNextTab: Next tab.
  ///   - selectPreviousTab: Previous tab.
  ///   - togglePinned: Pin or unpin.
  ///   - duplicateTab: Duplicate.
  ///   - moveTabToNewWindow: Tear off.
  ///   - showAllTabs: The overview.
  ///   - openBrowser: Browser tab.
  ///   - toggleTerminal: Terminal and chat.
  ///   - count: Open tabs.
  public init(
    newTab: @escaping @MainActor () -> Void = {}, closeTab: (@MainActor () -> Void)? = nil,
    reopenClosedTab: (@MainActor () -> Void)? = nil,
    selectTab: @escaping @MainActor (Int) -> Void = { _ in },
    selectNextTab: (@MainActor () -> Void)? = nil,
    selectPreviousTab: (@MainActor () -> Void)? = nil,
    togglePinned: (@MainActor () -> Void)? = nil, duplicateTab: (@MainActor () -> Void)? = nil,
    moveTabToNewWindow: (@MainActor () -> Void)? = nil,
    showAllTabs: (@MainActor () -> Void)? = nil, openBrowser: (@MainActor () -> Void)? = nil,
    toggleTerminal: (@MainActor () -> Void)? = nil, count: Int = 0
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
  /// The key window's tab commands.
  public var tabCommands: TabCommandActions? {
    get { self[TabCommandsOption.self] }
    set { self[TabCommandsOption.self] = newValue }
  }

  private enum TabCommandsOption: NativeContextKey {
    static let defaultValue: TabCommandActions? = nil
  }
  /// A page's own Back, such as an automation's page returning to the list; Back takes it
  /// before the window's history.
  public var pageBack: PageBackAction? {
    get { self[PageBackOption.self] }
    set { self[PageBackOption.self] = newValue }
  }

  private enum PageBackOption: NativeContextKey {
    static let defaultValue: PageBackAction? = nil
  }
}

/// What a page's own Back does (see ``NativeViewContext/pageBack``).
public struct PageBackAction {
  /// Goes back within the page.
  public let perform: @MainActor () -> Void

  /// Creates the action.
  /// - Parameter perform: Goes back within the page.
  public init(_ perform: @escaping @MainActor () -> Void) {
    self.perform = perform
  }
}

extension OmnigentCommands {
  /// The primary chat cannot close. Command-W only falls through to the window when it has no tabs.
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
      let canSelect = (actions?.count ?? 0) > (index == 8 ? 0 : index)
      let select: (@MainActor () -> Void)?
      if let actions, canSelect {
        select = { actions.selectTab(index) }
      } else {
        select = nil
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
    let previous = actions.hasNumberedLayout ? "Focus Previous Pane" : "Focus Left Pane"
    let next = actions.hasNumberedLayout ? "Focus Next Pane" : "Focus Right Pane"
    func focus(_ pane: TabPane) -> (@MainActor () -> Void)? {
      guard let focus = actions.focusPane else { return nil }
      return { focus(pane) }
    }
    return items + [
      .init(
        actions.isSplit ? "Hide Split View" : "Show Split View", AppShortcuts.toggleSplit,
        actions.toggleSplit),
      .init(previous, AppShortcuts.focusLeftPane, focus(.leading)),
      .init(next, AppShortcuts.focusRightPane, focus(.trailing)),
    ]
  }
}

// MARK: - TabContextMenuItems

/// The strip and the touch overview resolve the same menu commands for each tab.
public enum TabMenuEntry {
  /// A command and its current availability in the tab menu.
  public struct Item {
    let title: String
    var subtitle: String?
    var symbol: String?
    var identifier: String?
    var help: String?
    var enabled = true
    let run: @MainActor () -> Void

    /// Creates a menu command with an optional symbol and help text.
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
          ) { rename(tab.id) }))
    }
    if let mode = tab.viewMode, let setMode = actions.setViewMode {
      let other: SessionViewMode = mode == .chat ? .terminal : .chat
      entries.append(
        .action(
          .init(
            title: "Show \(other.title)", symbol: other.systemImage,
            identifier: "tab-menu-view-mode"
          ) { setMode(tab.id, other) }))
    }
    if tab.canMoveToNewWindow, let move = actions.moveToNewWindow {
      entries.append(
        .action(
          .init(
            title: "Move Tab to New Window", symbol: "macwindow.badge.plus", enabled: tab.isClosable
          ) { move(tab.id) }))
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
          ) {
            show(tab.id, target)
          }))
    }
    return entries
  }
}

// MARK: - TabDragTracker

extension NativeViewContext {
  /// The window’s shared tracker for strip drags and workspace drop targets.
  public var tabDragTracker: TabDragTracker? {
    get { self[TrackerKey.self] }
    set { self[TrackerKey.self] = newValue }
  }

  private enum TrackerKey: NativeContextKey {
    static let defaultValue: TabDragTracker? = nil
  }
}

/// Tracks a tab dragged out of the strip so the content can preview and take the drop. The
/// shell puts one in the environment; the strip reports the pointer, the split view its frame.
@Observable
public final class TabDragTracker {
  /// How much of each side of a single pane is a drop target that splits the window.
  static let edgeShare = 0.3

  /// The dragged tab, while it is over the content.
  public private(set) var draggedID: String?
  /// Its pane in a split window.
  private(set) var draggedPane: TabPane?
  /// The pointer, in global coordinates, while it is below the strip.
  private(set) var location: CGPoint?
  /// The other pane, while the tab is over that pane's section of the strip.
  private(set) var section: TabPane?
  /// The content area, in global coordinates.
  @ObservationIgnored var contentFrame: CGRect = .zero
  @ObservationIgnored var tileLayout: PaneLayout<String>?
  var tileTarget: TabTileDrop? {
    guard let tileLayout, let location, contentFrame.contains(location),
      let drop = TabTileDrop.find(
        in: tileLayout, size: contentFrame.size,
        at: CGPoint(x: location.x - contentFrame.minX, y: location.y - contentFrame.minY)),
      drop.id != draggedID
    else { return nil }
    return drop
  }
  /// The content shows two panes.
  @ObservationIgnored var isSplit = false
  /// Where the panes' divider is, in global coordinates, so the strip's sections line up.
  var dividerX: CGFloat?

  /// Creates a tracker.
  public init() {}

  /// The pane a release would show the dragged tab in. In a split it is the other pane, under
  /// the pointer or under the strip section the tab is over; else either edge of the content.
  public var target: TabPane? {
    if let section { return section }
    guard tileLayout == nil else { return nil }
    guard let location, contentFrame.width > 0, contentFrame.contains(location) else {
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

  /// The drag moved.
  /// - Parameters:
  ///   - id: The tab.
  ///   - pane: Its pane, in a split window.
  ///   - location: The pointer in global coordinates, or `nil` while it is over the strip.
  ///   - section: The other pane, while the pointer is over that pane's section of the strip.
  func update(id: String, pane: TabPane?, location: CGPoint?, section: TabPane? = nil) {
    if draggedID != id { draggedID = id }
    if draggedPane != pane { draggedPane = pane }
    if self.location != location { self.location = location }
    if self.section != section { self.section = section }
  }

  /// The drag ended.
  func end() {
    draggedID = nil
    draggedPane = nil
    location = nil
    section = nil
  }
}

/// The text a tab drags as on iPad, so only a tab from this app's strip drops into a pane.
nonisolated enum TabDropPayload {
  static let prefix = "omnigent-tab:"

  static func text(for id: String) -> String { prefix + id }

  static func tabID(in text: String) -> String? {
    text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : nil
  }
}

#if os(iOS)

  /// Only one strip or overview accepts a reorder, even when two windows show the same session.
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

// MARK: - TabHoverCard

extension TabItemView {
  /// The selected tab includes the live session status in its tooltip.
  static func help(_ tab: TabItemState, liveStatus: String?) -> String {
    var parts = [tab.displayTitle]
    if let number = tab.paneNumber { parts.append("Pane \(number)") }
    if let subtitle = tab.subtitle { parts.append(subtitle) }
    if let status = tab.statusDetail ?? liveStatus ?? tab.status.label { parts.append(status) }
    return parts.joined(separator: " \u{00B7} ")
  }
}

#if os(macOS)

  /// The strip's pointer preview. Only metadata already available to the tab is displayed.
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
      var lines: [String] = []
      var site: String?
      if [.browser, .agentBrowser, .remoteBrowser].contains(tab.kind) {
        site = tab.link?.host(percentEncoded: false)
      }
      for case let line? in [
        tab.subtitle, site, tab.statusDetail ?? liveStatus ?? tab.status.label,
        tab.agentControl?.label,
      ] where !line.isEmpty && line != title && !lines.contains(line) {
        lines.append(line)
      }
      details = lines
    }
  }

  /// An anchored preview in the content of the tab's existing window, outside the toolbar.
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
          do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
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
#endif

// MARK: - TabItemView

enum TabMetrics {
  #if os(macOS)
    static let height: CGFloat = 30
    static let stripHeight: CGFloat = 38
  #else
    static let height: CGFloat = 34
    static let stripHeight: CGFloat = 44
  #endif
  static let pinnedWidth: CGFloat = 38

  static func pinnedGroupWidth(count: Int) -> CGFloat {
    CGFloat(count) * Self.pinnedWidth + CGFloat(max(0, count - 1)) * Self.spacing
  }

  /// A background tab's narrowest: its icon, a status mark and about fourteen characters. Below
  /// this the strip scrolls.
  static let minWidth: CGFloat = 140
  /// Room for an icon and a short title in the phone navigation bar.
  static let compactMinWidth: CGFloat = 96
  /// A split strip section's narrowest, so the pane's tab keeps a readable title.
  static let sectionMinWidth: CGFloat = 180
  /// The close button's glyph frame: the Mac's 20 pt minimum. Touch extends its hit area to
  /// ``touchTarget`` without changing the layout.
  static let closeSize: CGFloat = 20
  /// The smallest touch target (HIG).
  static let touchTarget: CGFloat = 44
  static let maxWidth: CGFloat = 224
  /// The selected tab's width once the others shrink below it.
  static let selectedWidth: CGFloat = 200
  static let spacing: CGFloat = 2
}

/// Accessibility metadata shared by the desktop and touch controls.
enum TabItemView {
  /// The tab's name for VoiceOver: its title, then the agent's badge, so the badge is heard
  /// with the tab.
  /// - Parameter tab: The tab.
  /// - Returns: The text.
  static func accessibilityLabel(_ tab: TabItemState) -> String {
    var parts = [tab.displayTitle]
    if let number = tab.paneNumber { parts.insert("Pane \(number)", at: 0) }
    if let agent = tab.agentControl { parts.append(agent.label) }
    return parts.joined(separator: ", ")
  }

  /// What VoiceOver reads after the title.
  /// - Parameters:
  ///   - tab: The tab.
  ///   - isVisibleInOtherPane: The split window's other pane shows it.
  /// - Returns: The text.
  static func accessibilityValue(_ tab: TabItemState, isVisibleInOtherPane: Bool) -> String {
    var parts = [tab.kind.label]
    if tab.paneNumber == nil, let pane = tab.pane {
      parts.append("\(pane.label) pane")
    }
    if isVisibleInOtherPane { parts.append("Shown") }
    if let status = tab.status.label { parts.append(status) }
    if tab.isPinned { parts.append("Pinned") }
    if tab.isReadOnly { parts.append("Read only") }
    if tab.isPlayingAudio { parts.append("Playing audio") }
    return parts.joined(separator: ", ")
  }
}

/// Pin, Duplicate, Move to New Window, the split view, Copy Link and the Close commands. A tab
/// that cannot close keeps the items, disabled, as menus do on the Mac.
struct TabContextMenu {
  let tab: TabItemState
  let actions: TabActions
  let canCloseToRight: Bool
  var isSplit = false
  var numberedPanes: [TabItemState] = []
}
