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
  public init(_ title: String, _ keys: String) { (self.title, self.keys) = (title, keys) }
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
enum ShortcutGuide {
  private typealias K = AppShortcuts
  private typealias R = ShortcutRow
  static func groups(
    submitWithCommandReturn: Bool, isMac: Bool, nestedAgents: Bool = false,
    terminalSplit: Bool = false, quickPick: Bool = false
  ) -> [ShortcutGroup] {
    let navTail =
      isMac
      ? [
        R(
          "Switch recent sessions",
          keys(K.recentSessions, K.recentSessionsBack) + (quickPick ? " / ⌃] / ⌃[" : ""))
      ] : []
    return [
      general(nestedAgents: nestedAgents),
      chats(submitWithCommandReturn: submitWithCommandReturn || !isMac),
      ShortcutGroup(
        title: "Navigation",
        rows: [
          row("Go back", K.goBack), row("Go forward", K.goForward),
          row("Previous session", K.previousSession), row("Next session", K.nextSession),
          R(
            "Jump to a sidebar session (1–10)",
            "\(t(K.sidebarSession(0)))–9 / \(t(K.sidebarSession(9)))"),
        ] + navTail),
      view(isMac: isMac),
      ShortcutGroup(
        title: "Tabs",
        rows: [
          row("New tab", K.newTab), row("Close tab", K.closeTab),
          row("Reopen closed tab", K.reopenClosedTab),
          R("Select tab 1–8 / last tab", "\(t(K.selectTab(0)))–8 / \(t(K.selectTab(8)))"),
          R("Next / previous tab", keys(K.nextTab, K.previousTab)),
          row("Show all tabs", K.showAllTabs), row("Session terminal / chat", K.showTerminal),
        ]),
      panes(terminalSplit: terminalSplit),
      ShortcutGroup(
        title: "Inbox", note: "when the list has focus",
        rows: [
          R("Next / previous item", "J / K or ↓ / ↑"), R("Open session", "Return"),
          R("Approve / mark read", "E"), R("Search", "/"),
        ]),
      ShortcutGroup(
        title: "Command palette",
        rows: [
          R("Navigate results", "↓ / ↑"), R("Open selected result", "Return"), R("Close", "Esc"),
        ]),
    ] + (isMac ? [windows] : [])
  }
  private static func general(nestedAgents: Bool) -> ShortcutGroup {
    var rows = [
      row("Start a new session", K.newSession), row("Open command palette", K.commandPalette),
      row("Find a session by name", K.findSession), row("Rename current session", K.renameSession),
      row("Mark current session unread or read", K.toggleUnread),
      row("Pin or unpin current session", K.togglePin),
      row("Archive current session", K.archiveSession), row("Fork current session", K.forkSession),
      row("Open Settings", K.settings), row("Show keyboard shortcuts", K.keyboardShortcuts),
    ]
    if nestedAgents {
      rows.insert(row("Add a nested agent to the current session", K.addNestedAgent), at: 1)
    }
    return ShortcutGroup(title: "General", rows: rows)
  }
  private static func chats(submitWithCommandReturn: Bool) -> ShortcutGroup {
    ShortcutGroup(
      title: "In chats",
      rows: [
        R("Send message", submitWithCommandReturn ? t(K.send) : "Return"),
        row("Send now or queue, while the agent works", K.sendAlternative),
        R("New line in message", submitWithCommandReturn ? "Return" : "⇧Return or ⌥Return"),
        row("Accept approval prompt", K.send), row("Open model picker", K.chooseModel),
        row("Cycle model", K.cycleModel), row("Cycle reasoning effort", K.cycleEffort),
        R("Cycle approval mode", "⇧Tab"), row("Focus chat input", K.focusComposer),
        row("Toggle voice dictation", K.dictate),
        row("Expand or collapse the editor", K.expandEditor),
        R("Stop response", "Esc or \(t(K.stopAgent))"), row("Jump to latest", K.jumpToLatest),
        row("Previous / next message", K.previousMessage, K.nextMessage),
      ])
  }
  private static func view(isMac: Bool) -> ShortcutGroup {
    var rows = [
      row("Toggle Chat / Terminal view", K.toggleViewMode),
      row("Toggle right panel", K.toggleInspector, K.rightPanel, or: true),
      row("Search workspace contents", K.searchWorkspace),
      R("Select a right panel tab", "\(t(K.rightPanelTab(0)))–\(InspectorTab.allCases.count)"),
      row("Open a new shell", K.newShell),
    ]
    if isMac {
      rows.insert(
        row("Toggle sessions sidebar", K.toggleSidebarAlias, K.toggleSidebar, or: true), at: 1)
      rows += [
        row("Open a new browser tab", K.openBrowser), R("Exit full screen from a file", "Esc"),
      ]
    }
    return ShortcutGroup(title: "View", rows: rows)
  }
  private static func panes(terminalSplit: Bool) -> ShortcutGroup {
    let split =
      terminalSplit
      ? [
        row("Focus previous / next terminal pane", K.previousPane, K.nextPane),
        row("Split terminal right", K.splitTerminalRight),
        row("Split terminal down", K.splitTerminalDown),
      ] : []
    return ShortcutGroup(
      title: "Panes", note: terminalSplit ? "in split view and split terminals" : "in split view",
      rows: [
        row("Show or hide split view", K.toggleSplit),
        row("Switch between panes", K.focusLeftPane, K.focusRightPane),
      ] + split)
  }
  private static var windows: ShortcutGroup {
    ShortcutGroup(
      title: "Windows and search",
      rows: [
        row("New window", K.newWindow), row("Close window", K.closeWindow),
        row("Reconnect", K.reconnect), R("Reset text size", "⌃0"),
        R("Zoom in / out / actual size", "⌘+ / ⌘− / ⌘0"), row("Find", K.find),
        row("Find next / previous", K.findNext, K.findPrevious),
        row("Use selection for Find", K.useSelectionForFind), row("Undo sidebar action", K.undo),
      ])
  }
  private static func t(_ shortcut: AppShortcut) -> String { K.text(shortcut) }
  private static func row(
    _ title: String, _ first: AppShortcut, _ second: AppShortcut? = nil,
    or alternative: Bool = false
  ) -> R {
    guard let second else { return R(title, t(first)) }
    return R(title, alternative ? "\(t(first)) or \(t(second))" : keys(first, second))
  }
  private static func keys(_ first: AppShortcut, _ second: AppShortcut) -> String {
    "\(t(first)) / \(t(second))"
  }
}
private struct ShortcutGuideRowID: Hashable, Sendable {
  let groupID: String
  let title: String
}
private final class ShortcutGuideList: NativeLayoutView {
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
    (list.selectionMode, list.highlightStyle, list.floatsGroupRows) = (.none, .none, false)
    if showsHeader {
      list.headerHeight = 32
      list.rowHeight = .measured(estimated: 32) { [weak self] rowID, width in
        guard let row = self?.rowsByID[rowID] else { return 32 }
        return ShortcutRowView.height(title: row.title, keys: row.keys, width: width)
      }
      configureAccessibility(id: "keyboard-shortcuts", isElement: false)
      done.onPress = { [weak self] in self?.dismiss?() }
      header.append(title, share: 1)
      header.append(done)
      list.makeHeader = { _ in ShortcutRowView(heading: true) }
      list.configureHeader = { [weak self] view, groupID in
        guard let cell = view as? ShortcutRowView, let heading = self?.headingsByID[groupID]
        else { return }
        cell.show(title: heading, keys: nil)
      }
      addSubview(header)
    } else {
      list.rowHeight = .automatic(estimated: 44)
      list.tableView.identify("keyboard-shortcuts")
    }
    list.makeRow = { _ in ShortcutRowView(heading: false) }
    list.configureRow = { [weak self] view, rowID, _ in
      guard let cell = view as? ShortcutRowView, let row = self?.rowsByID[rowID] else { return }
      cell.show(title: row.title, keys: row.keys)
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
    var (headings, rows): ([String: String], [ShortcutGuideRowID: ShortcutRow]) = ([:], [:])
    let sections = next.enumerated().map { index, group in
      let heading = group.note.map { "\(group.title) · \($0)" } ?? group.title
      headings[group.id] = heading
      let ids = group.rows.map { row in
        let id = ShortcutGuideRowID(groupID: group.id, title: row.title)
        rows[id] = row
        return id
      }
      return NativeListSection(
        id: group.id, header: showsHeader ? .custom(reuseID: "heading") : .title(heading),
        footer: index == next.indices.last ? TabPlatform.shortcutFooterText : nil, rows: ids)
    }
    (headingsByID, rowsByID) = (headings, rows)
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
    (label.font, label.value) = (.preferredFont(forTextStyle: heading ? .headline : .body), title)
    (keys.font, keys.value, keys.isHidden) = (
      Self.keysFont, text ?? "", text == nil || text?.isEmpty == true
    )
    configureAccessibility(label: title, value: text)
    requestLayout()
  }
  static func height(title: String, keys: String, width: CGFloat) -> CGFloat {
    let inner = max(1, width - 2 * horizontalInset)
    (measureKeys.font, measureKeys.value) = (keysFont, keys)
    let keysWidth = measureKeys.lineWidth
    let stacked = inner - keysWidth - gap < 120
    (measureLabel.font, measureLabel.value) = (.preferredFont(forTextStyle: .body), title)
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
    let (inner, top) = (max(0, rect.width - 2 * inset), CGFloat(heading ? 8 : 6))
    if keys.isHidden {
      label.place(
        x: rect.minX + inset, y: rect.minY + top, width: inner,
        height: label.height(for: max(1, inner)))
      return
    }
    let keysWidth = min(inner, keys.lineWidth)
    if inner - keysWidth - Self.gap < 120 {
      let labelHeight = label.height(for: max(1, inner))
      label.place(x: rect.minX + inset, y: rect.minY + top, width: inner, height: labelHeight)
      keys.place(
        x: rect.minX + inset, y: rect.minY + top + labelHeight + 4, width: inner,
        height: keys.height(for: max(1, inner)))
    } else {
      let labelWidth = max(0, inner - keysWidth - Self.gap)
      let rtl = isLayoutRightToLeft
      label.place(
        x: rtl ? rect.maxX - inset - labelWidth : rect.minX + inset, y: rect.minY + top,
        width: labelWidth, height: label.height(for: max(1, labelWidth)))
      keys.place(
        x: rtl ? rect.minX + inset : rect.maxX - inset - keysWidth, y: rect.minY + top,
        width: keysWidth, height: keys.height(for: max(1, keysWidth)))
    }
  }
}
/// Grouped keyboard help for the active server and the composer's current send preference.
public final class KeyboardShortcutsSheet: NativeLayoutView {
  fileprivate var (nestedAgents, terminalSplit, standalone) = (false, false, true)
  fileprivate let quickPick: Bool
  fileprivate let defaults: UserDefaults
  fileprivate var context: NativeViewContext
  private var changes: NativeDefaultsObservation?
  fileprivate lazy var guide = ShortcutGuideList(showsHeader: true)
  fileprivate var platformHost: AnyObject?
  /// Creates shortcut help for the server features available in this window.
  public init(
    nestedAgents: Bool = false, terminalSplit: Bool = false, quickPick: Bool = false,
    defaults: UserDefaults = .standard, context: NativeViewContext = .init()
  ) {
    (self.nestedAgents, self.terminalSplit, self.quickPick) = (
      nestedAgents, terminalSplit, quickPick
    )
    (self.defaults, self.context) = (defaults, context)
    super.init(frame: .zero)
    changes = NativeDefaultsObservation(defaults) { [weak self] in self?.refresh() }
    configurePlatformHost()
    refresh()
  }
  /// Keeps the guide and its scroll position when the window changes servers.
  public func update(nestedAgents: Bool, terminalSplit: Bool) {
    (self.nestedAgents, self.terminalSplit) = (nestedAgents, terminalSplit)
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
    refreshPlatformHost(
      submitWithCommandReturn: defaults.bool(forKey: ComposerPreferences.submitWithCommandReturnKey)
    )
  }
}
#if os(macOS)
  private final class MacShortcutPanel: NSPanel {
    let guide: ShortcutGuideList
    init(_ content: KeyboardShortcutsSheet) {
      guide = content.guide
      super.init(
        contentRect: NSRect(x: 0, y: 0, width: 540, height: 620),
        styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
      (isReleasedWhenClosed, isRestorable, contentView) = (false, false, content)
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
      guide.show(
        ShortcutGuide.groups(
          submitWithCommandReturn: submitWithCommandReturn, isMac: true,
          nestedAgents: nestedAgents, terminalSplit: terminalSplit, quickPick: quickPick),
        locale: context.locale)
    }
  }
#else
  private struct MobileShortcutGuide: NativeControlConfiguration {
    let groups: [ShortcutGroup]
    let dismiss: () -> Void
    let standalone: Bool
    typealias Coordinator = Controller
    typealias Control = UIViewController
    func makeCoordinator() -> Controller { Controller() }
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
          systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.guide.dismiss?() })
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
      attachmentDidChange = { [weak self] attached in if attached { self?.refresh() } }
    }
    fileprivate func presentPlatformSheet(
      in context: NativeViewContext, onDismiss: @escaping @MainActor () -> Void
    ) {
      context.presentSheet(
        String(localized: "Keyboard shortcuts", locale: context.locale),
        size: CGSize(width: 540, height: 620), onDismiss: onDismiss
      ) { sheet in
        (self.context, self.standalone) = (sheet, false)
        self.refresh()
        return self
      }
    }
    fileprivate func refreshPlatformHost(submitWithCommandReturn: Bool) {
      let content = MobileShortcutGuide(
        groups: ShortcutGuide.groups(
          submitWithCommandReturn: submitWithCommandReturn, isMac: false,
          nestedAgents: nestedAgents,
          terminalSplit: terminalSplit && traitCollection.horizontalSizeClass == .regular),
        dismiss: context.dismiss, standalone: standalone)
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
