import CoreGraphics
import Foundation
import OmnigentAuthUI
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - SidebarHeaderView

/// Cross-platform sidebar header: brand action, server switcher menu, and search/settings tools.
final class SidebarHeaderView: NativeLayoutView {
  fileprivate let brand = ContentButton(frame: .zero)
  fileprivate let server = NativeMenuButton()
  fileprivate let search = NativeButton(
    "", symbol: "magnifyingglass", id: "sidebar-search", iconOnly: true)
  fileprivate let settings = NativeButton(
    "", symbol: "gearshape", id: "sidebar-settings", iconOnly: true)
  private var newSession: (() -> Void)?
  private var openSearch: (() -> Void)?
  private var openSettings: (() -> Void)?
  fileprivate var serverSource: SidebarServerMenu?
  private var presentation: Presentation?
  private var rightToLeft = false
  fileprivate var brandSize = CGSize.zero
  fileprivate var serverSize = CGSize.zero

  fileprivate struct Presentation: Equatable {
    let brand: String
    let showsServer: Bool
    let server: String?
    let connected: Bool
    let statusColor: NativeColor
    let newSession: Bool
    let search: Bool
    let settings: Bool
    let locale: Locale
    let enabled: Bool
    let rightToLeft: Bool
    let size: InterfaceTextSize
    let bold: Bool
  }

  private struct Metrics: Equatable {
    var brand: CGSize
    var server: CGSize?
    var hasSearch: Bool
    var hasSettings: Bool
    var rightToLeft: Bool
  }

  private var metrics: Metrics {
    Metrics(
      brand: brandSize, server: server.isHidden ? nil : serverSize, hasSearch: !search.isHidden,
      hasSettings: !settings.isHidden, rightToLeft: rightToLeft)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    server.identify("server-switcher")
    server.items = { [weak self] in self?.serverMenuItems() ?? [] }
    search.onPress = { [weak self] in self?.openSearch?() }
    settings.onPress = { [weak self] in self?.openSettings?() }
    configurePlatformControls()
    for control in [brand, server, search, settings] as [NativeView] { addSubview(control) }
  }

  func show(state: SidebarViewState, actions: SidebarActions, in environment: NativeViewContext) {
    newSession = actions.sessions.newSession
    openSearch = environment.openCommandPalette.map { action in { action() } }
    openSettings = Self.settingsHandler(in: environment)
    let brandName = environment.appBranding?.name ?? AppBranding.defaultAppName
    let hasServer = !state.servers.isEmpty || actions.addServer != nil
    let current = state.currentServer
    let connected = current?.isConnected != false
    let tone = connected ? Theme.success : ThemeColor.secondary
    serverSource = SidebarServerMenu(
      state: state, actions: actions, locale: environment.locale,
      openSettingsScreen: environment.openSettingsScreen,
      openAppearanceSettings: environment.openAppearanceSettings,
      openNotificationSettings: environment.openNotificationSettings)
    let next = Presentation(
      brand: brandName, showsServer: hasServer, server: current?.name, connected: connected,
      statusColor: tone.resolve(in: environment), newSession: newSession != nil,
      search: openSearch != nil, settings: openSettings != nil, locale: environment.locale,
      enabled: environment.isEnabled, rightToLeft: environment.layoutDirection == .rightToLeft,
      size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold)
    guard next != presentation else { return }
    presentation = next
    let previous = metrics
    applyPlatformLayout(next)
    showBrand(next, in: environment)
    showServer(next, in: environment)
    showTools(next)
    rightToLeft = next.rightToLeft
    if metrics != previous {
      syncPlatformAccessibilityChildren()
      invalidateMeasurement()
    }
  }

  private func showBrand(_ next: Presentation, in environment: NativeViewContext) {
    let interactive = next.newSession
    applyPlatformBrand(next, interactive: interactive, in: environment)
    brand.isEnabled = next.enabled
    brand.setToolTip(
      interactive ? String(localized: "New session", locale: next.locale) : nil)
    brand.identify(interactive ? "sidebar-brand" : nil)
    brand.configureAccessibility(
      label: interactive
        ? String(localized: "\(next.brand), new session", locale: next.locale) : next.brand,
      role: interactive ? .button : .header)
  }

