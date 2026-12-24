public import Foundation
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

typealias WorkspaceLabel = NativeLabel
typealias WorkspaceButton = NativeButton
typealias WorkspaceInput = NativeTextField
typealias WorkspacePopover = NativePopover
typealias WorkspaceSegments = NativeSegments
typealias WorkspaceMenuButton = NativeMenuButton
typealias WorkspaceCommand = NativeMenuItem
typealias WorkspaceControlRow = NativeWrapRow

enum WorkspaceTextStyle {
  case title, heading, body, small, caption, code

  var font: NativeFont {
    #if os(macOS)
      switch self {
      case .title: .systemFont(ofSize: 16, weight: .semibold)
      case .heading: .systemFont(ofSize: 13, weight: .semibold)
      case .body: .systemFont(ofSize: 13)
      case .small: .systemFont(ofSize: 12)
      case .caption: .systemFont(ofSize: 11)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    #else
      switch self {
      case .title: .preferredFont(forTextStyle: .title3)
      case .heading: .preferredFont(forTextStyle: .headline)
      case .body: .preferredFont(forTextStyle: .body)
      case .small: .preferredFont(forTextStyle: .callout)
      case .caption: .preferredFont(forTextStyle: .caption1)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    #endif
  }
}

extension NativeLabelBase {
  /// A manually positioned AppKit field needs the cell's horizontal insets, too.
  var workspaceLineWidth: CGFloat {
    #if os(macOS)
      ceil(cell?.cellSize.width ?? intrinsicContentSize.width)
    #else
      intrinsicContentSize.width
    #endif
  }
}

extension NativeLabel {
  convenience init(
    _ value: String = "", style: WorkspaceTextStyle, secondary: Bool = false, lines: Int = 0
  ) {
    self.init(value, font: style.font, secondary: secondary, lines: lines)
    #if os(iOS)
      adjustsFontForContentSizeCategory = style != .code
    #endif
  }

  convenience init(inline: AttributedString) {
    self.init(attributed: inline, selectable: true)
  }
}

extension NativeButton {
  var invoke: (@MainActor () -> Void)? {
    get { onPress }
    set { onPress = newValue }
  }

  func rename(_ label: String) {
    setTitle(label)
    setHelp(label)
  }

  func toggle(_ selected: Bool) { setSelected(selected) }
}

extension NativeTextField {
  var navigate: ((Bool) -> Bool)? {
    get { navigateTab }
    set { navigateTab = newValue }
  }
}

extension NativeSegments {
  var choose: ((Int) -> Void)? {
    get { onSelect }
    set { onSelect = newValue }
  }
}

extension NativeMenuButton {
  var commands: @MainActor () -> [NativeMenuItem] {
    get { items }
    set { items = newValue }
  }
}

extension NativeMenuItem {
  var enabled: Bool { isEnabled }
  var selected: Bool { isSelected }

  init(
    title: String, symbol: String? = nil, identifier: String? = nil, enabled: Bool,
    selected: Bool = false, help: String? = nil, group: String? = nil,
    perform: @escaping @MainActor () -> Void
  ) {
    self.init(
      title: title, symbol: symbol, identifier: identifier, isEnabled: enabled,
      isSelected: selected, help: help, group: group, perform: perform)
  }

  init(
    title: String, symbol: String? = nil, identifier: String? = nil, selected: Bool,
    help: String? = nil, group: String? = nil, perform: @escaping @MainActor () -> Void
  ) {
    self.init(
      title: title, symbol: symbol, identifier: identifier, isEnabled: true, isSelected: selected,
      help: help, group: group, perform: perform)
  }
}

extension NativeWrapRow {
  var gap: CGFloat {
    get { spacing }
    set { spacing = newValue }
  }

  var trailing: Bool {
    get { alignsTrailing }
    set { alignsTrailing = newValue }
  }

  func show(_ controls: [NativeView]) { setViews(controls) }
}

// MARK: - Theme & Palette

/// Colors and metrics for the workspace views, matching the web UI's diff and file panels.
public enum WorkspaceTheme {
  /// The monospaced body font, sized by Settings › Appearance › Code typography.
  public static var code: NativeFont { CodeTypography.shared.nativeFont(size: 12) }
  /// The line-number gutter font.
  public static var gutter: NativeFont { CodeTypography.shared.nativeFont(size: 11) }
  /// Row height for one code line.
  public static var lineHeight: CGFloat { (17 * CodeTypography.shared.scale).rounded() }

  /// Whether the workspace views animate: off when launched with
  /// `-OmnigentDisableAnimations YES`, as test processes are, so views change at once.
  static var animates = !UserDefaults.standard.bool(forKey: "OmnigentDisableAnimations")

  /// Background of added lines.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func addedBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.16, green: 0.33, blue: 0.20).withAlphaComponent(0.55)
      : rgb(red: 0.86, green: 0.97, blue: 0.88)
  }

  /// Background of removed lines.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func removedBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.42, green: 0.16, blue: 0.18).withAlphaComponent(0.55)
      : rgb(red: 1.0, green: 0.90, blue: 0.90)
  }

