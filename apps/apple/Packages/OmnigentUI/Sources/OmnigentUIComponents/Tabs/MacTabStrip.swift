#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  /// A pane's pinned or scrolling group. Tabs keep their buttons through model updates.
  struct MacTabStripGroup {
    let tabs: [TabItemState]
    let activeID: String?
    let isFocused: Bool
    let isSplit: Bool
    let isInTitlebar: Bool
    let numberedPanes: [TabItemState]
    let actions: TabActions
    let drag: TabDrag?
    let origin: CGPoint
    let dragChanged:
      (TabDrag.Pointer, TabItemState, [TabItemState], (TabItemState) -> CGFloat) -> Void
    let dragEnded: (CGPoint, TabItemState) -> Void
    var pinned = true

    var hasSplit: Bool { isSplit || numberedPanes.count > 1 }

    static func frame(leading: CGFloat, width: CGFloat, size: CGSize, rtl: Bool, drag: TabDrag?)
      -> NSRect
    {
      let offset = leading + (drag?.offset ?? 0)
      let start = rtl ? size.width - width - offset : offset
      let top =
        (size.height - TabMetrics.height) / 2 + (drag?.isTearing == true ? drag?.lift ?? 0 : 0)
      return NSRect(x: start, y: top, width: width, height: TabMetrics.height)
    }
  }

  final class MacTabStripGroupView: NSView {
    private(set) var buttons: [MacTabStripButton] = []
    weak var viewport: MacTabScrollViewport?
    private var widths = (selected: TabMetrics.pinnedWidth, other: TabMetrics.pinnedWidth)
    private var titlebarMenu: TitlebarMenuClickView?
    private var strip: MacTabStripGroup?
    private var faceAppearance: Appearance?
    var actions: TabActions? { strip?.actions }
    private var environment = NativeViewContext()

    /// Inputs shared by every native face, including resolved colors from custom themes.
    private struct Appearance: Equatable {
      let colors: [NativeColor]
      let fontSize: CGFloat
      let colorScheme: InterfaceScheme
      let contrast: InterfaceContrast
      let locale: Locale
      let layoutDirection: InterfaceDirection
      let reduceMotion: Bool
      let active: Bool

      init(_ values: NativeViewContext) {
        let roles = [
          ThemeColor.surface, .border, .hover, .accent, Theme.attention, Theme.unread,
          Theme.running,
          Theme.failure,
        ]
        colors =
          roles.map { $0.resolve(in: values) }
          + [NativeColor.systemAccent.resolved(in: values)]
        fontSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
        colorScheme = values.colorScheme
        contrast = values.colorSchemeContrast
        locale = values.locale
        layoutDirection = values.layoutDirection
        reduceMotion = values.accessibilityReduceMotion
        active = values.appearsActive && values.windowIsActive
      }
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Status changes can update a button without repositioning its neighbors.
    @discardableResult
    func update(_ strip: MacTabStripGroup, environment: NativeViewContext) -> Bool {
      let nextAppearance = Appearance(environment)
      let orderChanged = !buttons.elementsEqual(strip.tabs) { $0.tabID == $1.id }
      let reposition =
        orderChanged || self.strip?.activeID != strip.activeID || self.strip?.drag != strip.drag
        || self.strip?.isInTitlebar != strip.isInTitlebar || self.strip?.pinned != strip.pinned
        || faceAppearance?.layoutDirection != nextAppearance.layoutDirection
      let refresh =
        faceAppearance != nextAppearance || self.strip?.hasSplit != strip.hasSplit
        || (self.strip?.drag != nil) != (strip.drag != nil)
        || (self.strip?.actions.setViewMode != nil) != (strip.actions.setViewMode != nil)
      faceAppearance = nextAppearance
      if self.strip?.pinned != strip.pinned {
        setAccessibilityLabel(strip.pinned ? "Pinned tabs" : "Tabs")
      }
      self.strip = strip
      self.environment = environment
      if orderChanged {
        var previous = Dictionary(uniqueKeysWithValues: buttons.map { ($0.tabID, $0) })
        buttons = strip.tabs.map { tab in
          if let retained = previous.removeValue(forKey: tab.id) { return retained }
          let button = MacTabStripButton(id: tab.id, strip: self)
          addSubview(button)
          return button
        }
        for removed in previous.values { removed.removeFromSuperview() }
        setAccessibilityChildren(buttons)
      }
      for (button, tab) in zip(buttons, strip.tabs) {
        button.show(tab, strip: strip, environment: environment, refresh: refresh)
      }
      if strip.isInTitlebar && titlebarMenu == nil {
        let monitor = TitlebarMenuClickView()
        monitor.menuAtPoint = { [weak self] point in
          guard let button = self?.buttons.first(where: { $0.frame.contains(point) }) else {
            return nil
          }
          return { [weak button] in button?.currentMenu() ?? NSMenu() }
        }
        addSubview(monitor)
        titlebarMenu = monitor
      } else if !strip.isInTitlebar, let titlebarMenu {
        titlebarMenu.stop()
        titlebarMenu.removeFromSuperview()
        self.titlebarMenu = nil
      }
      return reposition
    }

    func measure(viewportWidth: CGFloat) -> CGFloat {
      guard let strip else { return viewportWidth }
      let hasActive = strip.tabs.contains { $0.id == strip.activeID }
      widths =
        strip.pinned
        ? (TabMetrics.pinnedWidth, TabMetrics.pinnedWidth)
        : TabStrip.widths(
          available: viewportWidth, count: buttons.count, includesSelected: hasActive)
      let total =
        widths.other * CGFloat(buttons.count) + (hasActive ? widths.selected - widths.other : 0)
        + CGFloat(max(0, buttons.count - 1)) * TabMetrics.spacing
      return max(viewportWidth, total)
    }

    func positionButtons() {
      guard let strip else { return }
      titlebarMenu?.frame = bounds
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      var leading: CGFloat = 0
      for button in buttons {
        let drag = strip.drag.flatMap { $0.id == button.tabID ? $0 : nil }
        let width = button.tabID == strip.activeID ? widths.selected : widths.other
        let frame = MacTabStripGroup.frame(
          leading: leading, width: width, size: bounds.size, rtl: rtl, drag: drag)
        if button.frame != frame { button.frame = frame }
        let depth: CGFloat = drag == nil ? 0 : 1
        if button.layer?.zPosition != depth { button.layer?.zPosition = depth }
        let alpha: CGFloat = drag?.isTearing == true ? 0.75 : 1
        if button.alphaValue != alpha { button.alphaValue = alpha }
        leading += width + TabMetrics.spacing
      }
    }

    override func mouseDown(with event: NSEvent) {
      guard let strip else { return }
      if event.clickCount == 2 {
        if strip.isInTitlebar {
          TitlebarDoubleClick.perform(
            on: unsafe window,
            setting: UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick"))
        } else {
          strip.actions.newTab()
        }
      } else if strip.isInTitlebar, let window = unsafe window {
        window.performDrag(with: event)
      }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
      strip?.isInTitlebar == true || super.acceptsFirstMouse(for: event)
    }

    func select(_ id: String) { strip?.actions.select(id) }

    func menu(for id: String) -> NSMenu? {
      guard let strip, let tab = strip.tabs.first(where: { $0.id == id }) else { return nil }
      return TabContextMenu(
        tab: tab, actions: strip.actions,
        canCloseToRight: !tab.isPinned && tab.id != strip.tabs.last?.id, isSplit: strip.isSplit,
        numberedPanes: strip.numberedPanes
      ).macMenu(copy: environment.copyWithConfirmation)
    }

    func globalLocation(_ event: NSEvent) -> CGPoint {
      let section = unsafe viewport?.superview as? MacTabStripSectionView
      let reference = section as NSView? ?? viewport ?? self
      let local = reference.convert(event.locationInWindow, from: nil)
      return CGPoint(x: local.x + (strip?.origin.x ?? 0), y: local.y + (strip?.origin.y ?? 0))
    }

    func drag(_ id: String, from start: CGPoint, to point: CGPoint, ended: Bool) {
      guard let strip, let tab = strip.tabs.first(where: { $0.id == id }) else { return }
      if ended {
        strip.dragEnded(point, tab)
      } else {
        let deltaX = point.x - start.x
        let translation = CGSize(
          width: userInterfaceLayoutDirection == .rightToLeft ? -deltaX : deltaX,
          height: point.y - start.y)
        let widths = widths
        strip.dragChanged(.init(translation: translation, location: point), tab, strip.tabs) {
          $0.id == strip.activeID ? widths.selected : widths.other
        }
      }
    }
  }

  // MARK: - MacTabStripSection

  /// The fixed pinned tabs and the scrolling tabs in one pane of the window strip.
  struct MacTabStripSection: NativeControlConfiguration {
    let section: TabStripSection
    let origin: CGPoint

    typealias Coordinator = Void
    typealias Control = MacTabStripSectionView
    func makeControl(context: Context) -> MacTabStripSectionView {
      MacTabStripSectionView()
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacTabStripSectionView, context: Context
    ) -> CGSize? {
      CGSize(
        width: proposal.width ?? nsView.bounds.width, height: proposal.height ?? TabMetrics.height)
    }

    func refresh(_ view: MacTabStripSectionView, context: Context) {
      view.update(section, origin: origin, environment: context.environment)
    }
  }

  final class MacTabStripSectionView: NSView {
    private let scrolling = MacTabScrollViewport(pinned: false)
    private var pinned: MacTabScrollViewport?
    private let divider = NSBox()
    private var placement: TabStripSectionLayout?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      addSubview(scrolling)
      divider.boxType = .separator
      divider.isHidden = true
      divider.setAccessibilityElement(false)
      addSubview(divider)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ section: TabStripSection, origin: CGPoint, environment: NativeViewContext) {
      func group(_ tabs: [TabItemState], pinned: Bool) -> MacTabStripGroup {
        MacTabStripGroup(
          tabs: tabs, activeID: section.activeID, isFocused: section.isFocused,
          isSplit: section.isSplit, isInTitlebar: section.isInTitlebar,
          numberedPanes: section.numberedPanes, actions: section.actions, drag: section.drag,
          origin: origin, dragChanged: section.dragChanged, dragEnded: section.dragEnded,
          pinned: pinned)
      }

      let pinnedTabs = section.tabs.filter(\.isPinned)
      let next = TabStripSectionLayout(
        pinnedCount: pinnedTabs.count, rightToLeft: environment.layoutDirection == .rightToLeft,
        dividerWidth: 1)
      if placement != next {
        placement = next
        needsLayout = true
      }
      if pinnedTabs.isEmpty {
        pinned?.removeFromSuperview()
        pinned = nil
      } else {
        let viewport = pinned ?? MacTabScrollViewport(pinned: true)
        if pinned == nil {
          addSubview(viewport, positioned: .below, relativeTo: scrolling)
          pinned = viewport
        }
        viewport.update(group(pinnedTabs, pinned: true), environment: environment)
      }
      if divider.isHidden != pinnedTabs.isEmpty { divider.isHidden = pinnedTabs.isEmpty }
      scrolling.update(
        group(
          pinnedTabs.isEmpty ? section.tabs : section.tabs.filter { !$0.isPinned }, pinned: false),
        environment: environment)
    }

    override func layout() {
      super.layout()
      guard let frames = placement?.frames(in: bounds) else { return }
      if let pinned {
        if pinned.frame != frames.pinned { pinned.frame = frames.pinned }
        if divider.frame != frames.divider { divider.frame = frames.divider }
      }
      if scrolling.frame != frames.scrolling { scrolling.frame = frames.scrolling }
    }
  }

  // MARK: - MacTabStripButton

  final class MacTabStripButton: NSButton {
    let tabID: String
    private weak var strip: MacTabStripGroupView?
    private let face = MacTabFaceView()
    private let controls: MacTabInlineControls
    private var tab: TabItemState?
    private var liveStatus: String?
    private var profileColor: NativeColor?
    private var selected = false
    private var shown = false
    private var environment = NativeViewContext()
    private var isCloseHovered = false
    private var badge: NSTextField?
    private var hover: TabHoverCard.Anchor?
    private var preview: TabHoverDetails?
    private var base = NSColor.clear
    private var border = NSColor.clear
    private var highlight = NSColor.clear
    private var isHovered = false
    private var stripDragging = false
    private var start: CGPoint?
    private var didDrag = false

    init(id: String, strip: MacTabStripGroupView) {
      controls = MacTabInlineControls(strip: strip)
      tabID = id
      self.strip = strip
      super.init(frame: .zero)
      isBordered = false
      isTransparent = true
      wantsLayer = true
      target = self
      action = #selector(selectTab)
      addSubview(face)
      face.setAccessibilityElement(false)
      controls.setCloseHovered = { [weak self] hovered in
        self?.isCloseHovered = hovered
        self?.updateHover()
      }
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
          owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard super.hitTest(point) != nil else { return nil }
      let local = convert(point, from: unsafe superview)
      return controls.hitTest(local) ?? self
    }

    func show(
      _ tab: TabItemState, strip: MacTabStripGroup, environment: NativeViewContext, refresh: Bool
    ) {
      let active = tab.id == strip.activeID
      let selected = active && strip.isFocused
      let shown = !selected && (active || tab.paneNumber != nil)
      let status = selected ? environment.tabStatusDetails?.detail(of: tab.id) : nil
      let color = tab.profileColor?.resolved(in: environment)
      self.environment = environment
      guard
        refresh || self.tab != tab || self.selected != selected || self.shown != shown
          || status != liveStatus || color != profileColor
      else { return }
      self.tab = tab
      self.selected = selected
      self.shown = shown
      liveStatus = status
      profileColor = color
      controls.update(tab: tab, environment: environment, in: self)
      updateFace()
      showPaneNumber(tab.paneNumber)
      setAccessibilityLabel(TabItemView.accessibilityLabel(tab))
      setAccessibilityValue(TabItemView.accessibilityValue(tab, isVisibleInOtherPane: shown))
      setAccessibilitySelected(selected)
      setAccessibilityHelp(TabItemView.help(tab, liveStatus: status))
      setAccessibilityIdentifier("tab-\(tab.kind.rawValue)-\(tabID)")
      base = ThemeColor.surface.opacity(selected ? 1 : (shown ? 0.5 : 0)).resolve(in: environment)
      border = ThemeColor.border.opacity(selected ? 1 : (shown ? 0.6 : 0)).resolve(in: environment)
      highlight = ThemeColor.hover.resolve(in: environment)
      preview = TabHoverDetails(
        tab, liveStatus: status, hasSplit: strip.hasSplit)
      stripDragging = strip.drag != nil
      updateHover()
      needsDisplay = true
      needsLayout = true
    }

    private func showPaneNumber(_ number: Int?) {
      guard let number else {
        badge?.isHidden = true
        return
      }
      let label: NSTextField
      if let badge {
        label = badge
      } else {
        label = NSTextField(labelWithString: "")
        label.alignment = .center
        label.font = .monospacedDigitSystemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
        label.wantsLayer = true
        label.layer?.cornerRadius = 3
        label.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        label.setAccessibilityElement(false)
        addSubview(label)
        badge = label
      }
      label.stringValue = String(number)
      label.isHidden = false
    }

    override func layout() {
      super.layout()
      guard let tab else { return }
      let badgeWidth: CGFloat =
        if let badge, !badge.isHidden {
          max(14, badge.intrinsicContentSize.width + 3)
        } else {
          0
        }
      let spacing = Theme.Spacing.small - 2
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func slot(_ offset: CGFloat, width: CGFloat, height: CGFloat) -> NSRect {
        NSRect(
          x: rtl ? bounds.width - offset - width : offset,
          y: (bounds.height - height) / 2, width: width, height: height)
      }
      var leading =
        tab.isPinned
        ? (bounds.width - Theme.Control.icon - badgeWidth - (badgeWidth == 0 ? 0 : spacing)) / 2
        : Theme.Spacing.small + 2
      if let badge, badgeWidth > 0 {
        badge.frame = slot(leading, width: badgeWidth, height: 15)
        leading += badgeWidth + spacing
      }
      var trailing = bounds.width - Theme.Spacing.small - 2
      if let mode = controls.mode {
        let width = TabViewModeSwitch.side.width * 2 + 2
        mode.frame = slot(leading, width: width, height: TabViewModeSwitch.side.height + 2)
        leading += width + spacing
      }
      if let close = controls.close {
        trailing -= TabMetrics.closeSize
        close.frame = slot(trailing, width: TabMetrics.closeSize, height: TabMetrics.closeSize)
        trailing -= spacing
      }
      face.frame = slot(
        leading, width: tab.isPinned ? Theme.Control.icon : max(0, trailing - leading),
        height: TabMetrics.height)
      hover?.frame = bounds
    }

    private var tabShape: NSBezierPath {
      let inBar = environment.tabsInTitlebar
      let rect = bounds.insetBy(dx: 0.25, dy: inBar ? 1.25 : 0.25)
      let radius = inBar ? rect.height / 2 : Theme.Radius.small
      return NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }

    override func draw(_ dirtyRect: NSRect) {
      let shape = tabShape
      base.setFill()
      shape.fill()
      if isHovered {
        highlight.setFill()
        shape.fill()
      }
      shape.lineWidth = 0.5
      border.setStroke()
      shape.stroke()
    }

    override func drawFocusRingMask() {
      tabShape.fill()
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ value: Bool) {
      isHovered = value
      if !value { isCloseHovered = false }
      updateFace()
      updateHover()
      needsDisplay = true
    }

    private func updateFace() {
      guard let tab else { return }
      let marks = TabFaceMarks(tab: tab, selected: selected, hovered: isHovered)
      face.show(
        MacTabFace(
          tab: tab, selected: selected, shown: shown, showsIcon: controls.mode == nil, marks: marks),
        environment: environment)
      controls.showClose(marks.close, in: self)
      if controls.close == nil { isCloseHovered = false }
      needsLayout = true
    }

    private func updateHover() {
      if isHovered && !isCloseHovered && !stripDragging && !didDrag, let preview {
        if let hover {
          if hover.details != preview {
            hover.details = preview
            hover.updateCard()
          }
        } else {
          let anchor = TabHoverCard.Anchor(frame: bounds)
          anchor.details = preview
          addSubview(anchor)
          hover = anchor
        }
      } else if let hover {
        hover.dismiss()
        hover.removeFromSuperview()
        self.hover = nil
      }
    }

    func currentMenu() -> NSMenu? {
      setHovered(false)
      return strip?.menu(for: tabID)
    }

    override func menu(for event: NSEvent) -> NSMenu? { currentMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard let menu = currentMenu() else { return false }
      return menu.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.minY), in: self)
    }

    override func accessibilityPerformPress() -> Bool {
      selectTab()
      return true
    }

    @objc private func selectTab() { strip?.select(tabID) }

    override func mouseDown(with event: NSEvent) {
      if event.modifierFlags.contains(.control), let menu = currentMenu() {
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return
      }
      start = strip?.globalLocation(event)
      didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
      guard let start, let strip else { return }
      let point = strip.globalLocation(event)
      guard didDrag || hypot(point.x - start.x, point.y - start.y) >= 5 else { return }
      didDrag = true
      updateHover()
      strip.drag(tabID, from: start, to: point, ended: false)
    }

    override func mouseUp(with event: NSEvent) {
      guard let start, let strip else { return }
      self.start = nil
      if didDrag {
        didDrag = false
        strip.drag(tabID, from: start, to: strip.globalLocation(event), ended: true)
      } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
        selectTab()
      }
    }
  }
#endif