  private func showServer(_ next: Presentation, in environment: NativeViewContext) {
    server.isHidden = !next.showsServer
    guard !server.isHidden else { return }
    let display = next.server ?? String(localized: "Server", locale: next.locale)
    let dot = NativeImage.symbol("circle.fill", pointSize: 6, tint: next.statusColor)
    applyPlatformServer(display: display, dot: dot, in: environment)
    server.isEnabled = next.enabled
    let accessibleName = next.server ?? String(localized: "none", locale: next.locale)
    server.setToolTip(
      String(
        localized: "Server: \(accessibleName). Switch server or open its settings",
        locale: next.locale))
    server.configureAccessibility(
      id: "server-switcher",
      label: String(localized: "Server: \(accessibleName)", locale: next.locale),
      value: next.connected
        ? String(localized: "Connected", locale: next.locale)
        : String(localized: "Disconnected", locale: next.locale),
      help: String(
        localized: "Switches the server, connects another, or opens server settings",
        locale: next.locale))
  }

  private func showTools(_ next: Presentation) {
    search.isHidden = !next.search
    settings.isHidden = !next.settings
    search.isEnabled = next.enabled
    settings.isEnabled = next.enabled
    search.setTitle(String(localized: "Search", locale: next.locale))
    search.setHelp(String(localized: "Search (\u{2318}K)", locale: next.locale))
    settings.setTitle(String(localized: "Settings", locale: next.locale))
    settings.setHelp(String(localized: "Settings (\u{2318},)", locale: next.locale))
  }

  fileprivate var canRunServerAction: Bool {
    server.isEnabled && !server.isHidden && server.isAttachedToWindow
  }

  private func serverMenuItems() -> [NativeMenuItem] {
    guard let serverSource else { return [] }
    return serverSource.menuItems { [weak self] item in
      guard let self, canRunServerAction, let latest = self.serverSource else { return }
      item.perform(latest)
    }
  }

  @objc fileprivate func startSession() { newSession?() }

  private var toolsWidth: CGFloat {
    let target = Self.toolTarget
    if search.isHidden && settings.isHidden { return 0 }
    return search.isHidden || settings.isHidden ? target : 2 * target + Theme.Spacing.tiny
  }

  func frames(width: CGFloat?) -> SidebarHeaderFrames {
    SidebarHeaderFrames(
      width: width, brand: brandSize, server: server.isHidden ? nil : serverSize,
      tools: CGSize(width: toolsWidth, height: toolsWidth > 0 ? Self.toolTarget : 0),
      spacing: Theme.Spacing.small, rightToLeft: rightToLeft)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    frames(width: limit.width).size
  }

  override func arrange(in rect: CGRect) {
    let layout = frames(width: rect.width)
    let target = Self.toolTarget
    brand.place(in: layout.brand)
    if let frame = layout.server { server.place(in: frame) }
    let leading = layout.tools.minX
    let trailing = layout.tools.maxX - target
    func tool(at left: CGFloat) -> CGRect {
      CGRect(x: left, y: layout.tools.minY, width: target, height: target)
    }
    if !search.isHidden { search.place(in: tool(at: rightToLeft ? trailing : leading)) }
    if !settings.isHidden { settings.place(in: tool(at: rightToLeft ? leading : trailing)) }
  }
}

// MARK: - Platform Header & Mac Heading