  static func lineBackground(_ kind: DiffLineKind?, _ scheme: InterfaceScheme) -> NativeColor {
    switch kind {
    case .added: addedBackground(scheme)
    case .removed: removedBackground(scheme)
    case .context: .clear
    case nil: secondary.withAlphaComponent(0.06)
    }
  }

  /// The stronger tint marking the changed span of a paired line.
  /// - Parameters:
  ///   - kind: Added or removed.
  ///   - scheme: The color scheme.
  /// - Returns: The color.
  public static func spanBackground(_ kind: DiffLineKind, _ scheme: InterfaceScheme) -> NativeColor
  {
    switch kind {
    case .added: NativeColor.systemGreen.withAlphaComponent(scheme == .dark ? 0.45 : 0.30)
    case .removed: NativeColor.systemRed.withAlphaComponent(scheme == .dark ? 0.45 : 0.25)
    case .context: .clear
    }
  }

  /// Background of hunk headers.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func hunkBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.17, green: 0.20, blue: 0.30) : rgb(red: 0.93, green: 0.95, blue: 1.0)
  }

  /// Gutter background.
  /// - Parameter scheme: The color scheme.
  /// - Returns: The color.
  public static func gutterBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? NativeColor.white.withAlphaComponent(0.03) : NativeColor.black.withAlphaComponent(0.025)
  }

  /// The badge color for each changed file.
  public static func statusColor(_ status: ChangeStatus) -> NativeColor {
    switch status {
    case .created: .systemGreen
    case .modified: .systemOrange
    case .deleted: .systemRed
    case .unknown: secondary
    }
  }

  private static var secondary: NativeColor {
    #if os(macOS)
      .secondaryLabelColor
    #else
      .secondaryLabel
    #endif
  }

  /// The highlight of a search match.
  public static func matchBackground(_ scheme: InterfaceScheme) -> NativeColor {
    NativeColor.systemYellow.withAlphaComponent(scheme == .dark ? 0.35 : 0.45)
  }

  /// The color of a syntax token.
  /// - Parameters:
  ///   - token: The token class.
  ///   - scheme: The color scheme.
  /// - Returns: The color.
  public static func tokenColor(_ token: SyntaxToken, _ scheme: InterfaceScheme) -> NativeColor {
    let (dark, light): (NativeColor, NativeColor) =
      switch token {
      case .keyword:
        (rgb(red: 0.99, green: 0.47, blue: 0.66), rgb(red: 0.61, green: 0.14, blue: 0.58))
      case .string:
        (rgb(red: 0.99, green: 0.55, blue: 0.40), rgb(red: 0.77, green: 0.10, blue: 0.09))
      case .comment:
        (rgb(red: 0.50, green: 0.55, blue: 0.60), rgb(red: 0.36, green: 0.42, blue: 0.47))
      case .number:
        (rgb(red: 0.82, green: 0.75, blue: 0.47), rgb(red: 0.11, green: 0.00, blue: 0.81))
      case .type:
        (rgb(red: 0.36, green: 0.85, blue: 1.0), rgb(red: 0.04, green: 0.31, blue: 0.47))
      }
    return scheme == .dark ? dark : light
  }

  private static func rgb(red: CGFloat, green: CGFloat, blue: CGFloat) -> NativeColor {
    NativeColor(red: red, green: green, blue: blue, alpha: 1)
  }
}

extension WorkspaceFailure {
  var presentationTitle: String {
    switch kind {
    case .notConnected: "Not Connected"
    case .invalidInput: "Invalid Request"
    case .notFound: "Not Found"
    case .notChanged: "No Changes"
    case .unavailable: "No Workspace"
    case .forbidden: "No Access"
    case .runnerOffline: "Agent Is Asleep"
    case .searchDisabled: "Search Unavailable"
    case .searchFailed: "Search Failed"
    case .server: "Could Not Load"
    }
  }
}

// MARK: - Path Menu & AppKit Support

/// The path context menu shared by tree rows, search results and changed files.
struct PathMenu {
  typealias Command = WorkspaceCommand

  let path: String
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  /// A file, which can be shared and previewed; folders cannot.
  var isFile = true
  var leadingCommands: [Command] = []

  /// The name of the system file manager, for "Reveal in ...".
  static var fileManagerName: String {
    #if os(macOS)
      "Finder"
    #else
      "Files"
    #endif
  }

