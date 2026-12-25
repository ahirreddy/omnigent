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

final class SidebarHeaderView: NativeLayoutView {
  #if os(macOS)
    private static let toolTarget: CGFloat = 22
  #else
    private static let toolTarget: CGFloat = 28
  #endif
  private let brand = ContentButton(frame: .zero)
  private let server = NativeMenuButton()
  private let search = NativeButton(
    "", symbol: "magnifyingglass", id: "sidebar-search", iconOnly: true)
  private let settings = NativeButton(
    "", symbol: "gearshape", id: "sidebar-settings", iconOnly: true)
  private var newSession: (() -> Void)?
  private var openSearch: (() -> Void)?
  private var openSettings: (() -> Void)?
  private var serverSource: SidebarServerMenu?
  private var presentation: Presentation?
  private var rightToLeft = false
  private var brandSize = CGSize.zero
  private var serverSize = CGSize.zero

  private struct Presentation: Equatable {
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

  override init(frame: CGRect) {
    super.init(frame: frame)
    server.identify("server-switcher")
    server.items = { [weak self] in self?.serverMenuItems() ?? [] }
    search.onPress = { [weak self] in self?.openSearch?() }
    settings.onPress = { [weak self] in self?.openSettings?() }
    #if os(macOS)
      (brand.isBordered, brand.font, brand.lineBreakMode, brand.target, brand.action) = (
        false, .preferredFont(forTextStyle: .headline), .byTruncatingTail, self,
        #selector(startSession)
      )
      brand.setButtonType(.momentaryPushIn)
      (server.isBordered, server.font, server.imagePosition) = (
        false, .preferredFont(forTextStyle: .caption1), .imageLeading
      )
      (server.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      (search.contentTintColor, settings.contentTintColor) = (
        .secondaryLabelColor, .secondaryLabelColor
      )
      configureAccessibility(role: .group, isElement: true)
    #else
      brand.setTitleColor(.label, for: .normal)
      brand.titleLabel?.lineBreakMode = .byTruncatingTail
      brand.addTarget(self, action: #selector(startSession), for: .primaryActionTriggered)
      (brand.isPointerInteractionEnabled, server.isPointerInteractionEnabled) = (true, true)
      server.menu = UIMenu.deferred { [weak self] in self?.serverUIElements() ?? [] }
      (search.tintColor, settings.tintColor) = (.secondaryLabel, .secondaryLabel)
    #endif
    for control in [brand, server, search, settings] as [NativeView] { addSubview(control) }
  }

  func show(state: SidebarViewState, actions: SidebarActions, in environment: NativeViewContext) {
    newSession = actions.sessions.newSession
    openSearch = environment.openCommandPalette.map { palette in { palette() } }
    #if os(macOS)
      openSettings = environment.openSettingsPage.map { action in { action() } }
    #else
      openSettings = nil
    #endif
    let current = state.currentServer
    let connected = current?.isConnected != false
    serverSource = SidebarServerMenu(
      state: state, actions: actions, locale: environment.locale,
      openSettingsScreen: environment.openSettingsScreen,
      openAppearanceSettings: environment.openAppearanceSettings,
      openNotificationSettings: environment.openNotificationSettings)
    let next = Presentation(
      brand: environment.appBranding?.name ?? AppBranding.defaultAppName,
      showsServer: !state.servers.isEmpty || actions.addServer != nil, server: current?.name,
      connected: connected,
      statusColor: (connected ? Theme.success : ThemeColor.secondary).resolve(in: environment),
      newSession: newSession != nil, search: openSearch != nil, settings: openSettings != nil,
      locale: environment.locale, enabled: environment.isEnabled,
      rightToLeft: environment.layoutDirection == .rightToLeft,
      size: environment.dynamicTypeSize, bold: environment.legibilityWeight == .bold)
    guard next != presentation else { return }
    presentation = next
    let (prevBrand, prevServer, prevTools) = (
      brandSize, server.isHidden ? nil : serverSize,
      (search.isHidden, settings.isHidden, rightToLeft)
    )
    #if os(macOS)
      setAccessibilityLabel(String(localized: "Sidebar controls", locale: next.locale))
      let direction: NSUserInterfaceLayoutDirection = next.rightToLeft ? .rightToLeft : .leftToRight
      (brand.userInterfaceLayoutDirection, server.userInterfaceLayoutDirection) = (
        direction, direction
      )
    #else
      semanticContentAttribute = next.rightToLeft ? .forceRightToLeft : .forceLeftToRight
      server.semanticContentAttribute = semanticContentAttribute
    #endif
    showBrand(next, in: environment)
    showServer(next, in: environment)
    showTools(next)
    rightToLeft = next.rightToLeft
    if prevBrand != brandSize || prevServer != (server.isHidden ? nil : serverSize)
      || prevTools != (search.isHidden, settings.isHidden, rightToLeft)
    {
      #if os(macOS)
        setAccessibleElements([brand, server, search, settings].filter { !$0.isHidden })
      #endif
      invalidateMeasurement()
    }
  }

  private func showBrand(_ next: Presentation, in environment: NativeViewContext) {
    let interactive = next.newSession
    #if os(macOS)
      if brand.title != next.brand {
        brand.title = next.brand
        brandSize = brand.intrinsicContentSize
      }
      (brand.refusesFirstResponder, brand.action) = (
        !interactive, interactive ? #selector(startSession) : nil
      )
    #else
      brand.titleLabel?.font = environment.font(.headline)
      brand.setTitle(next.brand, for: .normal)
      (brandSize, brand.isUserInteractionEnabled) = (
        brand.titleLabel?.intrinsicContentSize ?? .zero, interactive
      )
    #endif
    brand.isEnabled = next.enabled
    brand.setToolTip(interactive ? String(localized: "New session", locale: next.locale) : nil)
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
    #if os(macOS)
      let face = server.item(at: 0)
      if face?.title != display { face?.title = display }
      face?.image = dot
      server.synchronizeTitleAndSelectedItem()
      serverSize = server.intrinsicContentSize
      serverSize.width = min(serverSize.width, Theme.Control.serverNameWidth + 28)
    #else
      let font = environment.font(.caption1)
      var config = UIButton.Configuration.plain()
      (
        config.title, config.image, config.imagePadding, config.contentInsets,
        config.titleLineBreakMode, config.baseForegroundColor
      ) = (display, dot, Theme.Spacing.extraSmall, .zero, .byTruncatingMiddle, .secondaryLabel)
      config.setFont(font)
      server.configuration = config
      let measured = server.intrinsicContentSize
      serverSize = CGSize(
        width: min(measured.width, Theme.Control.serverNameWidth + 16), height: measured.height)
    #endif
    server.isEnabled = next.enabled
    let name = next.server ?? String(localized: "none", locale: next.locale)
    server.setToolTip(
      String(
        localized: "Server: \(name). Switch server or open its settings", locale: next.locale))
    server.configureAccessibility(
      id: "server-switcher", label: String(localized: "Server: \(name)", locale: next.locale),
      value: String(localized: next.connected ? "Connected" : "Disconnected", locale: next.locale),
      help: String(
        localized: "Switches the server, connects another, or opens server settings",
        locale: next.locale))
  }

  private func showTools(_ next: Presentation) {
    (search.isHidden, settings.isHidden, search.isEnabled, settings.isEnabled) = (
      !next.search, !next.settings, next.enabled, next.enabled
    )
    search.setTitle(String(localized: "Search", locale: next.locale))
    search.setHelp(String(localized: "Search (\u{2318}K)", locale: next.locale))
    settings.setTitle(String(localized: "Settings", locale: next.locale))
    settings.setHelp(String(localized: "Settings (\u{2318},)", locale: next.locale))
  }

  private var canRunServerAction: Bool {
    server.isEnabled && !server.isHidden && server.isAttachedToWindow
  }

  private func serverMenuItems() -> [NativeMenuItem] {
    serverSource?.menuItems { [weak self] item in
      guard let self, canRunServerAction, let latest = serverSource else { return }
      item.perform(latest)
    } ?? []
  }

  #if os(iOS)
    private func serverUIElements() -> [UIMenu] {
      guard let serverSource else { return [] }
      return serverSource.groups.compactMap { group in
        guard !group.items.isEmpty else { return nil }
        return UIMenu(
          title: group.title ?? "", options: .displayInline,
          children: group.items.map { item in
            let action = UIAction(
              title: item.title, image: item.symbol.flatMap { UIImage(systemName: $0) },
              attributes: item.enabled ? [] : .disabled, state: item.checked ? .on : .off
            ) { [weak self] _ in
              guard let self, canRunServerAction, let latest = serverSource else { return }
              item.perform(latest)
            }
            action.accessibilityIdentifier = item.identifier
            return action
          })
      }
    }
  #endif

  @objc private func startSession() { newSession?() }

  private var toolsWidth: CGFloat {
    if search.isHidden && settings.isHidden { return 0 }
    return search.isHidden || settings.isHidden
      ? Self.toolTarget : 2 * Self.toolTarget + Theme.Spacing.tiny
  }

  func frames(width: CGFloat?) -> SidebarHeaderFrames {
    SidebarHeaderFrames(
      width: width, brand: brandSize, server: server.isHidden ? nil : serverSize,
      tools: CGSize(width: toolsWidth, height: toolsWidth > 0 ? Self.toolTarget : 0),
      spacing: Theme.Spacing.small, rightToLeft: rightToLeft)
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { frames(width: limit.width).size }

  override func arrange(in rect: CGRect) {
    let (layout, target) = (frames(width: rect.width), Self.toolTarget)
    brand.place(in: layout.brand)
    if let frame = layout.server { server.place(in: frame) }
    let (leading, trailing) = (layout.tools.minX, layout.tools.maxX - target)
    if !search.isHidden {
      search.place(
        x: rightToLeft ? trailing : leading, y: layout.tools.minY, width: target, height: target)
    }
    if !settings.isHidden {
      settings.place(
        x: rightToLeft ? leading : trailing, y: layout.tools.minY, width: target, height: target)
    }
  }
}

#if os(macOS)
  typealias MacSidebarHeadingSource = SidebarHeadingSource
  typealias SidebarHeadingMenu = NSMenu

  final class MacSidebarHeadingCell: NSTableCellView {
    private let name = NativeLabel("", lines: 1)
    private let badge = SidebarHiddenBadgeView(frame: .zero)
    private let disclosure = MacSidebarHeadingButton()
    private var controls: [MacSidebarHeadingButton] = []
    private var overflow: MacSidebarHeadingButton?
    private var inlineCount: Int?
    private var source: SidebarHeadingSource?
    private var environment = NativeViewContext()
    private var targeted = false

    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: max(
          Theme.Control.sidebarRow, name.intrinsicContentSize.height + Theme.Spacing.small))
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      configureAccessibility(role: .group, isElement: true)
      name.configureAccessibility(isElement: false)
      badge.onMarkerChange = { [weak self] marker in
        self?.setAccessibilityValue(marker?.accessibilityText)
        self?.needsLayout = true
      }
      for view in [name, badge, disclosure] as [NSView] { addSubview(view) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ next: SidebarHeadingSource, environment: NativeViewContext, fontSize: CGFloat) {
      if (source?.drop == nil) != (next.drop == nil) {
        if next.drop != nil { registerForDraggedTypes([.string]) } else { unregisterDraggedTypes() }
      }
      if source?.title != next.title || next.drop == nil { setTargeted(false) }
      (source, self.environment) = (next, environment)
      if name.value != next.title { name.value = next.title }
      name.align(environment.layoutDirection == .rightToLeft ? .right : .left)
      name.textColor = Theme.mutedText.resolve(in: environment)
      let font = NSFont.systemFont(
        ofSize: fontSize, weight: environment.legibilityWeight == .bold ? .semibold : .medium)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      setAccessibilityLabel(next.title)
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
      badge.show(key: next.title, hidden: next.marker, in: environment)
      needsLayout = true
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      badge.clear()
      setTargeted(false)
    }

    override func layout() {
      super.layout()
      badge.startIfNeeded()
      let (inset, gap, rtl) = (
        Theme.Spacing.medium, Theme.Spacing.tiny, environment.layoutDirection == .rightToLeft
      )
      let buttonWidth = max(Theme.Control.target, ceil(name.intrinsicContentSize.height))
      func slot(_ leading: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - leading - width : leading, y: floor(bounds.midY - height / 2),
          width: width, height: height)
      }
      var trailing = max(inset, bounds.width - inset - buttonWidth)
      disclosure.frame = slot(trailing, buttonWidth, bounds.height)
      let mark = badge.isHidden ? CGSize.zero : badge.activity.idealSize
      let markRoom = mark.width > 0 ? mark.width + Theme.Spacing.extraSmall : 0
      // NSTextField adds a two-point horizontal drawing inset on both sides.
      let titleWidth = ceil(name.intrinsicContentSize.width) + 4
      let count = SidebarHeadingSource.inlineCount(
        total: controls.count,
        room: trailing - inset - Theme.Spacing.extraSmall - titleWidth - markRoom,
        slotWidth: buttonWidth + gap)
      if count != inlineCount {
        inlineCount = count
        for (index, control) in controls.enumerated() { control.isHidden = index >= count }
        var children = Array(controls.prefix(count))
        if let overflow {
          overflow.isHidden = count == controls.count
          if !overflow.isHidden { children.append(overflow) }
        }
        setAccessibleElements(children + [disclosure])
      }
      if let overflow, !overflow.isHidden {
        trailing -= gap + buttonWidth
        overflow.frame = slot(trailing, buttonWidth, bounds.height)
      }
      for button in controls.prefix(count).reversed() {
        trailing -= gap + buttonWidth
        button.frame = slot(trailing, buttonWidth, bounds.height)
      }
      let width = max(0, trailing - inset - Theme.Spacing.extraSmall - markRoom)
      name.frame = slot(inset, width, ceil(name.intrinsicContentSize.height))
      if !badge.isHidden {
        badge.frame = slot(
          inset + min(titleWidth, width) + Theme.Spacing.extraSmall, mark.width, mark.height)
      }
    }

    private func configureOverflow(for section: String) {
      let button = overflow ?? MacSidebarHeadingButton()
      if overflow == nil {
        overflow = button
        addSubview(button)
      }
      let title = SidebarHeadingSource.overflowTitle(for: section, locale: environment.locale)
      button.show(
        .init(
          id: SidebarHeadingSource.overflowID(for: section), title: title, symbol: "ellipsis",
          menu: { [weak self] locale in
            let menu = NSMenu.sidebarMenu(title)
            if let self, let source, let inlineCount {
              for control in source.controls.dropFirst(inlineCount) {
                if let submenu = control.menu?(locale) {
                  let item = menu.addItem(withTitle: control.title, action: nil, keyEquivalent: "")
                  (submenu.title, item.submenu) = (control.title, submenu)
                  item.setAccessibilityIdentifier(control.id)
                } else if let press = control.press {
                  menu.sidebarAction(
                    control.title, symbol: control.symbol, identifier: control.id, perform: press)
                }
              }
            }
            return menu
          }), environment: environment)
    }

    private func setTargeted(_ value: Bool) {
      if targeted != value { (targeted, needsDisplay) = (value, true) }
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
      return dragItem(sender).flatMap { source?.drop?($0) } == true
    }
  }