#if os(macOS)
  extension SidebarHeaderView {
    fileprivate static let toolTarget: CGFloat = 22

    fileprivate static func settingsHandler(in environment: NativeViewContext) -> (() -> Void)? {
      environment.openSettingsPage.map { action in { action() } }
    }

    fileprivate func configurePlatformControls() {
      brand.isBordered = false
      brand.setButtonType(.momentaryPushIn)
      brand.font = .preferredFont(forTextStyle: .headline)
      brand.lineBreakMode = .byTruncatingTail
      brand.target = self
      brand.action = #selector(startSession)
      server.isBordered = false
      server.font = .preferredFont(forTextStyle: .caption1)
      server.imagePosition = .imageLeading
      (server.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      search.contentTintColor = .secondaryLabelColor
      settings.contentTintColor = .secondaryLabelColor
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    fileprivate func applyPlatformLayout(_ next: Presentation) {
      setAccessibilityLabel(String(localized: "Sidebar controls", locale: next.locale))
      let direction: NSUserInterfaceLayoutDirection = next.rightToLeft ? .rightToLeft : .leftToRight
      brand.userInterfaceLayoutDirection = direction
      server.userInterfaceLayoutDirection = direction
    }

    fileprivate func applyPlatformBrand(
      _ next: Presentation, interactive: Bool, in environment: NativeViewContext
    ) {
      if brand.title != next.brand {
        brand.title = next.brand
        brandSize = brand.intrinsicContentSize
      }
      brand.refusesFirstResponder = !interactive
      brand.action = interactive ? #selector(startSession) : nil
    }

    fileprivate func applyPlatformServer(
      display: String, dot: NSImage?, in environment: NativeViewContext
    ) {
      let face = server.item(at: 0)
      if face?.title != display { face?.title = display }
      face?.image = dot
      server.synchronizeTitleAndSelectedItem()
      serverSize = server.intrinsicContentSize
      serverSize.width = min(serverSize.width, Theme.Control.serverNameWidth + 28)
    }

    fileprivate func syncPlatformAccessibilityChildren() {
      setAccessibilityChildren([brand, server, search, settings].filter { !$0.isHidden })
    }
  }

  typealias MacSidebarHeadingSource = SidebarHeadingSource
  typealias SidebarHeadingMenu = NSMenu

  final class MacSidebarHeadingCell: NSTableCellView {
    private let name = NSTextField(labelWithString: "")
    private let activity = SidebarActivityView()
    private let disclosure = MacSidebarHeadingButton()
    private var controls: [MacSidebarHeadingButton] = []
    private var overflow: MacSidebarHeadingButton?
    private var inlineCount: Int?
    private var source: MacSidebarHeadingSource?
    private var environment = NativeViewContext()
    private let observation = SidebarHiddenActivity()
    private var targeted = false

    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: max(
          Theme.Control.sidebarRow, name.intrinsicContentSize.height + Theme.Spacing.small))
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      name.lineBreakMode = .byTruncatingTail
      name.setAccessibilityElement(false)
      activity.isHidden = true
      for view in [name, activity, disclosure] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MacSidebarHeadingSource, environment: NativeViewContext, fontSize: CGFloat) {
      if (source?.drop == nil) != (next.drop == nil) {
        if next.drop != nil { registerForDraggedTypes([.string]) } else { unregisterDraggedTypes() }
      }
      if source?.title != next.title {
        observation.cancel()
        showMarker(nil)
      }
      if source?.title != next.title || next.drop == nil { setTargeted(false) }
      source = next
      self.environment = environment
      if name.stringValue != next.title { name.stringValue = next.title }
      let alignment: NSTextAlignment = environment.layoutDirection == .rightToLeft ? .right : .left
      if name.alignment != alignment { name.alignment = alignment }
      name.textColor = Theme.mutedText.resolve(in: environment)
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      setAccessibilityLabel(next.title)
      configureControls(next)
      updateMarker()
      needsLayout = true
    }

    private func configureControls(_ next: MacSidebarHeadingSource) {
      while controls.count < next.controls.count {
        let control = MacSidebarHeadingButton()
        controls.append(control)
        addSubview(control)
      }
      while controls.count > next.controls.count { controls.removeLast().removeFromSuperview() }
      for (button, control) in zip(controls, next.controls) {
        button.show(control, environment: environment)
      }
      disclosure.show(next.disclosure, environment: environment)
      disclosure.setAccessibilityExpanded(next.expanded)
      if next.controls.count > 1 { configureOverflow(for: next.title) }
      inlineCount = nil
    }

    private func updateMarker() {
      if !activity.isHidden { showMarker(activity.marker) }
      if unsafe window != nil { observeMarker() }
    }

    private func observeMarker() {
      observation.show(source?.marker) { [weak self] in self?.showMarker($0) }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if unsafe window == nil { observation.cancel() } else { observeMarker() }
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      observation.cancel()
      setTargeted(false)
    }

    private func showMarker(_ marker: SidebarMarker?) {
      if let marker {
        activity.show(marker, in: environment, help: marker.defaultHelp)
      }
      activity.isHidden = marker == nil
      setAccessibilityValue(marker?.accessibilityText)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      observation.startIfNeeded()
      let inset = Theme.Spacing.medium
      let buttonWidth = max(Theme.Control.target, ceil(name.intrinsicContentSize.height))
      let gap = Theme.Spacing.tiny
      let rtl = environment.layoutDirection == .rightToLeft
      func slot(_ leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor(bounds.midY - height / 2),
          width: width, height: height)
      }
      var trailing = max(inset, bounds.width - inset - buttonWidth)
      disclosure.frame = slot(trailing, width: buttonWidth, height: bounds.height)
      let mark = activity.isHidden ? CGSize.zero : activity.idealSize
      let markRoom = mark.width > 0 ? mark.width + Theme.Spacing.extraSmall : 0
      // A truncating NSTextField also needs the two-point drawing inset on both ends.
      let titleWidth = ceil(name.intrinsicContentSize.width) + 4
      let room = trailing - inset - Theme.Spacing.extraSmall - titleWidth - markRoom
      let capacity = max(1, Int(floor(room / (buttonWidth + gap))))
      let count = controls.count <= capacity ? controls.count : capacity - 1
      updateControls(inline: count)
      if let overflow, !overflow.isHidden {
        trailing -= gap + buttonWidth
        overflow.frame = slot(trailing, width: buttonWidth, height: bounds.height)
      }
      for button in controls.prefix(count).reversed() {
        trailing -= gap + buttonWidth
        button.frame = slot(trailing, width: buttonWidth, height: bounds.height)
      }
      let width = max(0, trailing - inset - Theme.Spacing.extraSmall - markRoom)
      name.frame = slot(inset, width: width, height: ceil(name.intrinsicContentSize.height))
      if !activity.isHidden {
        let leading = inset + min(titleWidth, width) + Theme.Spacing.extraSmall
        activity.frame = slot(leading, width: mark.width, height: mark.height)
      }
    }

    private func configureOverflow(for section: String) {
      let button = overflow ?? MacSidebarHeadingButton()
      if overflow == nil {
        overflow = button
        addSubview(button)
      }
      let title = String(localized: "\(section) actions", locale: environment.locale)
      button.show(
        .init(
          id: "sidebar-more-\(section)", title: title, symbol: "ellipsis",
          menu: { [weak self] locale in
            let menu = NSMenu.sidebarMenu(title)
            self?.addOverflowItems(to: menu, locale: locale)
            return menu
          }),
        environment: environment)
    }

    private func addOverflowItems(to menu: NSMenu, locale: Locale) {
      guard let source, let inlineCount else { return }
      for control in source.controls.dropFirst(inlineCount) {
        if let submenu = control.menu?(locale) {
          let item = menu.addItem(withTitle: control.title, action: nil, keyEquivalent: "")
          submenu.title = control.title
          item.submenu = submenu
          item.setAccessibilityIdentifier(control.id)
        } else if let press = control.press {
          menu.sidebarAction(control.title, symbol: control.symbol, identifier: control.id) {
            press()
          }
        }
      }
    }

    private func updateControls(inline count: Int) {
      guard count != inlineCount else { return }
      inlineCount = count
      for (index, control) in controls.enumerated() { control.isHidden = index >= count }
      var children = Array(controls.prefix(count))
      if let overflow {
        overflow.isHidden = count == controls.count
        if !overflow.isHidden { children.append(overflow) }
      }
      setAccessibilityChildren(children + [disclosure])
    }

    private func setTargeted(_ value: Bool) {
      guard targeted != value else { return }
      targeted = value
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard targeted else { return }
      ThemeColor.border.resolve(in: environment).setStroke()
      let edge = NSBezierPath(
        roundedRect: bounds.insetBy(dx: Theme.Spacing.medium, dy: 1),
        xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
      edge.lineWidth = 1.5
      edge.stroke()
    }

    private func dragItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      source?.drop != nil ? sender.sidebarDragItem : nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard dragItem(sender) != nil else { return [] }
      let operation = sender.sidebarDropOperation
      setTargeted(!operation.isEmpty)
      return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { setTargeted(false) }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      setTargeted(false)
      guard let item = dragItem(sender) else { return false }
      return source?.drop?(item) == true
    }
  }

  final class MacSidebarHeadingButton: NSButton {
    private var control: MacSidebarHeadingSource.Control?
    private var locale = Locale.current

    override init(frame: NSRect) {
      super.init(frame: frame)
      configureSidebarIcon(target: self, action: #selector(activate))
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MacSidebarHeadingSource.Control, environment: NativeViewContext) {
      if control?.symbol != next.symbol {
        image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)
      }
      control = next
      locale = environment.locale
      isEnabled = environment.isEnabled
      toolTip = next.title
      setAccessibilityLabel(next.title)
      setAccessibilityIdentifier(next.id)
      setAccessibilityHelp(next.hint)
      setAccessibilityRole(next.menu == nil ? .button : .popUpButton)
    }

    private func currentMenu() -> NSMenu? { control?.menu?(locale) }

    override func menu(for event: NSEvent) -> NSMenu? { currentMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let menu = currentMenu() else { return false }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
      return true
    }

    @objc private func activate() {
      if let press = control?.press { press() } else { _ = accessibilityPerformShowMenu() }
    }
  }

  extension NSMenu {
    static func sidebarMenu(_ title: String = "") -> NSMenu {
      let menu = NSMenu(title: title)
      menu.autoenablesItems = false
      return menu
    }

    func addSidebarSeparator() {
      if numberOfItems > 0 { addItem(.separator()) }
    }

    func addSidebarHeader(_ title: String) {
      addItem(.separator())
      addItem(.sectionHeader(title: title))
    }

    func sidebarSubmenu(_ title: String, symbol: String? = nil, enabled: Bool = true) -> NSMenu {
      let item = addItem(withTitle: title, action: nil, keyEquivalent: "")
      let submenu = Self.sidebarMenu(title)
      item.submenu = submenu
      if let symbol {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      }
      item.isEnabled = enabled
      return submenu
    }

    @discardableResult func sidebarAction(
      _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
      identifier: String? = nil, destructive: Bool = false,
      perform: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let item = NSMenuItem.action(
        title: title, symbol: symbol, identifier: identifier, perform: perform)
      item.state = checked ? .on : .off
      item.isEnabled = enabled
      if destructive {
        item.attributedTitle = NSAttributedString(
          string: title, attributes: [.foregroundColor: NSColor.systemRed])
      }
      addItem(item)
      return item
    }
  }

  extension ProjectMenu {
    func nativeMenu(in environment: NativeViewContext) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      populate(menu, in: environment)
      return menu
    }
  }
