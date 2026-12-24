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

#if os(macOS)
  nonisolated func platformValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value
  ) -> Value { mac() }

  func currentCGContext() -> CGContext? { NSGraphicsContext.current?.cgContext }

  extension NativeColor {
    static var findHighlight: NativeColor { .findHighlightColor }
  }

  extension NativeView {
    var isCompactSizeClass: Bool { false }
    func enableClipping() {
      wantsLayer = true
      layer?.masksToBounds = true
    }
    func applyTouchSurfaceFill() {}
    func configureRedrawLayer() {}
    func currentAccessibilityLabel() -> String { accessibilityLabel() ?? "" }
    func setMobileAccessibilityActions(_ actions: @escaping @MainActor () -> [WorkspaceCommand]) {}
    func addDoubleTap(target: AnyObject, action: Selector) {
      let tap = NSClickGestureRecognizer(target: target, action: action)
      tap.numberOfClicksRequired = 2
      tap.delaysPrimaryMouseButtonEvents = false
      addGestureRecognizer(tap)
    }
  }

  extension NativeFont {
    nonisolated var isMonospacedFace: Bool { isFixedPitch }
    static func caption2Scaled(_ base: NativeFont) -> NativeFont { base }
    func italicVariant() -> NativeFont {
      NSFontManager.shared.convert(self, toHaveTrait: .italicFontMask)
    }
  }

  extension NativeLabel {
    func setSelectable(_ enabled: Bool = true) { isSelectable = enabled }
    func enableDynamicType(_ enabled: Bool) {}
  }

  extension NativeSelectableText {
    func setLineLimit(_ count: Int, lineBreakMode: NSLineBreakMode? = nil) {
      textField.maximumNumberOfLines = count
      if let lineBreakMode { textField.lineBreakMode = lineBreakMode }
    }
  }

  extension NativeSegments {
    func setSegmentSymbols(_ symbols: [String]) {
      for (index, symbol) in symbols.enumerated() {
        setImage(
          NSImage(systemSymbolName: symbol, accessibilityDescription: nil), forSegment: index)
      }
    }
  }

  extension NativeButton {
    func makeTransparent() { isTransparent = true }
    func setSmallControlSize() { controlSize = .small }
    func setBorderless(small: Bool = false, toggle: Bool = false) {
      isBordered = false
      if small { controlSize = .small }
      if toggle { setButtonType(.toggle) }
    }
    func setAccentLinkStyle() {
      contentTintColor = .controlAccentColor
      controlSize = .small
    }
    func setMacCaptionFont() { font = .preferredFont(forTextStyle: .caption1) }
    func styleBreadcrumb() {
      isBordered = false
      font = .preferredFont(forTextStyle: .caption1)
      contentTintColor = .secondaryLabelColor
    }
    func styleDisclosure() {
      symbolConfiguration = .init(pointSize: 10, weight: .medium)
      contentTintColor = .secondaryLabelColor
    }
    func setMacImageLeading(_ leading: Bool) {
      imagePosition = leading ? .imageLeading : .imageOnly
    }
    func setMacHelp(_ help: String) { setHelp(help) }
    func setMacKey(_ key: String, command: Bool = false, shift: Bool = false) {
      keyEquivalent = key
      var mask: NSEvent.ModifierFlags = []
      if command { mask.insert(.command) }
      if shift { mask.insert(.shift) }
      keyEquivalentModifierMask = mask
    }
    func styleLeadingText(rtl: Bool = false, wraps: Bool = false, truncateMiddle: Bool = false) {
      isBordered = false
      alignment = rtl ? .right : .left
      if wraps { cell?.wraps = true }
      if truncateMiddle { cell?.lineBreakMode = .byTruncatingMiddle }
    }
  }

  extension NativeTextField {
    func setBorderless() {
      textField.isBordered = false
      textField.drawsBackground = false
      textField.focusRingType = .none
    }
    func configureReturnKey(search: Bool = false, go: Bool = false) {}
    func dismissKeyboard() {}
  }

  extension NativeScrollPane {
    func hideHorizontalScroller() { scrollView.hasHorizontalScroller = false }
    func legacyHorizontalScrollerHeight(overflows: Bool) -> CGFloat {
      scrollView.scrollerStyle == .legacy && overflows ? 16 : 0
    }
  }

  extension NativeImage {
    func drawImage(in rect: CGRect) { draw(in: rect) }
  }

  extension WorkspaceTextStyle {
    var font: NativeFont {
      switch self {
      case .title: .systemFont(ofSize: 16, weight: .semibold)
      case .heading: .systemFont(ofSize: 13, weight: .semibold)
      case .body: .systemFont(ofSize: 13)
      case .small: .systemFont(ofSize: 12)
      case .caption: .systemFont(ofSize: 11)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    }
  }
#else
  nonisolated func platformValue<Value>(
    mac: @autoclosure () -> Value, touch: @autoclosure () -> Value
  ) -> Value { touch() }

  func currentCGContext() -> CGContext? { UIGraphicsGetCurrentContext() }

  extension NativeColor {
    static var findHighlight: NativeColor { .systemYellow }
  }

  extension NativeView {
    var isCompactSizeClass: Bool { traitCollection.horizontalSizeClass == .compact }
    func enableClipping() { clipsToBounds = true }
    func applyTouchSurfaceFill() { setSurface(background: .surfaceFill) }
    func configureRedrawLayer() {
      isOpaque = false
      contentMode = .redraw
    }
    func currentAccessibilityLabel() -> String { accessibilityLabel ?? "" }
    func setMobileAccessibilityActions(_ actions: @escaping @MainActor () -> [WorkspaceCommand]) {
      accessibilityCustomActionsBlock = {
        actions().map { command in
          UIAccessibilityCustomAction(name: command.title) { _ in
            command.perform()
            return true
          }
        }
      }
    }
    func addDoubleTap(target: AnyObject, action: Selector) {
      let tap = UITapGestureRecognizer(target: target, action: action)
      tap.numberOfTapsRequired = 2
      tap.cancelsTouchesInView = false
      isUserInteractionEnabled = true
      addGestureRecognizer(tap)
    }
  }

  extension NativeFont {
    nonisolated var isMonospacedFace: Bool {
      fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
    }
    static func caption2Scaled(_ base: NativeFont) -> NativeFont {
      UIFontMetrics(forTextStyle: .caption2).scaledFont(for: base)
    }
    func italicVariant() -> NativeFont {
      guard
        let italic = fontDescriptor.withSymbolicTraits([
          fontDescriptor.symbolicTraits, .traitItalic,
        ])
      else { return self }
      return UIFont(descriptor: italic, size: pointSize)
    }
  }

  extension NativeLabel {
    func setSelectable(_ enabled: Bool = true) {}
    func enableDynamicType(_ enabled: Bool) { adjustsFontForContentSizeCategory = enabled }
  }

  extension NativeSelectableText {
    func setLineLimit(_ count: Int, lineBreakMode: NSLineBreakMode? = nil) {
      textView.textContainer.maximumNumberOfLines = count
      if let lineBreakMode { textView.textContainer.lineBreakMode = lineBreakMode }
    }
  }

  extension NativeSegments {
    func setSegmentSymbols(_ symbols: [String]) {}
  }

  extension NativeButton {
    func makeTransparent() {}
    func setSmallControlSize() {}
    func setBorderless(small: Bool = false, toggle: Bool = false) {}
    func setAccentLinkStyle() {}
    func setMacCaptionFont() {}
    func styleBreadcrumb() {
      configuration?.contentInsets = .zero
      configuration?.titleTextAttributesTransformer =
        UIConfigurationTextAttributesTransformer { input in
          var attributes = input
          attributes.font = .preferredFont(forTextStyle: .caption1)
          return attributes
        }
    }
    func styleDisclosure() { isAccessibilityElement = false }
    func setMacImageLeading(_ leading: Bool) {}
    func setMacHelp(_ help: String) {}
    func setMacKey(_ key: String, command: Bool = false, shift: Bool = false) {}
    func styleLeadingText(rtl: Bool = false, wraps: Bool = false, truncateMiddle: Bool = false) {
      contentHorizontalAlignment = .leading
      if wraps { configuration?.titleLineBreakMode = .byWordWrapping }
    }
  }

  extension NativeTextField {
    func setBorderless() { textField.borderStyle = .none }
    func configureReturnKey(search: Bool = false, go: Bool = false) {
      if search { textField.returnKeyType = .search }
      if go { textField.returnKeyType = .go }
    }
    func dismissKeyboard() { textField.resignFirstResponder() }
  }

  extension NativeImage {
    func drawImage(in rect: CGRect) { draw(in: rect) }
  }

  extension NativeScrollPane {
    func hideHorizontalScroller() { scrollView.showsHorizontalScrollIndicator = false }
    func legacyHorizontalScrollerHeight(overflows: Bool) -> CGFloat { 0 }
  }

  extension WorkspaceTextStyle {
    var font: NativeFont {
      switch self {
      case .title: .preferredFont(forTextStyle: .title3)
      case .heading: .preferredFont(forTextStyle: .headline)
      case .body: .preferredFont(forTextStyle: .body)
      case .small: .preferredFont(forTextStyle: .callout)
      case .caption: .preferredFont(forTextStyle: .caption1)
      case .code: CodeTypography.shared.nativeFont(size: 12)
      }
    }
  }
#endif

enum WorkspaceTextStyle {
  case title, heading, body, small, caption, code
}

extension NativeLabel {
  convenience init(
    _ value: String = "", style: WorkspaceTextStyle, secondary: Bool = false, lines: Int = 0
  ) {
    self.init(value, font: style.font, secondary: secondary, lines: lines)
    enableDynamicType(style != .code)
  }

  convenience init(inline: AttributedString) { self.init(attributed: inline, selectable: true) }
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

/// Colors and metrics for the workspace views, matching the web UI's diff and file panels.
public enum WorkspaceTheme {
  /// The monospaced body font, sized by Settings › Appearance › Code typography.
  public static var code: NativeFont { CodeTypography.shared.nativeFont(size: 12) }
  /// The line-number gutter font.
  public static var gutter: NativeFont { CodeTypography.shared.nativeFont(size: 11) }
  /// Row height for one code line.
  public static var lineHeight: CGFloat { (17 * CodeTypography.shared.scale).rounded() }

  static var animates = !UserDefaults.standard.bool(forKey: "OmnigentDisableAnimations")

  /// Background of added lines.
  public static func addedBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.16, green: 0.33, blue: 0.20).withAlphaComponent(0.55)
      : rgb(red: 0.86, green: 0.97, blue: 0.88)
  }

  /// Background of removed lines.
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
    case nil: NativeColor.secondaryLabel.withAlphaComponent(0.06)
    }
  }

  /// The stronger tint marking the changed span of a paired line.
  public static func spanBackground(_ kind: DiffLineKind, _ scheme: InterfaceScheme) -> NativeColor
  {
    switch kind {
    case .added: NativeColor.systemGreen.withAlphaComponent(scheme == .dark ? 0.45 : 0.30)
    case .removed: NativeColor.systemRed.withAlphaComponent(scheme == .dark ? 0.45 : 0.25)
    case .context: .clear
    }
  }

  /// Background of hunk headers.
  public static func hunkBackground(_ scheme: InterfaceScheme) -> NativeColor {
    scheme == .dark
      ? rgb(red: 0.17, green: 0.20, blue: 0.30) : rgb(red: 0.93, green: 0.95, blue: 1.0)
  }

  /// Gutter background.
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
    case .unknown: .secondaryLabel
    }
  }

  /// The highlight of a search match.
  public static func matchBackground(_ scheme: InterfaceScheme) -> NativeColor {
    NativeColor.systemYellow.withAlphaComponent(scheme == .dark ? 0.35 : 0.45)
  }

  /// The color of a syntax token.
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
      case .type: (rgb(red: 0.36, green: 0.85, blue: 1.0), rgb(red: 0.04, green: 0.31, blue: 0.47))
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

struct PathMenu {
  typealias Command = WorkspaceCommand

  let path: String
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  var isFile = true
  var leadingCommands: [Command] = []

  static var fileManagerName: String { platformValue(mac: "Finder", touch: "Files") }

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

  var menuItems: [NativeMenuItem] {
    var items: [NativeMenuItem] = []
    for (groupIndex, group) in commandGroups.enumerated() {
      for (itemIndex, var command) in group.enumerated() {
        if groupIndex > 0 && itemIndex == 0 { command.separatorBefore = true }
        items.append(command)
      }
    }
    return items
  }

  var listActions: [NativeListAction] {
    menuItems.map { item in
      NativeListAction(
        title: item.title, symbol: item.symbol, identifier: item.identifier,
        isDestructive: item.isDestructive, isEnabled: item.isEnabled,
        separatorBefore: item.separatorBefore, perform: item.perform)
    }
  }
}
