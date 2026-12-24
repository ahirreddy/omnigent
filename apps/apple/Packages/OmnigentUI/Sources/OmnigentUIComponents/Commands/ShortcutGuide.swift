public import Foundation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// One line of the Keyboard Shortcuts sheet.
nonisolated public struct ShortcutRow: Hashable, Sendable, Identifiable {
  /// What the keys do.
  public var title: String
  /// The keys, as the menu bar writes them.
  public var keys: String

  /// The title, unique within a group.
  public var id: String { title }

  /// Creates a row.
  /// - Parameters:
  ///   - title: What the keys do.
  ///   - keys: The keys.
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
  /// The groups for a platform and send preference.
  /// - Parameters:
  ///   - submitWithCommandReturn: Return inserts a newline and Command-Return sends.
  ///   - isMac: The Mac, with its menu-bar-only shortcuts.
  ///   - nestedAgents: The server can add nested agents, which have a shortcut of their own.
  ///   - terminalSplit: The server splits Terminal views (`splittable_terminal_view_ui`).
  ///   - quickPick: The recent-session bracket shortcuts are enabled.
  /// - Returns: The sheet's sections.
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
      initialFirstResponder = guide.table
      defaultButtonCell = guide.done.cell as? NSButtonCell
    }

    override func cancelOperation(_ sender: Any?) { guide.dismiss?() }
  }
#endif

/// Grouped keyboard shortcut reference built on ``NativeListView`` for both macOS and iOS.
final class ShortcutGuideList: NativeLayoutView {
  let list: NativeListView<String, ShortcutGuideRowID>
  private var groups: [ShortcutGroup] = []
  private var headingsByID: [String: String] = [:]
  private var rowsByID: [ShortcutGuideRowID: ShortcutRow] = [:]
  var dismiss: (() -> Void)?

  #if os(macOS)
    let done = NSButton()
    private let title = NSTextField(labelWithString: "")
    private var locale: Locale?
    var table: NSTableView { list.tableView }
  #endif

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .plain, scrolls: true, rowHeight: .automatic(estimated: 28))
    #else
      list = NativeListView(
        style: .insetGrouped, scrolls: true, rowHeight: .automatic(estimated: 44))
    #endif
    super.init(frame: frame)

    list.selectionMode = .none
    list.highlightStyle = .none
    list.floatsGroupRows = false

    #if os(macOS)
      setAccessibilityIdentifier("keyboard-shortcuts")
      setAccessibilityElement(false)
      title.font = .preferredFont(forTextStyle: .headline)
      done.bezelStyle = .rounded
      done.target = self
      done.action = #selector(closeSheet)
      done.keyEquivalent = "\r"
      done.setAccessibilityIdentifier("shortcuts-done")
      list.makeHeader = { _ in ShortcutCell(heading: true) }
      list.configureHeader = { [weak self] view, groupID in
        guard let cell = view as? ShortcutCell, let heading = self?.headingsByID[groupID] else {
          return
        }
        cell.show(title: heading, keys: nil)
      }
      list.makeRow = { _ in ShortcutCell(heading: false) }
      list.configureRow = { [weak self] view, rowID, _ in
        guard let cell = view as? ShortcutCell, let row = self?.rowsByID[rowID] else { return }
        cell.show(title: row.title, keys: row.keys)
      }
      addSubview(title)
      addSubview(done)
      addSubview(list)
    #else
      list.tableView.accessibilityIdentifier = "keyboard-shortcuts"
      list.makeUIKitCell = { _, reuseID in
        ShortcutValueCell(style: .default, reuseIdentifier: reuseID)
      }
      list.configureUIKitCell = { [weak self] cell, rowID, _ in
        guard let cell = cell as? ShortcutValueCell, let row = self?.rowsByID[rowID] else {
          return
        }
        cell.show(row)
      }
      addSubview(list)
    #endif
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: [ShortcutGroup], locale: Locale) {
    #if os(macOS)
      if self.locale != locale {
        self.locale = locale
        title.stringValue = String(localized: "Keyboard shortcuts", locale: locale)
        done.title = String(localized: "Done", locale: locale)
        list.tableView.setAccessibilityLabel(title.stringValue)
      }
    #endif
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
      #if os(macOS)
        return NativeListSection(id: group.id, header: .custom(reuseID: "heading"), rows: ids)
      #else
        let footer =
          index == next.indices.last
          ? String(localized: "With a touch keyboard, Return inserts a new line.") : nil
        return NativeListSection(id: group.id, header: .title(heading), footer: footer, rows: ids)
      #endif
    }
    headingsByID = headings
    rowsByID = rows
    list.apply(sections: sections)
  }

  override func arrange(in rect: CGRect) {
    #if os(macOS)
      let doneSize = done.fittingSize
      let titleSize = title.fittingSize
      let headerHeight = max(doneSize.height, titleSize.height)
      let doneY = rect.minY + 12
      let doneX = isLayoutRightToLeft ? rect.minX + 16 : rect.maxX - 16 - doneSize.width
      done.place(in: CGRect(x: doneX, y: doneY, width: doneSize.width, height: doneSize.height))
      let titleMaxWidth = max(0, rect.width - 32 - doneSize.width - 12)
      let titleWidth = min(titleSize.width, titleMaxWidth)
      let titleX = isLayoutRightToLeft ? rect.maxX - 16 - titleWidth : rect.minX + 16
      let titleY = doneY + (doneSize.height - titleSize.height) / 2
      title.place(
        in: CGRect(x: titleX, y: titleY, width: titleWidth, height: titleSize.height))
      let listTop = rect.minY + 12 + headerHeight + 10
      list.place(
        in: CGRect(
          x: rect.minX, y: listTop, width: rect.width, height: max(0, rect.maxY - listTop)))
    #else
      list.place(in: rect)
    #endif
  }

  #if os(macOS)
    @objc private func closeSheet() { dismiss?() }
  #endif
}