#else
  extension SidebarHeaderView {
    fileprivate static let toolTarget: CGFloat = 28

    fileprivate static func settingsHandler(in environment: NativeViewContext) -> (() -> Void)? {
      nil
    }

    fileprivate func configurePlatformControls() {
      brand.setTitleColor(.label, for: .normal)
      brand.titleLabel?.lineBreakMode = .byTruncatingTail
      brand.addTarget(self, action: #selector(startSession), for: .primaryActionTriggered)
      brand.isPointerInteractionEnabled = true
      server.isPointerInteractionEnabled = true
      server.menu = UIMenu.deferred { [weak self] in self?.serverUIElements() ?? [] }
      search.tintColor = .secondaryLabel
      settings.tintColor = .secondaryLabel
    }

    fileprivate func applyPlatformLayout(_ next: Presentation) {
      semanticContentAttribute = next.rightToLeft ? .forceRightToLeft : .forceLeftToRight
      server.semanticContentAttribute = semanticContentAttribute
    }

    fileprivate func applyPlatformBrand(
      _ next: Presentation, interactive: Bool, in environment: NativeViewContext
    ) {
      brand.titleLabel?.font = environment.font(.headline)
      brand.setTitle(next.brand, for: .normal)
      brandSize = brand.titleLabel?.intrinsicContentSize ?? .zero
      brand.isUserInteractionEnabled = interactive
    }

    fileprivate func applyPlatformServer(
      display: String, dot: UIImage?, in environment: NativeViewContext
    ) {
      let font = environment.font(.caption1)
      var config = UIButton.Configuration.plain()
      config.title = display
      config.image = dot
      config.imagePadding = Theme.Spacing.extraSmall
      config.contentInsets = .zero
      config.titleLineBreakMode = .byTruncatingMiddle
      config.baseForegroundColor = .secondaryLabel
      config.titleTextAttributesTransformer = .init { input in
        var output = input
        output.font = font
        return output
      }
      server.configuration = config
      let measured = server.intrinsicContentSize
      serverSize = CGSize(
        width: min(measured.width, Theme.Control.serverNameWidth + 16), height: measured.height)
    }

    fileprivate func syncPlatformAccessibilityChildren() {}

    private func serverUIElements() -> [UIMenu] {
      guard let serverSource else { return [] }
      return serverSource.groups.compactMap { group in
        guard !group.items.isEmpty else { return nil }
        let actions = group.items.map { item in
          let action = UIAction(
            title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
            attributes: item.enabled ? [] : .disabled, state: item.checked ? .on : .off
          ) { [weak self] _ in
            guard let self, canRunServerAction, let latest = self.serverSource else { return }
            item.perform(latest)
          }
          action.accessibilityIdentifier = item.identifier
          return action
        }
        return UIMenu(title: group.title ?? "", options: .displayInline, children: actions)
      }
    }
  }

  extension ProjectMenu {
    func nativeMenu(
      in environment: NativeViewContext, isCurrent: @escaping @MainActor () -> Bool
    ) -> UIMenu {
      let menu = SidebarHeadingMenu.sidebarMenu()
      populate(menu, in: environment)
      return UIMenu(children: menu.elements(isCurrent))
    }
  }
#endif

// MARK: - SidebarHeadingSource

struct SidebarHeadingSource {
  struct Control {
    let id: String
    let title: String
    let symbol: String
    var hint: String?
    var press: (() -> Void)?
    var menu: ((Locale) -> SidebarHeadingMenu)?
  }

  let title: String
  let expanded: Bool
  let toggle: () -> Void
  var controls: [Control] = []
  var marker: SidebarHiddenMarker?
  var drop: ((SidebarDragItem) -> Bool)?

  init(title: String, expansion: NativeValue<Bool>) {
    self.title = title
    expanded = expansion.wrappedValue
    toggle = { expansion.wrappedValue.toggle() }
  }

  var disclosure: Control {
    Control(
      id: "sidebar-disclosure-\(title)", title: "\(expanded ? "Collapse" : "Expand") \(title)",
      symbol: expanded ? "chevron.down" : "chevron.forward", press: toggle)
  }
}

extension SidebarView {
  func heading(_ section: SidebarSections.Section, expanded: NativeValue<Bool>)
    -> SidebarHeadingSource
  {
    var source = SidebarHeadingSource(title: section.title, expansion: expanded)
    if !source.expanded { source.marker = sectionMarker(section) }
    if !isBulkSelecting, let target = dropHandler.sectionTarget(section) {
      source.drop = { dropHandler.drop($0, on: target) }
    }
    if section.isPinned, !isBulkSelecting, let set = actions.setGroupSort {
      source.controls.append(
        .init(
          id: "sidebar-sort-pinned", title: "Sort pinned sessions",
          symbol: "arrow.up.arrow.down",
          menu: { locale in
            GroupSortPicker(sort: state.sort(of: .pinned)) { set(.pinned, $0) }.sectionMenu(
              locale: locale)
          }))
    }
    if section.isProjects, !isBulkSelecting { source.controls += projectHeadingControls }
    if section.showsDisplayMenu { addSessionControls(to: &source) }
    return source
  }

  var projectHeadingControls: [SidebarHeadingSource.Control] {
    var controls: [SidebarHeadingSource.Control] = []
    if actions.createProject != nil {
      controls.append(
        .init(
          id: "sidebar-new-project", title: "New project",
          symbol: "plus", press: { paletteControls.beginNewProject() }))
    }
    if !state.projects.isEmpty {
      controls.append(
        .init(
          id: "project-list-actions", title: "Project list actions",
          symbol: "ellipsis", menu: { paletteControls.projectsMenu.sectionMenu(locale: $0) }))
    }
    return controls
  }

  private func addSessionControls(to source: inout SidebarHeadingSource) {
    if !isBulkSelecting {
      if let new = actions.sessions.newSession {
        source.controls.append(
          .init(
            id: "sessions-new-session", title: "New session",
            symbol: "plus.bubble", press: new))
      }
      source.controls.append(
        .init(
          id: "toggle-selection-mode", title: "Select sessions",
          symbol: "checklist", press: beginSessionSelection))
    }
    if let set = actions.setDisplay {
      source.controls.append(
        .init(
          id: "sidebar-display-menu", title: "Group, sort, and filter sessions",
          symbol: "line.3.horizontal.decrease",
          hint: "Chooses which sessions show, how they are grouped and sorted",
          menu: { DisplayMenu(state: state, actions: actions, set: set).sectionMenu(locale: $0) })
      )
    }
  }
}

// MARK: - SidebarSectionMenus

extension GroupSortPicker {
  func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
    let menu = SidebarHeadingMenu.sidebarMenu()
    menu.addSidebarHeader(String(localized: "Sort sessions by", locale: locale))
    menu.addSidebarChoices(SessionGroupSort.allCases.map { ($0, $0.title) }, selection: selection)
    menu.addSidebarSeparator()
    return menu
  }
}

