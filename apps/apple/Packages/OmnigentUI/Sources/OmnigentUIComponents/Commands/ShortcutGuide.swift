import CoreGraphics
public import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// One line of the Keyboard Shortcuts sheet.
nonisolated public struct ShortcutRow: Hashable, Sendable, Identifiable {
  /// What the keys do.
  public var title: String
  /// The keys, as the menu bar writes them.
  public var keys: String
  /// The title, unique within a group.
  public var id: String { title }

  /// Creates a shortcut row.
  public init(_ title: String, _ keys: String) {
    self.title = title
    self.keys = keys
  }
}

/// A titled section of the Keyboard Shortcuts sheet.
nonisolated public struct ShortcutGroup: Hashable, Sendable, Identifiable {
  /// The section title.
  public var title: String
  /// When the shortcuts apply, shown after the title.
  public var note: String?
  /// The rows.
  public var rows: [ShortcutRow]
  /// The title.
  public var id: String { title }
}

/// The Keyboard Shortcuts sheet's content, grouped as the web's dialog is and built from
/// ``AppShortcuts``.
enum ShortcutGuide {
  /// Returns shortcut groups for a platform, send preference, and active server capabilities.
  static func groups(
    submitWithCommandReturn: Bool, isMac: Bool, nestedAgents: Bool = false,
    terminalSplit: Bool = false, quickPick: Bool = false
  ) -> [ShortcutGroup] {
    [
      general(nestedAgents: nestedAgents),
      chats(submitWithCommandReturn: submitWithCommandReturn || !isMac),
      ShortcutGroup(
        title: "Navigation",
        rows: [
          row("Go back", AppShortcuts.goBack),
          row("Go forward", AppShortcuts.goForward),
          row("Previous session", AppShortcuts.previousSession),
          row("Next session", AppShortcuts.nextSession),
          ShortcutRow(
            "Jump to a sidebar session (1–10)",
            "\(AppShortcuts.text(AppShortcuts.sidebarSession(0)))–9 / "
              + AppShortcuts.text(AppShortcuts.sidebarSession(9))),
        ]
          + (isMac
            ? [
              ShortcutRow(
                "Switch recent sessions",
                keys(AppShortcuts.recentSessions, AppShortcuts.recentSessionsBack)
                  + (quickPick ? " / ⌃] / ⌃[" : ""))
            ] : [])),
      view(isMac: isMac),
      tabs,
      panes(terminalSplit: terminalSplit),
      ShortcutGroup(
        title: "Inbox", note: "when the list has focus",
        rows: [
          ShortcutRow("Next / previous item", "J / K or ↓ / ↑"),
          ShortcutRow("Open session", "Return"),
          ShortcutRow("Approve / mark read", "E"),
          ShortcutRow("Search", "/"),
        ]),
      ShortcutGroup(
        title: "Command palette",
        rows: [
          ShortcutRow("Navigate results", "↓ / ↑"),
          ShortcutRow("Open selected result", "Return"),
          ShortcutRow("Close", "Esc"),
        ]),
    ] + (isMac ? [windows] : [])
  }

  private static func general(nestedAgents: Bool) -> ShortcutGroup {
    var rows = [
      row("Start a new session", AppShortcuts.newSession),
      row("Open command palette", AppShortcuts.commandPalette),
      row("Find a session by name", AppShortcuts.findSession),
      row("Rename current session", AppShortcuts.renameSession),
      row("Mark current session unread or read", AppShortcuts.toggleUnread),
      row("Pin or unpin current session", AppShortcuts.togglePin),
      row("Archive current session", AppShortcuts.archiveSession),
      row("Fork current session", AppShortcuts.forkSession),
      row("Open Settings", AppShortcuts.settings),
      row("Show keyboard shortcuts", AppShortcuts.keyboardShortcuts),
    ]
    if nestedAgents {
      rows.insert(
        row("Add a nested agent to the current session", AppShortcuts.addNestedAgent), at: 1)
    }
    return ShortcutGroup(title: "General", rows: rows)
  }

