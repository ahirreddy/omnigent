import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
#endif

#if os(macOS)

  struct MacSidebarHeader: NativeControlConfiguration {
    let state: SidebarViewState
    let actions: SidebarActions
    let brand: String
    let openSearch: (() -> Void)?
    let openSettings: (() -> Void)?

    typealias Coordinator = Void
    typealias Control = MacSidebarHeaderView
    func makeControl(context: Context) -> MacSidebarHeaderView { MacSidebarHeaderView() }

    func refresh(_ view: MacSidebarHeaderView, context: Context) {
      view.show(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacSidebarHeaderView, context: Context
    )
      -> CGSize?
    {
      nsView.size(for: proposal.width)
    }
  }

  final class MacSidebarHeaderView: NSView {
    private let brand = NSButton()
    private let server = MacSidebarServerButton(frame: .zero, pullsDown: true)
    private let search = MacSidebarHeadingButton()
    private let settings = MacSidebarHeadingButton()
    private var newSession: (() -> Void)?
    private var openSearch: (() -> Void)?
    private var openSettings: (() -> Void)?
    private var presentation: Presentation?

    private struct Presentation: Equatable {
      let brand: String
      let showsServer: Bool
      let server: String?
      let connected: Bool
      let statusColor: NSColor
      let newSession: Bool
      let search: Bool
      let settings: Bool
      let locale: Locale
      let enabled: Bool
      let rightToLeft: Bool
    }
    private var rightToLeft = false
    private var brandSize = CGSize.zero
    private var serverSize = CGSize.zero
    private let target: CGFloat = 22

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

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      brand.isBordered = false
      brand.setButtonType(.momentaryPushIn)
      brand.font = .preferredFont(forTextStyle: .headline)
      brand.lineBreakMode = .byTruncatingTail
      brand.target = self
      brand.action = #selector(startSession)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      for control in [brand, server, search, settings] { addSubview(control) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ header: MacSidebarHeader, environment: NativeViewContext) {
      newSession = header.actions.sessions.newSession
      openSearch = header.openSearch
      openSettings = header.openSettings
      let hasServer = !header.state.servers.isEmpty || header.actions.addServer != nil
      let current = header.state.currentServer
      let connected = current?.isConnected != false
      let tone = connected ? Theme.success : ThemeColor.secondary
      let next = Presentation(
        brand: header.brand, showsServer: hasServer, server: current?.name, connected: connected,
        statusColor: tone.resolve(in: environment), newSession: newSession != nil,
        search: openSearch != nil, settings: openSettings != nil, locale: environment.locale,
        enabled: environment.isEnabled,
        rightToLeft: environment.layoutDirection == .rightToLeft)
      server.updateMenu(header, environment: environment)
      guard next != presentation else { return }
      presentation = next
      let previous = metrics
      setAccessibilityLabel(String(localized: "Sidebar controls", locale: next.locale))
      let direction: NSUserInterfaceLayoutDirection = next.rightToLeft ? .rightToLeft : .leftToRight
      brand.userInterfaceLayoutDirection = direction
      server.userInterfaceLayoutDirection = direction
      showBrand(next)
      server.isHidden = !hasServer
      if !server.isHidden {
        server.show(
          name: current?.name, connected: connected, color: next.statusColor, enabled: next.enabled,
          locale: next.locale)
        serverSize = server.intrinsicContentSize
        serverSize.width = min(serverSize.width, Theme.Control.serverNameWidth + 28)
      }
      showTools(next, environment: environment)
      rightToLeft = next.rightToLeft
      if metrics != previous {
        setAccessibilityChildren([brand, server, search, settings].filter { !$0.isHidden })
        invalidateIntrinsicContentSize()
        needsLayout = true
      }
    }

    private func showTools(_ next: Presentation, environment: NativeViewContext) {
      search.isHidden = !next.search
      settings.isHidden = !next.settings
      search.show(
        .init(
          id: "sidebar-search", title: String(localized: "Search", locale: next.locale),
          symbol: "magnifyingglass",
          press: { [weak self] in self?.openSearch?() }),
        environment: environment)
      settings.show(
        .init(
          id: "sidebar-settings", title: String(localized: "Settings", locale: next.locale),
          symbol: "gearshape",
          press: { [weak self] in self?.openSettings?() }),
        environment: environment)
      search.toolTip = String(localized: "Search (\u{2318}K)", locale: next.locale)
      settings.toolTip = String(localized: "Settings (\u{2318},)", locale: next.locale)
    }

    private func showBrand(_ next: Presentation) {
      if brand.title != next.brand {
        brand.title = next.brand
        brandSize = brand.intrinsicContentSize
      }
      brand.isEnabled = next.enabled
      brand.refusesFirstResponder = newSession == nil
      brand.toolTip =
        newSession == nil ? nil : String(localized: "New session", locale: next.locale)
      brand.action = newSession == nil ? nil : #selector(startSession)
      brand.setAccessibilityRole(newSession == nil ? .init(rawValue: "AXHeading") : .button)
      brand.setAccessibilityIdentifier(newSession == nil ? nil : "sidebar-brand")
      brand.setAccessibilityLabel(
        newSession == nil
          ? next.brand : String(localized: "\(next.brand), new session", locale: next.locale))
    }

    @objc private func startSession() { newSession?() }

    private var toolsWidth: CGFloat {
      if search.isHidden && settings.isHidden { return 0 }
      return search.isHidden || settings.isHidden ? target : 2 * target + Theme.Spacing.tiny
    }

    private func frames(width: CGFloat?) -> SidebarHeaderFrames {
      SidebarHeaderFrames(
        width: width, brand: brandSize, server: server.isHidden ? nil : serverSize,
        tools: CGSize(width: toolsWidth, height: toolsWidth > 0 ? target : 0),
        spacing: Theme.Spacing.small, rightToLeft: rightToLeft)
    }

    func size(for proposedWidth: CGFloat?) -> CGSize {
      frames(width: proposedWidth).size
    }

    override func layout() {
      super.layout()
      let layout = frames(width: bounds.width)
      func place(_ view: NSView, _ frame: CGRect) {
        if view.frame != frame { view.frame = frame }
      }
      place(brand, layout.brand)
      if let frame = layout.server { place(server, frame) }
      let leading = layout.tools.minX
      let trailing = layout.tools.maxX - target
      func tool(at left: CGFloat) -> CGRect {
        CGRect(x: left, y: layout.tools.minY, width: target, height: target)
      }
      if !search.isHidden { place(search, tool(at: rightToLeft ? trailing : leading)) }
      if !settings.isHidden { place(settings, tool(at: rightToLeft ? leading : trailing)) }
    }
  }