  init(
    path: String, source: any WorkspaceDataSource, actions: WorkspaceActions, isFile: Bool = true,
    leadingCommands: [Command] = []
  ) {
    self.path = path
    self.source = source
    self.actions = actions
    self.isFile = isFile
    self.leadingCommands = leadingCommands
  }

  init(
    entry: WorkspaceEntry, model: FileTreeModel, source: any WorkspaceDataSource,
    actions: WorkspaceActions
  ) {
    let root = Command(title: String(localized: "Show Folder as Tree Root"), symbol: "folder") {
      Task { await model.showFolder(entry.path) }
    }
    self.init(
      path: entry.path, source: source, actions: actions,
      isFile: !entry.kind.isDirectory, leadingCommands: entry.kind.isDirectory ? [root] : [])
  }

  init(file: ChangedFile, source: any WorkspaceDataSource, actions: WorkspaceActions) {
    self.init(path: file.path, source: source, actions: actions, isFile: file.status != .deleted)
  }

  var commandGroups: [[Command]] {
    var file: [Command] = []
    if isFile {
      if let quickLook = actions.quickLook {
        file.append(
          Command(title: String(localized: "Quick Look"), symbol: "eye") { quickLook(path) })
      }
      if let share = actions.share {
        file.append(
          Command(title: String(localized: "Share…"), symbol: "square.and.arrow.up") { share(path) }
        )
      }
      if let download = actions.download {
        file.append(
          Command(
            title: String(localized: "Download…"), symbol: "arrow.down.circle",
            identifier: "workspace.download"
          ) { download(path) })
      }
    }
    var location = [Command(title: String(localized: "Copy Path")) { Pasteboard.copy(path) }]
    if let absolute = source.absoluteLocation(of: path) {
      location.append(
        Command(title: String(localized: "Copy Absolute Path")) { Pasteboard.copy(absolute) }
      )
      if let reveal = actions.reveal {
        location.append(
          Command(title: String(localized: "Reveal in \(Self.fileManagerName)")) {
            reveal(absolute)
          })
      }
      if let open = actions.openExternally {
        location.append(Command(title: String(localized: "Open in Editor")) { open(absolute) })
      }
    }
    var groups = [leadingCommands, file, location].filter { !$0.isEmpty }
    if let mention = actions.mention {
      groups.append([Command(title: String(localized: "Mention in Message")) { mention(path) }])
    }
    return groups
  }

  var listActions: [NativeListAction] {
    var actions: [NativeListAction] = []
    for (groupIndex, group) in commandGroups.enumerated() {
      for (itemIndex, command) in group.enumerated() {
        actions.append(
          NativeListAction(
            title: command.title, symbol: command.symbol, identifier: command.identifier,
            isDestructive: command.isDestructive, isEnabled: command.isEnabled,
            separatorBefore: groupIndex > 0 && itemIndex == 0, perform: command.perform))
      }
    }
    return actions
  }
}

#if os(macOS)
  extension PathMenu {
    var macMenu: NSMenu {
      let menu = NSMenu()
      for group in commandGroups {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        for command in group {
          menu.addItem(
            WorkspaceMenuItem(
              title: command.title, symbol: command.symbol, identifier: command.identifier,
              perform: command.perform))
        }
      }
      return menu
    }
  }

  nonisolated final class WorkspaceMenuItem: NSMenuItem {
    private let performAction: @MainActor () -> Void

    @MainActor init(
      title: String, symbol: String? = nil, identifier: String? = nil,
      perform: @escaping @MainActor () -> Void
    ) {
      performAction = perform
      super.init(title: title, action: #selector(choose), keyEquivalent: "")
      target = self
      image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      if let identifier {
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityIdentifier(identifier)
      }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    @MainActor @objc private func choose() { performAction() }
  }

  class WorkspacePathTableView: NSTableView {
    var pathMenu: ((Int) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
      let index = row(at: convert(event.locationInWindow, from: nil))
      return pathMenu?(index)
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if let button = responder as? NSButton, button.isDescendant(of: self) { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }
  }

#elseif os(iOS)
  extension PathMenu {
    var mobileConfiguration: UIContextMenuConfiguration {
      UIContextMenuConfiguration(identifier: path as any NSCopying, previewProvider: nil) { _ in
        UIMenu(
          children: commandGroups.map { group in
            UIMenu(
              options: .displayInline,
              children: group.map { command in
                UIAction(
                  title: command.title, image: command.symbol.flatMap(UIImage.init(systemName:))
                ) { _ in command.perform() }
              })
          })
      }
    }

    var mobileAccessibilityActions: [UIAccessibilityCustomAction] {
      commandGroups.joined().map { command in
        UIAccessibilityCustomAction(name: command.title) { _ in
          command.perform()
          return true
        }
      }
    }
  }
#endif