extension ProjectsHeaderMenu {
  func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
    let menu = SidebarHeadingMenu.sidebarMenu()
    if let sortSelection {
      let sort = menu.sidebarSubmenu(
        String(localized: "Sort projects by", locale: locale), enabled: state.projectSort != nil)
      sort.addSidebarChoices(
        ProjectSort.allCases.map { ($0, $0.title) }, selection: sortSelection,
        enabled: state.projectSort != nil)
    }
    for command in listActions {
      menu.sidebarAction(
        String(localized: String.LocalizationValue(command.title), locale: locale),
        symbol: command.symbol, perform: command.run)
    }
    return menu
  }
}

extension ProjectMenu {
  fileprivate func populate(_ menu: SidebarHeadingMenu, in environment: NativeViewContext) {
    let enabled = environment.isEnabled
    func localized(_ title: String) -> String {
      String(localized: String.LocalizationValue(title), locale: environment.locale)
    }
    for command in commands {
      menu.sidebarAction(
        localized(command.title), symbol: command.symbol, enabled: enabled, perform: command.run)
    }
    if let sortPicker {
      menu.sidebarSubmenu(localized(sortPicker.title), enabled: enabled).addSidebarChoices(
        SessionGroupSort.allCases.map { ($0, localized($0.title)) },
        selection: sortPicker.selection, enabled: enabled)
    }
    if let showAll {
      menu.sidebarAction(
        localized("Show All Sessions"), checked: showAll.wrappedValue, enabled: enabled
      ) { showAll.wrappedValue.toggle() }
    }
    if let moveMenu {
      let move = menu.sidebarSubmenu(
        localized(moveMenu.title), symbol: "arrow.up.arrow.down", enabled: enabled)
      let items = moveMenu.items()
      for choice in ProjectMove.allCases {
        let moved = items.moved(moveMenu.id, choice)
        move.sidebarAction(localized(choice.title), enabled: enabled && !moved.isEmpty) {
          moveMenu.save(moved)
        }
      }
    }
    if let deleteCommand {
      menu.addSidebarSeparator()
      menu.sidebarAction(
        localized(deleteCommand.title), symbol: deleteCommand.symbol, enabled: enabled,
        destructive: true, perform: deleteCommand.run)
    }
  }
}