#endif

// MARK: - MacSidebarServerButton

#if os(macOS)

  /// The pull-down's first item supplies its closed face. The other items are built on opening.
  final class MacSidebarServerButton: NSPopUpButton {
    private var source: SidebarServerMenu?
    private var connectedColor: NSColor?

    override init(frame: NSRect, pullsDown: Bool) {
      super.init(frame: frame, pullsDown: pullsDown)
      isBordered = false
      font = .preferredFont(forTextStyle: .caption1)
      lineBreakMode = .byTruncatingMiddle
      imagePosition = .imageLeading
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      addItem(withTitle: "Server")
      setAccessibilityElement(true)
      setAccessibilityIdentifier("server-switcher")
      cell?.setAccessibilityIdentifier("server-switcher")
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu), name: NSPopUpButton.willPopUpNotification,
        object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(name: String?, connected: Bool, color: NSColor, enabled: Bool, locale: Locale) {
      let display = name ?? String(localized: "Server", locale: locale)
      let face = item(at: 0)
      if face?.title != display { face?.title = display }
      if connectedColor != color {
        connectedColor = color
        let size = NSImage.SymbolConfiguration(pointSize: 6, weight: .regular)
        face?.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
          .withSymbolConfiguration(size.applying(.init(paletteColors: [color])))
      }
      synchronizeTitleAndSelectedItem()
      isEnabled = enabled
      let accessibleName = name ?? String(localized: "none", locale: locale)
      toolTip = String(
        localized: "Server: \(accessibleName). Switch server or open its settings", locale: locale)
      let label = String(localized: "Server: \(accessibleName)", locale: locale)
      let value =
        connected
        ? String(localized: "Connected", locale: locale)
        : String(localized: "Disconnected", locale: locale)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      setAccessibilityValue(value)
      cell?.setAccessibilityValue(value)
      setAccessibilityHelp(
        String(
          localized: "Switches the server, connects another, or opens server settings",
          locale: locale))
    }

    func updateMenu(_ header: MacSidebarHeader, environment: NativeViewContext) {
      source = SidebarServerMenu(
        state: header.state, actions: header.actions, locale: environment.locale,
        openSettingsScreen: environment.openSettingsScreen,
        openAppearanceSettings: environment.openAppearanceSettings,
        openNotificationSettings: environment.openNotificationSettings)
    }

    @objc private func prepareMenu() {
      guard let source, let face = item(at: 0)?.copy() as? NSMenuItem else { return }
      let contents = NSMenu.sidebarMenu()
      face.isEnabled = false
      contents.addItem(face)
      for group in source.groups where !group.items.isEmpty {
        if let title = group.title {
          contents.addItem(.sectionHeader(title: title))
        } else if contents.numberOfItems > 1 {
          contents.addItem(.separator())
        }
        for item in group.items {
          contents.sidebarAction(
            item.title, symbol: item.symbol, checked: item.checked, enabled: item.enabled,
            identifier: item.identifier
          ) { [weak self] in
            guard let self, isEnabled, !isHidden, let latest = self.source else { return }
            item.perform(latest)
          }
        }
      }
      menu = contents
      synchronizeTitleAndSelectedItem()
    }
  }