  /// Return sends unless the preference (or a touch keyboard) moves sending to Command-Return.
  private static func chats(submitWithCommandReturn: Bool) -> ShortcutGroup {
    let send = submitWithCommandReturn ? AppShortcuts.text(AppShortcuts.send) : "Return"
    let newline = submitWithCommandReturn ? "Return" : "⇧Return or ⌥Return"
    return ShortcutGroup(
      title: "In chats",
      rows: [
        ShortcutRow("Send message", send),
        row("Send now or queue, while the agent works", AppShortcuts.sendAlternative),
        ShortcutRow("New line in message", newline),
        row("Accept approval prompt", AppShortcuts.send),
        row("Open model picker", AppShortcuts.chooseModel),
        row("Cycle model", AppShortcuts.cycleModel),
        row("Cycle reasoning effort", AppShortcuts.cycleEffort),
        ShortcutRow("Cycle approval mode", "⇧Tab"),
        row("Focus chat input", AppShortcuts.focusComposer),
        row("Toggle voice dictation", AppShortcuts.dictate),
        row("Expand or collapse the editor", AppShortcuts.expandEditor),
        ShortcutRow("Stop response", "Esc or \(AppShortcuts.text(AppShortcuts.stopAgent))"),
        row("Jump to latest", AppShortcuts.jumpToLatest),
        row("Previous / next message", AppShortcuts.previousMessage, AppShortcuts.nextMessage),
      ])
  }

  private static func view(isMac: Bool) -> ShortcutGroup {
    var rows = [
      row("Toggle Chat / Terminal view", AppShortcuts.toggleViewMode),
      row("Toggle right panel", AppShortcuts.toggleInspector, AppShortcuts.rightPanel, or: true),
      row("Search workspace contents", AppShortcuts.searchWorkspace),
      ShortcutRow(
        "Select a right panel tab",
        "\(AppShortcuts.text(AppShortcuts.rightPanelTab(0)))–\(InspectorTab.allCases.count)"),
      row("Open a new shell", AppShortcuts.newShell),
    ]
    if isMac {
      rows.insert(
        row(
          "Toggle sessions sidebar", AppShortcuts.toggleSidebarAlias, AppShortcuts.toggleSidebar,
          or: true),
        at: 1)
      rows.append(row("Open a new browser tab", AppShortcuts.openBrowser))
      rows.append(ShortcutRow("Exit full screen from a file", "Esc"))
    }
    return ShortcutGroup(title: "View", rows: rows)
  }

  private static var tabs: ShortcutGroup {
    ShortcutGroup(
      title: "Tabs",
      rows: [
        row("New tab", AppShortcuts.newTab),
        row("Close tab", AppShortcuts.closeTab),
        row("Reopen closed tab", AppShortcuts.reopenClosedTab),
        ShortcutRow(
          "Select tab 1–8 / last tab",
          "\(AppShortcuts.text(AppShortcuts.selectTab(0)))–8 / "
            + AppShortcuts.text(AppShortcuts.selectTab(8))),
        ShortcutRow("Next / previous tab", keys(AppShortcuts.nextTab, AppShortcuts.previousTab)),
        row("Show all tabs", AppShortcuts.showAllTabs),
        row("Session terminal / chat", AppShortcuts.showTerminal),
      ])
  }

  private static func panes(terminalSplit: Bool) -> ShortcutGroup {
    var rows = [
      row("Show or hide split view", AppShortcuts.toggleSplit),
      row("Switch between panes", AppShortcuts.focusLeftPane, AppShortcuts.focusRightPane),
    ]
    if terminalSplit {
      rows += [
        row(
          "Focus previous / next terminal pane", AppShortcuts.previousPane, AppShortcuts.nextPane),
        row("Split terminal right", AppShortcuts.splitTerminalRight),
        row("Split terminal down", AppShortcuts.splitTerminalDown),
      ]
    }
    return ShortcutGroup(
      title: "Panes", note: terminalSplit ? "in split view and split terminals" : "in split view",
      rows: rows)
  }