extension DisplayMenu {
  func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
    let menu = SidebarHeadingMenu.sidebarMenu()
    let items = displayItems
    menu.sidebarSubmenu(String(localized: "Grouping", locale: locale)).addSidebarChoices(
      SessionGrouping.allCases.map { ($0, $0.title) }, selection: items.binding(\.groupBy))
    menu.sidebarSubmenu(String(localized: "Display", locale: locale)).addSidebarChoices(
      items.scopes.map { ($0, $0.title) }, selection: items.binding(\.show))
    menu.sidebarSubmenu(String(localized: "Ordering", locale: locale)).addSidebarChoices(
      SessionSort.allCases.map { ($0, $0.title) }, selection: items.binding(\.sortBy))
    menu.addSidebarSeparator()
    let details = menu.sidebarSubmenu(String(localized: "Show", locale: locale))
    for detail in SessionRowDetail.allCases {
      let selected = items.detailBinding(detail)
      details.sidebarAction(detail.title, checked: selected.wrappedValue) {
        selected.wrappedValue.toggle()
      }
    }
    savedViews?.append(to: menu, locale: locale)
    return menu
  }
}

extension SidebarSavedViewMenu {
  fileprivate func append(to menu: SidebarHeadingMenu, locale: Locale) {
    let filters = menu.sidebarSubmenu(String(localized: "Filters", locale: locale))
    filters.sidebarSubmenu(String(localized: "Pull request", locale: locale)).addSidebarChoices(
      SidebarSessionFilters.PullRequest.allCases.map { ($0, $0.label) },
      selection: binding(\.pullRequest))
    filters.sidebarSubmenu(String(localized: "Status", locale: locale)).addSidebarChoices(
      state.statusChoices.map { ($0.id, $0.label(locale: locale)) }, selection: binding(\.status))
    filters.sidebarSubmenu(String(localized: "Harness", locale: locale)).addSidebarChoices(
      state.harnessChoices.map { ($0.id, $0.label(locale: locale)) },
      selection: binding(\.harness))
    filters.sidebarSubmenu(String(localized: "Project", locale: locale)).addSidebarChoices(
      state.projectChoices.map { ($0.id, $0.label(locale: locale)) },
      selection: binding(\.project))
    filters.sidebarAction(
      String(localized: "Clear Filters", locale: locale), enabled: state.savedFilters != .init()
    ) { actions.choose(.init()) }

    let saved = menu.sidebarSubmenu(String(localized: "Saved Views", locale: locale))
    for view in state.savedViews {
      saved.sidebarAction(view.name, checked: state.matches(view)) { actions.apply(view.id) }
    }
    saved.sidebarAction(
      String(localized: "Save Current View…", locale: locale)
    ) { actions.save() }
    if !state.savedViews.isEmpty {
      let delete = saved.sidebarSubmenu(String(localized: "Delete Saved View", locale: locale))
      for view in state.savedViews {
        delete.sidebarAction(view.name) { actions.delete(view.id) }
      }
    }
  }
}

extension SidebarHeadingMenu {
  func addSidebarChoices<Value: Equatable>(
    _ choices: [(Value, String)], selection: NativeValue<Value>, enabled: Bool = true
  ) {
    let current = selection.wrappedValue
    for (value, title) in choices {
      sidebarAction(title, checked: value == current, enabled: enabled) {
        if selection.wrappedValue != value { selection.wrappedValue = value }
      }
    }
  }
}