#endif

// MARK: - MacSidebarHeadingCell

#if os(macOS)

  final class MacSidebarHeadingCell: NSTableCellView {
    private let name = NSTextField(labelWithString: "")
    private let activity = MacSidebarSessionActivity()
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
        let help: String =
          if case .needsYou(let count) = marker {
            NeedsYouCapsule.help(requests: count)
          } else { marker.accessibilityText }
        activity.show(marker, appearance: .init(marker, in: environment), help: help)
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
      guard source?.drop != nil else { return nil }
      return sender.draggingPasteboard.string(forType: .string).flatMap(
        SidebarDragItem.init(payload:))
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      guard dragItem(sender) != nil else { return [] }
      let mask = sender.draggingSourceOperationMask
      let operation: NSDragOperation = mask.contains(.move) ? .move : mask.intersection(.copy)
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
#endif

// MARK: - MacSidebarHeadingButton

#if os(macOS)

  final class MacSidebarHeadingButton: NSButton {
    private var control: MacSidebarHeadingSource.Control?
    private var locale = Locale.current

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      contentTintColor = .secondaryLabelColor
      target = self
      action = #selector(activate)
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

    private func currentMenu() -> NSMenu? {
      control?.menu?(locale)
    }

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
#endif

// MARK: - MacSidebarHeadingSource

#if os(macOS) || os(iOS)

  #if os(macOS)
    typealias MacSidebarHeadingSource = SidebarHeadingSource
  #endif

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
#endif

// MARK: - MacSidebarSectionMenu

#if os(macOS) || os(iOS)

  #if os(macOS)
    typealias SidebarHeadingMenu = NSMenu
  #endif

  extension GroupSortPicker {
    func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
      let menu = SidebarHeadingMenu.sidebarMenu()
      let title = String(localized: "Sort sessions by", locale: locale)
      #if os(macOS)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: title))
      #else
        menu.title = title
      #endif
      menu.addSidebarChoices(SessionGroupSort.allCases.map { ($0, $0.title) }, selection: selection)
      #if os(macOS)
        menu.addItem(.separator())
      #endif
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
      #if os(macOS)
        menu.addItem(.separator())
      #endif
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

  #if os(macOS)
    extension NSMenu {
      static func sidebarMenu(_ title: String = "") -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        return menu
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
        identifier: String? = nil, perform: @escaping @MainActor () -> Void
      ) -> NSMenuItem {
        let target = TranscriptMenuAction(perform)
        let item = addItem(
          withTitle: title, action: #selector(TranscriptMenuAction.performAction(_:)),
          keyEquivalent: "")
        item.representedObject = target
        item.target = target
        if let identifier { item.setAccessibilityIdentifier(identifier) }
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        if let symbol {
          item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
      }
    }
  #endif
#endif