  final class MacSidebarHeadingButton: NSButton {
    private var control: SidebarHeadingSource.Control?
    private var locale = Locale.current

    override init(frame: NSRect) {
      super.init(frame: frame)
      configureSidebarIcon(target: self, action: #selector(activate))
      setAccessibilityElement(true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ next: SidebarHeadingSource.Control, environment: NativeViewContext) {
      if control?.symbol != next.symbol {
        image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)
      }
      (control, locale, isEnabled, toolTip) = (
        next, environment.locale, environment.isEnabled, next.title
      )
      configureAccessibility(id: next.id, label: next.title, help: next.hint)
      setAccessibilityRole(next.menu == nil ? .button : .popUpButton)
    }

    override func menu(for event: NSEvent) -> NSMenu? { control?.menu?(locale) }
    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let menu = control?.menu?(locale) else { return false }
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
    func addSidebarSeparator() { if numberOfItems > 0 { addItem(.separator()) } }
    func addSidebarHeader(_ title: String) {
      addItem(.separator())
      addItem(.sectionHeader(title: title))
    }

    func sidebarSubmenu(_ title: String, symbol: String? = nil, enabled: Bool = true) -> NSMenu {
      let item = addItem(withTitle: title, action: nil, keyEquivalent: "")
      let submenu = Self.sidebarMenu(title)
      (item.submenu, item.image, item.isEnabled) = (
        submenu, symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) },
        enabled
      )
      return submenu
    }