  private static var windows: ShortcutGroup {
    ShortcutGroup(
      title: "Windows and search",
      rows: [
        row("New window", AppShortcuts.newWindow),
        row("Close window", AppShortcuts.closeWindow),
        row("Reconnect", AppShortcuts.reconnect),
        ShortcutRow("Reset text size", "⌃0"),
        ShortcutRow("Zoom in / out / actual size", "⌘+ / ⌘− / ⌘0"),
        row("Find", AppShortcuts.find),
        row("Find next / previous", AppShortcuts.findNext, AppShortcuts.findPrevious),
        row("Use selection for Find", AppShortcuts.useSelectionForFind),
        row("Undo sidebar action", AppShortcuts.undo),
      ])
  }

  private static func row(
    _ title: String, _ first: AppShortcut, _ second: AppShortcut? = nil,
    or alternative: Bool = false
  ) -> ShortcutRow {
    guard let second else { return ShortcutRow(title, AppShortcuts.text(first)) }
    return ShortcutRow(
      title,
      alternative
        ? "\(AppShortcuts.text(first)) or \(AppShortcuts.text(second))"
        : keys(first, second))
  }

  private static func keys(_ first: AppShortcut, _ second: AppShortcut) -> String {
    "\(AppShortcuts.text(first)) / \(AppShortcuts.text(second))"
  }
}

/// Unique row identity for ``ShortcutGuideList``.
struct ShortcutGuideRowID: Hashable, Sendable {
  let groupID: String
  let title: String
}

/// Grouped keyboard shortcut reference built on ``NativeListView`` for both macOS and iOS.
final class ShortcutGuideList: NativeLayoutView {
  let list: NativeListView<String, ShortcutGuideRowID>
  let done = NativeButton("", role: .primary, id: "shortcuts-done")
  private let title = NativeLabel(font: .preferredFont(forTextStyle: .headline), lines: 1)
  private let header = NativeStack(
    .horizontal, spacing: 12, insets: .init(top: 12, leading: 16, bottom: 10, trailing: 16),
    alignment: .center)
  private let showsHeader: Bool
  private var groups: [ShortcutGroup] = []
  private var headingsByID: [String: String] = [:]
  private var rowsByID: [ShortcutGuideRowID: ShortcutRow] = [:]
  private var locale: Locale?
  var dismiss: (() -> Void)?

  init(showsHeader: Bool) {
    self.showsHeader = showsHeader
    list = NativeListView(
      style: TabPlatform.shortcutListStyle, scrolls: true, rowHeight: .fixed(32))
    super.init(frame: .zero)

    list.selectionMode = .none
    list.highlightStyle = .none
    list.floatsGroupRows = false
    if showsHeader {
      list.headerHeight = 32
      list.rowHeight = .measured(estimated: 32) { [weak self] rowID, width in
        guard let row = self?.rowsByID[rowID] else { return 32 }
        return ShortcutRowView.height(title: row.title, keys: row.keys, width: width)
      }
    } else {
      list.rowHeight = .automatic(estimated: 44)
    }
    list.makeRow = { _ in ShortcutRowView(heading: false) }
    list.configureRow = { [weak self] view, rowID, _ in
      guard let cell = view as? ShortcutRowView, let row = self?.rowsByID[rowID] else { return }
      cell.show(title: row.title, keys: row.keys)
    }
    if showsHeader {
      configureAccessibility(id: "keyboard-shortcuts", isElement: false)
      done.onPress = { [weak self] in self?.dismiss?() }
      header.append(title, share: 1)
      header.append(done)
      list.makeHeader = { _ in ShortcutRowView(heading: true) }
      list.configureHeader = { [weak self] view, groupID in
        guard let cell = view as? ShortcutRowView, let heading = self?.headingsByID[groupID] else {
          return
        }
        cell.show(title: heading, keys: nil)
      }
      addSubview(header)
    } else {
      list.tableView.identify("keyboard-shortcuts")
    }
    addSubview(list)
  }

