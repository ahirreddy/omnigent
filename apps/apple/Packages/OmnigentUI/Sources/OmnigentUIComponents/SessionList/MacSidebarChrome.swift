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
  private static let toolTarget: CGFloat = platformValue(mac: 22, ios: 28)
  private let (brand, server) = (ContentButton(frame: .zero), NativeMenuButton())
  private let search = NativeButton(
    "", symbol: "magnifyingglass", id: "sidebar-search", iconOnly: true)
  private let settings = NativeButton(
    "", symbol: "gearshape", id: "sidebar-settings", iconOnly: true)
  private var (newSession, openSearch, openSettings):
    ((() -> Void)?, (() -> Void)?, (() -> Void)?) = (nil, nil, nil)
  private var (serverSource, presentation): (SidebarServerMenu?, Presentation?) = (nil, nil)
  private var (rtl, brandSize, serverSize) = (false, CGSize.zero, CGSize.zero)
  private struct Presentation: Equatable {
    let (brand, server, statusColor, env): (String, String?, NativeColor, SidebarTextEnv)
    let (showsServer, connected, newSession, search, settings): (Bool, Bool, Bool, Bool, Bool)
  }
  override init(frame: CGRect) {
    super.init(frame: frame)
    server.identify("server-switcher")
    server.items = { [weak self] in self?.serverMenuItems() ?? [] }
    search.onPress = { [weak self] in self?.openSearch?() }
    settings.onPress = { [weak self] in self?.openSettings?() }
    #if os(macOS)
      (brand.isBordered, brand.lineBreakMode) = (false, .byTruncatingTail)
      (brand.font, brand.target, brand.action) = (
        .preferredFont(forTextStyle: .headline), self, #selector(startSession)
      )
      brand.setButtonType(.momentaryPushIn)
      (server.isBordered, server.imagePosition) = (false, .imageLeading)
      server.font = .preferredFont(forTextStyle: .caption1)
      (server.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      search.contentTintColor = .secondaryLabelColor
      settings.contentTintColor = .secondaryLabelColor
      configureAccessibility(role: .group, isElement: true)
    #else
      brand.setTitleColor(.label, for: .normal)
      brand.titleLabel?.lineBreakMode = .byTruncatingTail
      brand.addTarget(self, action: #selector(startSession), for: .primaryActionTriggered)
      (brand.isPointerInteractionEnabled, server.isPointerInteractionEnabled) = (true, true)
      server.menu = UIMenu.deferred { [weak self] in self?.serverUIElements() ?? [] }
      (search.tintColor, settings.tintColor) = (.secondaryLabel, .secondaryLabel)
    #endif
    addSubviews([brand, server, search, settings])
  }
  func show(state: SidebarViewState, actions: SidebarActions, in env: NativeViewContext) {
    newSession = actions.sessions.newSession
    openSearch = env.openCommandPalette.map { palette in { palette() } }
    #if os(macOS)
      openSettings = env.openSettingsPage.map { action in { action() } }
    #else
      openSettings = nil
    #endif
    let (cur, ok) = (state.currentServer, state.currentServer?.isConnected != false)
    serverSource = SidebarServerMenu(
      state: state, actions: actions, locale: env.locale,
      openSettingsScreen: env.openSettingsScreen,
      openAppearanceSettings: env.openAppearanceSettings,
      openNotificationSettings: env.openNotificationSettings)
    let status = env.tint(ok ? Theme.success : .secondary)
    let next = Presentation(
      brand: env.appBranding?.name ?? AppBranding.defaultAppName, server: cur?.name,
      statusColor: status, env: SidebarTextEnv(env),
      showsServer: !state.servers.isEmpty || actions.addServer != nil, connected: ok,
      newSession: newSession != nil, search: openSearch != nil, settings: openSettings != nil)
    guard next != presentation else { return }
    presentation = next
    let layoutKey = {
      (
        self.brandSize, self.server.isHidden ? nil : self.serverSize, self.search.isHidden,
        self.settings.isHidden, self.rtl
      )
    }
    let prev = layoutKey()
    #if os(macOS)
      setAccessibilityLabel(env.loc("Sidebar controls"))
      brand.applyDirection(env)
    #else
      applyDirection(env)
    #endif
    server.applyDirection(env)
    showBrand(next, in: env)
    showServer(next, in: env)
    showTools(next)
    rtl = next.env.rtl
    if prev != layoutKey() {
      #if os(macOS)
        setAccessibleElements([brand, server, search, settings].filter { !$0.isHidden })
      #endif
      invalidateMeasurement()
    }
  }
  private func showBrand(_ next: Presentation, in env: NativeViewContext) {
    let active = next.newSession
    #if os(macOS)
      if brand.title != next.brand {
        brand.title = next.brand
        brandSize = brand.intrinsicContentSize
      }
      (brand.refusesFirstResponder, brand.action) = (
        !active, active ? #selector(startSession) : nil
      )
    #else
      brand.titleLabel?.font = env.font(.headline)
      brand.setTitle(next.brand, for: .normal)
      brandSize = brand.titleLabel?.intrinsicContentSize ?? .zero
      brand.isUserInteractionEnabled = active
    #endif
    brand.isEnabled = next.env.enabled
    brand.setToolTip(active ? env.loc("New session") : nil)
    brand.identify(active ? "sidebar-brand" : nil)
    let label = active ? env.loc("\(next.brand), new session") : next.brand
    brand.configureAccessibility(label: label, role: active ? .button : .header)
  }
  private func showServer(_ next: Presentation, in env: NativeViewContext) {
    server.isHidden = !next.showsServer
    guard !server.isHidden else { return }
    let display = next.server ?? env.loc("Server")
    let dot = NativeImage.symbol("circle.fill", pointSize: 6, tint: next.statusColor)
    #if os(macOS)
      let face = server.item(at: 0)
      if face?.title != display { face?.title = display }
      face?.image = dot
      server.synchronizeTitleAndSelectedItem()
      serverSize = server.intrinsicContentSize
      serverSize.width = min(serverSize.width, Theme.Control.serverNameWidth + 28)
    #else
      server.configuration = .sidebarPlain(
        title: display, image: dot, padding: Space.extraSmall, insets: .zero,
        color: .secondaryLabel, font: env.font(.caption1), lineBreak: .byTruncatingMiddle)
      let size = server.intrinsicContentSize
      serverSize = CGSize(
        width: min(size.width, Theme.Control.serverNameWidth + 16), height: size.height)
    #endif
    server.isEnabled = next.env.enabled
    let name = next.server ?? env.loc("none")
    server.setToolTip(env.loc("Server: \(name). Switch server or open its settings"))
    let val = env.loc(next.connected ? "Connected" : "Disconnected")
    let help = env.loc("Switches the server, connects another, or opens server settings")
    server.configureAccessibility(
      id: "server-switcher", label: env.loc("Server: \(name)"), value: val, help: help)
  }
  private func showTools(_ next: Presentation) {
    let loc = next.env.locale
    (search.isHidden, settings.isHidden) = (!next.search, !next.settings)
    (search.isEnabled, settings.isEnabled) = (next.env.enabled, next.env.enabled)
    search.setTitle(loc.loc("Search"))
    search.setHelp(loc.loc("Search (\u{2318}K)"))
    settings.setTitle(loc.loc("Settings"))
    settings.setHelp(loc.loc("Settings (\u{2318},)"))
  }
  private func runServer(_ item: SidebarServerMenu.Item) {
    if server.isEnabled, !server.isHidden, server.isAttachedToWindow, let latest = serverSource {
      item.perform(latest)
    }
  }
  private func serverMenuItems() -> [NativeMenuItem] {
    serverSource?.menuItems { [weak self] item in self?.runServer(item) } ?? []
  }
  #if os(iOS)
    private func serverUIElements() -> [UIMenu] {
      (serverSource?.groups ?? []).compactMap { grp in
        guard !grp.items.isEmpty else { return nil }
        return UIMenu(
          title: grp.title ?? "", options: .displayInline,
          children: grp.items.map { item in
            let act = UIAction(
              title: item.title, image: item.symbol.flatMap(NativeImage.sym),
              attributes: item.enabled ? [] : .disabled, state: item.checked ? .on : .off
            ) { [weak self] _ in self?.runServer(item) }
            act.accessibilityIdentifier = item.identifier
            return act
          })
      }
    }
  #endif
  @objc private func startSession() { newSession?() }
  private var toolsWidth: CGFloat {
    let count = [search, settings].count { !$0.isHidden }
    return count == 0 ? 0 : CGFloat(count) * Self.toolTarget + (count > 1 ? Space.tiny : 0)
  }
  func frames(width: CGFloat?) -> SidebarHeaderFrames {
    let tools = CGSize(width: toolsWidth, height: toolsWidth > 0 ? Self.toolTarget : 0)
    return SidebarHeaderFrames(
      width: width, brand: brandSize, server: server.isHidden ? nil : serverSize,
      tools: tools, spacing: Space.small, rightToLeft: rtl)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    frames(width: limit.width).size
  }
  override func arrange(in rect: CGRect) {
    let (layout, target) = (frames(width: rect.width), Self.toolTarget)
    brand.place(in: layout.brand)
    if let frame = layout.server { server.place(in: frame) }
    let (lead, trail) = (layout.tools.minX, layout.tools.maxX - target)
    if !search.isHidden {
      search.place(x: rtl ? trail : lead, y: layout.tools.minY, width: target, height: target)
    }
    if !settings.isHidden {
      settings.place(x: rtl ? lead : trail, y: layout.tools.minY, width: target, height: target)
    }
  }
}
#if os(macOS)
  typealias SidebarHeadingMenu = NSMenu
  final class MacSidebarHeadingCell: MacSidebarCell {
    private let (name, badge) = (NativeLabel("", lines: 1), SidebarHiddenBadgeView())
    private let disclosure = MacSidebarHeadingButton()
    private var controls: [MacSidebarHeadingButton] = []
    private var (overflow, inlineCount): (MacSidebarHeadingButton?, Int?) = (nil, nil)
    private var (source, env, targeted) = (nil as SidebarHeadingSource?, NativeViewContext(), false)
    override var intrinsicContentSize: NSSize {
      let tall = max(Theme.Control.sidebarRow, name.intrinsicContentSize.height + Space.small)
      return NSSize(width: NSView.noIntrinsicMetric, height: tall)
    }
    override func setup() {
      configureAccessibility(role: .group, isElement: true)
      name.configureAccessibility(isElement: false)
      badge.onMarkerChange = { [weak self] marker in
        self?.setAccessibilityValue(marker?.accessibilityText)
        self?.needsLayout = true
      }
      addSubviews([name, badge, disclosure])
    }
    func show(_ next: SidebarHeadingSource, env: NativeViewContext, fontSize: CGFloat) {
      if (source?.drop == nil) != (next.drop == nil) { setAcceptsStringDrop(next.drop != nil) }
      if source?.title != next.title || next.drop == nil { setTargeted(false) }
      (source, self.env) = (next, env)
      if name.value != next.title { name.value = next.title }
      name.align(env.isRightToLeft ? .right : .left)
      name.textColor = env.tint(Theme.mutedText)
      let weight: NSFont.Weight = env.legibilityWeight == .bold ? .semibold : .medium
      let font = NSFont.systemFont(ofSize: fontSize, weight: weight)
      if font != name.font {
        name.font = font
        invalidateIntrinsicContentSize()
      }
      setAccessibilityLabel(next.title)
      while controls.count < next.controls.count {
        let btn = MacSidebarHeadingButton()
        controls.append(btn)
        addSubview(btn)
      }
      while controls.count > next.controls.count { controls.removeLast().removeFromSuperview() }
      for (btn, ctrl) in zip(controls, next.controls) { btn.show(ctrl, env: env) }
      disclosure.show(next.disclosure, env: env)
      disclosure.setAccessibilityExpanded(next.expanded)
      if next.controls.count > 1 { configureOverflow(for: next.title) }
      inlineCount = nil
      badge.show(key: next.title, hidden: next.marker, in: env)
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
      let (inset, gap, rtl) = (Space.medium, Space.tiny, env.isRightToLeft)
      let nameSz = name.intrinsicContentSize
      let btnW = max(Theme.Control.target, ceil(nameSz.height))
      var trail = max(inset, bounds.width - inset - btnW)
      disclosure.frame = bounds.hSlot(trail, btnW, bounds.height, rtl: rtl)
      let mark = badge.isHidden ? CGSize.zero : badge.activity.idealSize
      let markRoom = mark.width > 0 ? mark.width + Space.extraSmall : 0
      // NSTextField adds a two-point horizontal drawing inset on both sides.
      let titleW = ceil(nameSz.width) + 4
      let room = trail - inset - Space.extraSmall - titleW - markRoom
      let count = SidebarHeadingSource.inlineCount(
        total: controls.count, room: room, slotWidth: btnW + gap)
      if count != inlineCount {
        inlineCount = count
        for (idx, ctrl) in controls.enumerated() { ctrl.isHidden = idx >= count }
        overflow?.isHidden = count == controls.count
        let visOverflow = overflow.flatMap { $0.isHidden ? nil : $0 }
        setAccessibleElements(
          Array(controls.prefix(count)) + [visOverflow, disclosure].compactMap(\.self))
      }
      let extra = overflow.flatMap { $0.isHidden ? nil : [$0] } ?? []
      for btn in extra + Array(controls.prefix(count).reversed()) {
        trail -= gap + btnW
        btn.frame = bounds.hSlot(trail, btnW, bounds.height, rtl: rtl)
      }
      let wide = max(0, trail - inset - Space.extraSmall - markRoom)
      name.frame = bounds.hSlot(inset, wide, ceil(nameSz.height), rtl: rtl)
      if !badge.isHidden {
        let badgeX = inset + min(titleW, wide) + Space.extraSmall
        badge.frame = bounds.hSlot(badgeX, mark.width, mark.height, rtl: rtl)
      }
    }
    private func configureOverflow(for section: String) {
      let btn = ensure(&overflow) { MacSidebarHeadingButton() }
      let title = SidebarHeadingSource.overflowTitle(for: section, locale: env.locale)
      let id = SidebarHeadingSource.overflowID(for: section)
      let menu: (Locale) -> NSMenu = { [weak self] loc in
        self?.overflowMenu(title: title, locale: loc) ?? .sidebarMenu(title)
      }
      btn.show(.init(id: id, title: title, symbol: "ellipsis", menu: menu), env: env)
    }
    private func overflowMenu(title: String, locale: Locale) -> NSMenu {
      let menu = NSMenu.sidebarMenu(title)
      guard let source, let inlineCount else { return menu }
      for ctrl in source.controls.dropFirst(inlineCount) {
        if let sub = ctrl.menu?(locale) {
          let item = menu.addItem(withTitle: ctrl.title, action: nil, keyEquivalent: "")
          (sub.title, item.submenu) = (ctrl.title, sub)
          item.setAccessibilityIdentifier(ctrl.id)
        } else if let press = ctrl.press {
          menu.sidebarAction(ctrl.title, symbol: ctrl.symbol, identifier: ctrl.id, perform: press)
        }
      }
      return menu
    }
    private func setTargeted(_ value: Bool) {
      if targeted != value { (targeted, needsDisplay) = (value, true) }
    }
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if targeted {
        let rect = bounds.insetBy(dx: Space.medium, dy: 1)
        NSBezierPath.strokeDropBorder(in: rect, color: env.tint(.border))
      }
    }
    private func dragItem(_ sender: any NSDraggingInfo) -> SidebarDragItem? {
      source?.drop != nil ? sender.sidebarDragItem : nil
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
      handleSidebarDrag(sender, item: dragItem(sender), setTargeted: setTargeted)
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { setTargeted(false) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
      setTargeted(false)
      return dragItem(sender).flatMap { source?.drop?($0) } == true
    }
  }
  final class MacSidebarHeadingButton: NSButton {
    private var (control, locale) = (nil as SidebarHeadingSource.Control?, Locale.current)
    override init(frame: NSRect) {
      super.init(frame: frame)
      configureSidebarIcon(target: self, action: #selector(activate))
      setAccessibilityElement(true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(_ next: SidebarHeadingSource.Control, env: NativeViewContext) {
      if control?.symbol != next.symbol { image = .sym(next.symbol) }
      (control, locale, isEnabled, toolTip) = (next, env.locale, env.isEnabled, next.title)
      configureAccessibility(id: next.id, label: next.title, help: next.hint)
      setAccessibilityRole(next.menu == nil ? .button : .popUpButton)
    }
    override func menu(for event: NSEvent) -> NSMenu? { control?.menu?(locale) }
    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let menu = control?.menu?(locale) else { return false }
      popUpSidebarMenu(menu)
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
      let sub = Self.sidebarMenu(title)
      item.submenu = sub
      (item.image, item.isEnabled) = (symbol.flatMap { .sym($0) }, enabled)
      return sub
    }
    @discardableResult func sidebarAction(
      _ title: String, symbol: String? = nil, checked: Bool = false, enabled: Bool = true,
      identifier: String? = nil, destructive: Bool = false, perform: @escaping @MainActor () -> Void
    ) -> NSMenuItem {
      let item = NSMenuItem.action(
        title: title, symbol: symbol, identifier: identifier, perform: perform)
      (item.state, item.isEnabled) = (checked ? .on : .off, enabled)
      if destructive {
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.systemRed]
        item.attributedTitle = NSAttributedString(string: title, attributes: attrs)
      }
      addItem(item)
      return item
    }
  }
  extension ProjectMenu {
    func nativeMenu(in env: NativeViewContext) -> NSMenu {
      let menu = NSMenu.sidebarMenu()
      populate(menu, in: env)
      return menu
    }
  }
#else
  extension ProjectMenu {
    func nativeMenu(in env: NativeViewContext, isCurrent: @escaping @MainActor () -> Bool) -> UIMenu
    {
      let menu = SidebarHeadingMenu.sidebarMenu()
      populate(menu, in: env)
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
  mutating func add(
    _ id: String, _ title: String, _ symbol: String, hint: String? = nil,
    press: (@MainActor () -> Void)? = nil, menu: ((Locale) -> SidebarHeadingMenu)? = nil
  ) {
    controls.append(
      .init(id: id, title: title, symbol: symbol, hint: hint, press: press, menu: menu))
  }
  var disclosure: Control {
    let lbl = "\(expanded ? "Collapse" : "Expand") \(title)"
    let sym = expanded ? "chevron.down" : "chevron.forward"
    return .init(id: "sidebar-disclosure-\(title)", title: lbl, symbol: sym, press: toggle)
  }
  static func inlineCount(total: Int, room: CGFloat, slotWidth: CGFloat) -> Int {
    let cap = max(1, Int(floor(room / slotWidth)))
    return total <= cap ? total : cap - 1
  }
  static func overflowID(for section: String) -> String { "sidebar-more-\(section)" }
  static func overflowTitle(for section: String, locale: Locale) -> String {
    locale.loc("\(section) actions")
  }
}
extension SidebarView {
  func heading(_ section: SidebarSections.Section, expanded: NativeValue<Bool>)
    -> SidebarHeadingSource
  {
    var src = SidebarHeadingSource(title: section.title, expansion: expanded)
    if !src.expanded { src.marker = sectionMarker(section) }
    if !isBulkSelecting, let target = dropHandler.sectionTarget(section) {
      src.drop = { dropHandler.drop($0, on: target) }
    }
    if section.isPinned, !isBulkSelecting, let set = actions.setGroupSort {
      let picker = GroupSortPicker(sort: state.sort(of: .pinned)) { set(.pinned, $0) }
      src.add("sidebar-sort-pinned", "Sort pinned sessions", "arrow.up.arrow.down", menu: {
        picker.sectionMenu(locale: $0)
      })
    }
    if section.isProjects, !isBulkSelecting { src.controls += projectHeadingControls }
    if section.showsDisplayMenu {
      if !isBulkSelecting {
        if let new = actions.sessions.newSession {
          src.add("sessions-new-session", "New session", "plus.bubble", press: new)
        }
        src.add(
          "toggle-selection-mode", "Select sessions", "checklist", press: beginSessionSelection)
      }
      if let set = actions.setDisplay {
        let hint = "Chooses which sessions show, how they are grouped and sorted"
        src.add(
          "sidebar-display-menu", "Group, sort, and filter sessions", "line.3.horizontal.decrease",
          hint: hint,
          menu: { DisplayMenu(state: state, actions: actions, set: set).sectionMenu(locale: $0) }
        )
      }
    }
    return src
  }
  var projectHeadingControls: [SidebarHeadingSource.Control] {
    [
      actions.createProject == nil
        ? nil
        : .init(
          id: "sidebar-new-project", title: "New project", symbol: "plus",
          press: { paletteControls.beginNewProject() }),
      state.projects.isEmpty
        ? nil
        : .init(
          id: "project-list-actions", title: "Project list actions", symbol: "ellipsis",
          menu: { paletteControls.projectsMenu.sectionMenu(locale: $0) }),
    ].compactMap(\.self)
  }
}
extension GroupSortPicker {
  func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
    let menu = SidebarHeadingMenu.sidebarMenu()
    menu.addSidebarHeader(locale.loc("Sort sessions by"))
    menu.addSidebarChoices(SessionGroupSort.allCases.map { ($0, $0.title) }, selection: selection)
    menu.addSidebarSeparator()
    return menu
  }
}
extension ProjectsHeaderMenu {
  func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
    let menu = SidebarHeadingMenu.sidebarMenu()
    if let sortSelection {
      let enabled = state.projectSort != nil
      let choices = ProjectSort.allCases.map { ($0, $0.title) }
      menu.addChoiceSubmenu(
        locale.loc("Sort projects by"), choices, selection: sortSelection, enabled: enabled)
    }
    for cmd in listActions {
      menu.sidebarAction(locale.locText(cmd.title), symbol: cmd.symbol, perform: cmd.run)
    }
    return menu
  }
}
extension ProjectMenu {
  fileprivate func populate(_ menu: SidebarHeadingMenu, in env: NativeViewContext) {
    let (enabled, loc) = (env.isEnabled, env.locale)
    for cmd in commands {
      menu.sidebarAction(
        loc.locText(cmd.title), symbol: cmd.symbol, enabled: enabled, perform: cmd.run)
    }
    if let picker = sortPicker {
      let choices = SessionGroupSort.allCases.map { ($0, loc.locText($0.title)) }
      menu.addChoiceSubmenu(
        loc.locText(picker.title), choices, selection: picker.selection, enabled: enabled)
    }
    if let showAll {
      menu.sidebarAction(loc.loc("Show All Sessions"), checked: showAll.value, enabled: enabled) {
        showAll.value.toggle()
      }
    }
    if let reorder = actions.reorderProjects, projects.count > 1 {
      let move = menu.sidebarSubmenu(
        loc.loc("Move"), symbol: "arrow.up.arrow.down", enabled: enabled)
      for choice in ProjectMove.allCases {
        let moved = projects.moved(project.id, choice)
        move.sidebarAction(loc.locText(choice.title), enabled: enabled && !moved.isEmpty) {
          reorder(moved)
        }
      }
    }
    if let del = deleteCommand {
      menu.addSidebarSeparator()
      menu.sidebarAction(
        loc.locText(del.title), symbol: del.symbol, enabled: enabled, destructive: true,
        perform: del.run)
    }
  }
}
extension DisplayMenu {
  func sectionMenu(locale: Locale) -> SidebarHeadingMenu {
    let menu = SidebarHeadingMenu.sidebarMenu()
    menu.addChoiceSubmenu(
      locale.loc("Grouping"), SessionGrouping.allCases.map { ($0, $0.title) },
      selection: binding(\.groupBy))
    menu.addChoiceSubmenu(
      locale.loc("Display"), scopes.map { ($0, $0.title) }, selection: binding(\.show))
    menu.addChoiceSubmenu(
      locale.loc("Ordering"), SessionSort.allCases.map { ($0, $0.title) },
      selection: binding(\.sortBy))
    menu.addSidebarSeparator()
    let details = menu.sidebarSubmenu(locale.loc("Show"))
    for det in SessionRowDetail.allCases {
      let sel = detailBinding(det)
      details.sidebarAction(det.title, checked: sel.value) { sel.value.toggle() }
    }
    savedViews?.append(to: menu, locale: locale)
    return menu
  }
}
extension SidebarSavedViewMenu {
  fileprivate func append(to menu: SidebarHeadingMenu, locale: Locale) {
    let filters = menu.sidebarSubmenu(locale.loc("Filters"))
    let prChoices = SidebarSessionFilters.PullRequest.allCases.map { ($0, $0.label) }
    filters.addChoiceSubmenu(
      locale.loc("Pull request"), prChoices, selection: binding(\.pullRequest))
    func filter(
      _ title: String.LocalizationValue, _ choices: [SidebarSavedMenuState.FilterChoice],
      _ path: WritableKeyPath<SidebarSessionFilters, String?>
    ) {
      filters.addChoiceSubmenu(
        locale.loc(title), choices.map { ($0.id, $0.label(locale: locale)) },
        selection: binding(path))
    }
    filter("Status", state.statusChoices, \.status)
    filter("Harness", state.harnessChoices, \.harness)
    filter("Project", state.projectChoices, \.project)
    filters.sidebarAction(locale.loc("Clear Filters"), enabled: state.savedFilters != .init()) {
      actions.choose(.init())
    }
    let saved = menu.sidebarSubmenu(locale.loc("Saved Views"))
    for view in state.savedViews {
      saved.sidebarAction(view.name, checked: state.matches(view)) { actions.apply(view.id) }
    }
    saved.sidebarAction(locale.loc("Save Current View…")) { actions.save() }
    if !state.savedViews.isEmpty {
      let del = saved.sidebarSubmenu(locale.loc("Delete Saved View"))
      for view in state.savedViews { del.sidebarAction(view.name) { actions.delete(view.id) } }
    }
  }
}
extension SidebarHeadingMenu {
  func addChoiceSubmenu<Value: Equatable>(
    _ title: String, _ choices: [(Value, String)], selection: NativeValue<Value>,
    enabled: Bool = true
  ) {
    sidebarSubmenu(title, enabled: enabled).addSidebarChoices(
      choices, selection: selection, enabled: enabled)
  }
  func addSidebarChoices<Value: Equatable>(
    _ choices: [(Value, String)], selection: NativeValue<Value>, enabled: Bool = true
  ) {
    let cur = selection.value
    for (val, title) in choices {
      sidebarAction(title, checked: val == cur, enabled: enabled) {
        if selection.value != val { selection.value = val }
      }
    }
  }
}