    @discardableResult func sidebarAction(
      _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
      identifier: String? = nil, destructive: Bool = false,
      perform: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let item = NSMenuItem.action(
        title: title, symbol: symbol, identifier: identifier, perform: perform)
      (item.state, item.isEnabled) = (checked ? .on : .off, enabled)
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

struct SidebarHeadingSource {
  struct Control {
    let id: String
    let title: String
    let symbol: String
    var hint: String?
    var press: (@MainActor () -> Void)?
    var menu: ((Locale) -> SidebarHeadingMenu)?
  }
  let title: String
  let expanded: Bool
  let toggle: @MainActor () -> Void
  var controls: [Control] = []
  var marker: SidebarHiddenMarker?
  var drop: ((SidebarDragItem) -> Bool)?

  init(title: String, expansion: NativeValue<Bool>) {
    (self.title, expanded) = (title, expansion.wrappedValue)
    toggle = { expansion.wrappedValue.toggle() }
  }

  var disclosure: Control {
    Control(
      id: "sidebar-disclosure-\(title)", title: "\(expanded ? "Collapse" : "Expand") \(title)",
      symbol: expanded ? "chevron.down" : "chevron.forward", press: toggle)
  }

  static func inlineCount(total: Int, room: CGFloat, slotWidth: CGFloat) -> Int {
    let capacity = max(1, Int(floor(room / slotWidth)))
    return total <= capacity ? total : capacity - 1
  }
  static func overflowID(for section: String) -> String { "sidebar-more-\(section)" }
  static func overflowTitle(for section: String, locale: Locale) -> String {
    String(localized: "\(section) actions", locale: locale)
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
          id: "sidebar-sort-pinned", title: "Sort pinned sessions", symbol: "arrow.up.arrow.down",
          menu: {
            GroupSortPicker(sort: state.sort(of: .pinned)) { set(.pinned, $0) }.sectionMenu(
              locale: $0)
          }))
    }
    if section.isProjects, !isBulkSelecting { source.controls += projectHeadingControls }
    if section.showsDisplayMenu {
      if !isBulkSelecting {
        if let new = actions.sessions.newSession {
          source.controls.append(
            .init(
              id: "sessions-new-session", title: "New session", symbol: "plus.bubble", press: new))
        }
        source.controls.append(
          .init(
            id: "toggle-selection-mode", title: "Select sessions", symbol: "checklist",
            press: beginSessionSelection))
      }
      if let set = actions.setDisplay {
        source.controls.append(
          .init(
            id: "sidebar-display-menu", title: "Group, sort, and filter sessions",
            symbol: "line.3.horizontal.decrease",
            hint: "Chooses which sessions show, how they are grouped and sorted",
            menu: { DisplayMenu(state: state, actions: actions, set: set).sectionMenu(locale: $0) }
          ))
      }
    }
    return source
  }