  func show(_ next: [ShortcutGroup], locale: Locale) {
    if showsHeader, self.locale != locale {
      self.locale = locale
      let heading = String(localized: "Keyboard shortcuts", locale: locale)
      title.value = heading
      done.setTitle(String(localized: "Done", locale: locale))
      list.tableView.configureAccessibility(label: heading)
    }
    guard groups != next else { return }
    groups = next
    var headings: [String: String] = [:]
    var rows: [ShortcutGuideRowID: ShortcutRow] = [:]
    let sections: [NativeListSection<String, ShortcutGuideRowID>] = next.enumerated().map {
      index, group in
      let heading = group.note.map { "\(group.title) · \($0)" } ?? group.title
      headings[group.id] = heading
      let ids = group.rows.map { row -> ShortcutGuideRowID in
        let id = ShortcutGuideRowID(groupID: group.id, title: row.title)
        rows[id] = row
        return id
      }
      let headerKind: NativeListHeader = showsHeader ? .custom(reuseID: "heading") : .title(heading)
      let footer = index == next.indices.last ? TabPlatform.shortcutFooterText : nil
      return NativeListSection(id: group.id, header: headerKind, footer: footer, rows: ids)
    }
    headingsByID = headings
    rowsByID = rows
    list.apply(sections: sections)
  }

  override func arrange(in rect: CGRect) {
    let headerHeight = showsHeader ? header.preferredSize(in: .init(width: rect.width)).height : 0
    if showsHeader {
      header.place(x: rect.minX, y: rect.minY, width: rect.width, height: headerHeight)
    }
    list.place(
      x: rect.minX, y: rect.minY + headerHeight, width: rect.width,
      height: rect.height - headerHeight)
  }
}

private final class ShortcutRowView: NativeLayoutView {
  private static let horizontalInset: CGFloat = 14
  private static let gap: CGFloat = 12
  private static let measureLabel = NativeLabel(lines: 0)
  private static let measureKeys = NativeLabel(lines: 0)
  private static var keysFont: NativeFont { .monospaced(size: TabPlatform.shortcutKeysFontSize) }

  private let heading: Bool
  private let label: NativeLabel
  private let keys = NativeLabel(secondary: true, lines: 0)

  init(heading: Bool) {
    self.heading = heading
    label = NativeLabel(font: .preferredFont(forTextStyle: heading ? .headline : .body), lines: 0)
    super.init(frame: .zero)
    keys.font = Self.keysFont
    for field in [label, keys] {
      field.configureAccessibility(isElement: false)
      addSubview(field)
    }
    configureAccessibility(role: heading ? .header : .staticText, isElement: true)
  }

  func show(title: String, keys text: String?) {
    label.font = .preferredFont(forTextStyle: heading ? .headline : .body)
    label.value = title
    keys.font = Self.keysFont
    keys.value = text ?? ""
    keys.isHidden = text == nil || text?.isEmpty == true
    configureAccessibility(label: title, value: text)
    requestLayout()
  }

  static func height(title: String, keys: String, width: CGFloat) -> CGFloat {
    let inner = max(1, width - 2 * horizontalInset)
    measureKeys.font = keysFont
    measureKeys.value = keys
    let keysWidth = measureKeys.lineWidth
    let stacked = inner - keysWidth - gap < 120
    measureLabel.font = .preferredFont(forTextStyle: .body)
    measureLabel.value = title
    let labelHeight = measureLabel.height(for: stacked ? inner : inner - keysWidth - gap)
    let keysHeight = measureKeys.height(for: stacked ? inner : keysWidth)
    return ceil((stacked ? labelHeight + 4 + keysHeight : max(labelHeight, keysHeight)) + 12)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let width = limit.width ?? 320
    let height =
      heading
      ? ceil(label.height(for: max(1, width - 2 * Self.horizontalInset)) + 12)
      : Self.height(title: label.value, keys: keys.value, width: width)
    return CGSize(width: width, height: height)
  }