#if os(macOS)
  private final class ShortcutCell: NSTableCellView {
    private let label = NSTextField(wrappingLabelWithString: "")
    private let keys = NSTextField(labelWithString: "")

    init(heading: Bool) {
      super.init(frame: .zero)
      label.font = .preferredFont(forTextStyle: heading ? .headline : .body)
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      keys.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
      keys.textColor = .secondaryLabelColor
      keys.setContentCompressionResistancePriority(.required, for: .horizontal)
      setAccessibilityElement(true)
      setAccessibilityRole(heading ? NSAccessibility.Role(rawValue: "AXHeading") : .staticText)
      for field in [label, keys] {
        field.setAccessibilityElement(false)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
      }
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
        label.topAnchor.constraint(equalTo: topAnchor, constant: heading ? 8 : 4),
        label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        label.trailingAnchor.constraint(lessThanOrEqualTo: keys.leadingAnchor, constant: -12),
        keys.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
        keys.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(title: String, keys: String?) {
      label.stringValue = title
      self.keys.stringValue = keys ?? ""
      setAccessibilityLabel(title)
      setAccessibilityValue(keys)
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
      let guide = ShortcutGuideList(frame: .zero)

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

  private final class ShortcutValueCell: UITableViewCell {
    private var shortcut: ShortcutRow?

    func show(_ row: ShortcutRow) {
      shortcut = row
      isAccessibilityElement = true
      accessibilityTraits = .staticText
      accessibilityLabel = row.title
      accessibilityValue = row.keys
      setNeedsUpdateConfiguration()
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
      guard let shortcut else { return }
      var content = UIListContentConfiguration.valueCell().updated(for: state)
      content.text = shortcut.title
      content.secondaryText = shortcut.keys
      content.textProperties.numberOfLines = 0
      content.secondaryTextProperties.numberOfLines = 0
      content.secondaryTextProperties.color = .secondaryLabel
      let callout = UIFont.preferredFont(forTextStyle: .callout, compatibleWith: traitCollection)
      content.secondaryTextProperties.font = .monospacedSystemFont(
        ofSize: callout.pointSize, weight: .regular)
      content.prefersSideBySideTextAndSecondaryText = !traitCollection
        .preferredContentSizeCategory.isAccessibilityCategory
      contentConfiguration = content
    }
  }
#endif

/// Grouped keyboard help for the active server and the composer's current send preference.
public final class KeyboardShortcutsSheet: NativeLayoutView {
  private var nestedAgents: Bool
  private var terminalSplit: Bool
  private let quickPick: Bool
  private let defaults: UserDefaults
  private var context: NativeViewContext
  #if os(macOS)
    private var changes: NativeDefaultsObservation?
    let guide = ShortcutGuideList()
  #else
    private var guide: BoundControl<MobileShortcutGuide>?
    private var standalone = true
  #endif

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
    #if os(macOS)
      addSubview(guide)
      changes = NativeDefaultsObservation(defaults) { [weak self] in self?.refresh() }
    #else
      registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (view: Self, _) in
        view.refresh()
      }
      attachmentDidChange = { [weak self] attached in
        if attached { self?.refresh() }
      }
    #endif
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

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
    #if os(macOS)
      guard let parent = unsafe context.presentationAnchor?.window, parent.attachedSheet == nil
      else { return }
      let panel = MacShortcutPanel(self)
      self.context.dismiss = { [weak parent, weak panel] in
        if let panel, panel.sheetParent === parent { parent?.endSheet(panel) }
      }
      refresh()
      parent.beginSheet(panel) { _ in onDismiss() }
    #else
      context.presentSheet(
        String(localized: "Keyboard shortcuts", locale: context.locale),
        size: CGSize(width: 540, height: 620), onDismiss: onDismiss
      ) { sheet in
        self.context = sheet
        self.standalone = false
        self.refresh()
        return self
      }
    #endif
  }

  private func refresh() {
    let sends = defaults.bool(forKey: ComposerPreferences.submitWithCommandReturnKey)
    #if os(macOS)
      guide.dismiss = context.dismiss
      let groups = ShortcutGuide.groups(
        submitWithCommandReturn: sends, isMac: true, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit, quickPick: quickPick)
      guide.show(groups, locale: context.locale)
    #else
      let groups = ShortcutGuide.groups(
        submitWithCommandReturn: sends, isMac: false, nestedAgents: nestedAgents,
        terminalSplit: terminalSplit && traitCollection.horizontalSizeClass == .regular)
      let content = MobileShortcutGuide(
        groups: groups, dismiss: context.dismiss, standalone: standalone)
      if let guide, guide.configuration.standalone == standalone {
        guide.apply(content, in: context)
      } else {
        guide?.removeFromSuperview()
        let view = content.makeView(in: context)
        guide = view
        addSubview(view)
      }
    #endif
  }
}