  var projectHeadingControls: [SidebarHeadingSource.Control] {
    var controls: [SidebarHeadingSource.Control] = []
    if actions.createProject != nil {
      controls.append(
        .init(
          id: "sidebar-new-project", title: "New project", symbol: "plus",
          press: { paletteControls.beginNewProject() }))
    }
    if !state.projects.isEmpty {
      controls.append(
        .init(
          id: "project-list-actions", title: "Project list actions", symbol: "ellipsis",
          menu: { paletteControls.projectsMenu.sectionMenu(locale: $0) }))
    }
    return controls
  }
}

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
      menu.sidebarSubmenu(
        String(localized: "Sort projects by", locale: locale), enabled: state.projectSort != nil
      ).addSidebarChoices(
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
    let (menu, items) = (SidebarHeadingMenu.sidebarMenu(), displayItems)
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
    func sub(_ parent: SidebarHeadingMenu, _ title: String.LocalizationValue) -> SidebarHeadingMenu
    { parent.sidebarSubmenu(String(localized: title, locale: locale)) }
    let filters = sub(menu, "Filters")
    sub(filters, "Pull request").addSidebarChoices(
      SidebarSessionFilters.PullRequest.allCases.map { ($0, $0.label) },
      selection: binding(\.pullRequest))
    sub(filters, "Status").addSidebarChoices(
      state.statusChoices.map { ($0.id, $0.label(locale: locale)) }, selection: binding(\.status))
    sub(filters, "Harness").addSidebarChoices(
      state.harnessChoices.map { ($0.id, $0.label(locale: locale)) }, selection: binding(\.harness))
    sub(filters, "Project").addSidebarChoices(
      state.projectChoices.map { ($0.id, $0.label(locale: locale)) }, selection: binding(\.project))
    filters.sidebarAction(
      String(localized: "Clear Filters", locale: locale), enabled: state.savedFilters != .init()
    ) { actions.choose(.init()) }
    let saved = sub(menu, "Saved Views")
    for view in state.savedViews {
      saved.sidebarAction(view.name, checked: state.matches(view)) { actions.apply(view.id) }
    }
    saved.sidebarAction(String(localized: "Save Current View…", locale: locale)) { actions.save() }
    if !state.savedViews.isEmpty {
      let delete = sub(saved, "Delete Saved View")
      for view in state.savedViews { delete.sidebarAction(view.name) { actions.delete(view.id) } }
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