  override func arrange(in rect: CGRect) {
    let inset = Self.horizontalInset
    let inner = max(0, rect.width - 2 * inset)
    let top: CGFloat = heading ? 8 : 6
    let rtl = isLayoutRightToLeft
    if keys.isHidden {
      let height = label.height(for: max(1, inner))
      label.place(x: rect.minX + inset, y: rect.minY + top, width: inner, height: height)
      return
    }
    let keysWidth = min(inner, keys.lineWidth)
    let stacked = inner - keysWidth - Self.gap < 120
    if stacked {
      let labelHeight = label.height(for: max(1, inner))
      let keysHeight = keys.height(for: max(1, inner))
      label.place(x: rect.minX + inset, y: rect.minY + top, width: inner, height: labelHeight)
      keys.place(
        x: rect.minX + inset, y: rect.minY + top + labelHeight + 4, width: inner, height: keysHeight)
    } else {
      let labelWidth = max(0, inner - keysWidth - Self.gap)
      let labelHeight = label.height(for: max(1, labelWidth))
      let keysHeight = keys.height(for: max(1, keysWidth))
      let labelX = rtl ? rect.maxX - inset - labelWidth : rect.minX + inset
      let keysX = rtl ? rect.minX + inset : rect.maxX - inset - keysWidth
      label.place(x: labelX, y: rect.minY + top, width: labelWidth, height: labelHeight)
      keys.place(x: keysX, y: rect.minY + top, width: keysWidth, height: keysHeight)
    }
  }
}

/// Grouped keyboard help for the active server and the composer's current send preference.
public final class KeyboardShortcutsSheet: NativeLayoutView {
  fileprivate var nestedAgents: Bool
  fileprivate var terminalSplit: Bool
  fileprivate let quickPick: Bool
  fileprivate let defaults: UserDefaults
  fileprivate var context: NativeViewContext
  private var changes: NativeDefaultsObservation?
  fileprivate lazy var guide = ShortcutGuideList(showsHeader: true)
  fileprivate var platformHost: AnyObject?
  fileprivate var standalone = true

  /// Creates shortcut help for the server features available in this window.
  public init(
    nestedAgents: Bool = false, terminalSplit: Bool = false, quickPick: Bool = false,
    defaults: UserDefaults = .standard, context: NativeViewContext = .init()
  ) {
    self.nestedAgents = nestedAgents
    self.terminalSplit = terminalSplit
    self.quickPick = quickPick
    self.defaults = defaults
    self.context = context
    super.init(frame: .zero)
    changes = NativeDefaultsObservation(defaults) { [weak self] in self?.refresh() }
    configurePlatformHost()
    refresh()
  }

  /// Keeps the guide and its scroll position when the window changes servers.
  public func update(nestedAgents: Bool, terminalSplit: Bool) {
    self.nestedAgents = nestedAgents
    self.terminalSplit = terminalSplit
    refresh()
  }

  /// Shows shortcut help as a sheet of the requesting window.
  public func present(
    in context: NativeViewContext, onDismiss: @escaping @MainActor () -> Void = {}
  ) {
    self.context = context
    presentPlatformSheet(in: context, onDismiss: onDismiss)
  }

  fileprivate func refresh() {
    let sends = defaults.bool(forKey: ComposerPreferences.submitWithCommandReturnKey)
    refreshPlatformHost(submitWithCommandReturn: sends)
  }
}

#if os(macOS)
  final class MacShortcutPanel: NSPanel {
    let guide: ShortcutGuideList

    init(_ content: KeyboardShortcutsSheet) {
      guide = content.guide
      super.init(
        contentRect: NSRect(x: 0, y: 0, width: 540, height: 620),
        styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
      isReleasedWhenClosed = false
      isRestorable = false
      contentView = content
      initialFirstResponder = guide.list.tableView
      defaultButtonCell = guide.done.cell as? NSButtonCell
    }

    override func cancelOperation(_ sender: Any?) { guide.dismiss?() }
  }

  extension KeyboardShortcutsSheet {
    fileprivate func configurePlatformHost() { addSubview(guide) }

    fileprivate func presentPlatformSheet(
      in context: NativeViewContext, onDismiss: @escaping @MainActor () -> Void
    ) {
      guard let parent = unsafe context.presentationAnchor?.window, parent.attachedSheet == nil
      else { return }
      let panel = MacShortcutPanel(self)
      self.context.dismiss = { [weak parent, weak panel] in
        if let panel, panel.sheetParent === parent { parent?.endSheet(panel) }
      }
      refresh()
      parent.beginSheet(panel) { _ in onDismiss() }
    }

    fileprivate func refreshPlatformHost(submitWithCommandReturn: Bool) {
      guide.dismiss = context.dismiss
      let groups = ShortcutGuide.groups(
        submitWithCommandReturn: submitWithCommandReturn, isMac: true, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit, quickPick: quickPick)
      guide.show(groups, locale: context.locale)
    }
  }
#else
  struct MobileShortcutGuide: NativeControlConfiguration {
    let groups: [ShortcutGroup]
    let dismiss: () -> Void
    let standalone: Bool

    typealias Coordinator = Controller
    func makeCoordinator() -> Controller { Controller() }

    typealias Control = UIViewController
    func makeControl(context: Context) -> UIViewController {
      guard standalone else { return context.coordinator }
      let navigation = UINavigationController(rootViewController: context.coordinator)
      navigation.navigationBar.prefersLargeTitles = true
      return navigation
    }

    func refresh(_ navigation: UIViewController, context: Context) {
      context.coordinator.update(groups, locale: context.environment.locale, dismiss: dismiss)
    }

    final class Controller: UIViewController {
      let guide = ShortcutGuideList(showsHeader: false)

      override func loadView() { view = guide }

      override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Keyboard shortcuts")
        let done = UIBarButtonItem(
          systemItem: .done,
          primaryAction: UIAction { [weak self] _ in
            self?.guide.dismiss?()
          })
        done.accessibilityIdentifier = "shortcuts-done"
        navigationItem.rightBarButtonItem = done
      }

      func update(_ next: [ShortcutGroup], locale: Locale, dismiss: @escaping () -> Void) {
        guide.dismiss = dismiss
        guide.show(next, locale: locale)
      }
    }
  }

  extension KeyboardShortcutsSheet {
    fileprivate func configurePlatformHost() {
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.refresh()
      }
      attachmentDidChange = { [weak self] attached in
        if attached { self?.refresh() }
      }
    }

    fileprivate func presentPlatformSheet(
      in context: NativeViewContext, onDismiss: @escaping @MainActor () -> Void
    ) {
      context.presentSheet(
        String(localized: "Keyboard shortcuts", locale: context.locale),
        size: CGSize(width: 540, height: 620), onDismiss: onDismiss
      ) { sheet in
        self.context = sheet
        self.standalone = false
        self.refresh()
        return self
      }
    }

    fileprivate func refreshPlatformHost(submitWithCommandReturn: Bool) {
      let groups = ShortcutGuide.groups(
        submitWithCommandReturn: submitWithCommandReturn, isMac: false, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit && traitCollection.horizontalSizeClass == .regular)
      let content = MobileShortcutGuide(
        groups: groups, dismiss: context.dismiss, standalone: standalone)
      if let host = platformHost as? BoundControl<MobileShortcutGuide>,
        host.configuration.standalone == standalone
      {
        host.apply(content, in: context)
      } else {
        (platformHost as? NativeView)?.removeFromSuperview()
        let view = content.makeView(in: context)
        platformHost = view
        addSubview(view)
      }
    }
  }
#endif
