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
          Theme.running, Theme.failure,
        ]
        colors =
          roles.map { $0.resolve(in: values) } + [NativeColor.systemAccent.resolved(in: values)]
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
        button.place(
          in: MacTabStripGroup.frame(
            leading: leading, width: width, size: bounds.size, rtl: rtl, drag: drag))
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
      let section = unsafe viewport?.superview as? TabStripSectionContainer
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

  // MARK: - MacTabStripButton

  final class MacTabStripButton: NSButton {
    let tabID: String
    private weak var strip: MacTabStripGroupView?
    private let face = MacTabFaceView(frame: .zero)
    private let controls: MacTabInlineControls
    private var tab: TabItemState?
    private var liveStatus: String?
    private var profileColor: NativeColor?
    private var selected = false
    private var shown = false
    private var environment = NativeViewContext()
    private var isCloseHovered = false
    private var badge: NativeLabel?
    private var hover: TabHoverCard.Anchor?
    private var hoverTracker: NativeHoverTracker?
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
      controls.setCloseHovered = { [weak self] hovered in
        self?.isCloseHovered = hovered
        self?.updateHover()
      }
      hoverTracker = onHover { [weak self] inside in self?.setHovered(inside) }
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
      configureAccessibility(
        id: "tab-\(tab.kind.rawValue)-\(tabID)", label: TabItemView.accessibilityLabel(tab),
        value: TabItemView.accessibilityValue(tab, isVisibleInOtherPane: shown),
        help: TabItemView.help(tab, liveStatus: status), selected: selected)
      base = ThemeColor.surface.opacity(selected ? 1 : (shown ? 0.5 : 0)).resolve(in: environment)
      border = ThemeColor.border.opacity(selected ? 1 : (shown ? 0.6 : 0)).resolve(in: environment)
      highlight = ThemeColor.hover.resolve(in: environment)
      preview = TabHoverDetails(tab, liveStatus: status, hasSplit: strip.hasSplit)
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
      let label: NativeLabel
      if let badge {
        label = badge
      } else {
        label = NativeLabel(
          font: .monospacedDigit(
            size: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold),
          lines: 1)
        label.align(.center)
        label.setSurface(background: .quaternaryLabelColor, cornerRadius: 3, continuous: false)
        label.configureAccessibility(isElement: false)
        addSubview(label)
        badge = label
      }
      label.value = String(number)
      label.isHidden = false
    }

    override func layout() {
      super.layout()
      guard let tab else { return }
      let badgeWidth: CGFloat =
        if let badge, !badge.isHidden { max(14, badge.intrinsicContentSize.width + 3) } else { 0 }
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

    override func drawFocusRingMask() { tabShape.fill() }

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

  // MARK: - MacTabScrollViewport

  /// Owns scrolling, sizing and active-tab reveal. Scroll events only update the clip's fade.
  final class MacTabScrollViewport: NativeLayoutView {
    private let document = MacTabStripGroupView()
    private let scroll: NSScrollView?
    private let fade = TabOverflowFadeMask(width: TabOverflowFade.width)
    private var activeID: String?
    private var reveal = true
    private var firstLayout = true
    private var reduceMotion = false

    init(pinned: Bool) {
      scroll = pinned ? nil : NSScrollView()
      super.init(frame: .zero)
      clipsToBounds = false
      document.viewport = self
      if let scroll {
        let clip = scroll.contentView
        clip.drawsBackground = false
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
          self, selector: #selector(updateFade),
          name: NSView.boundsDidChangeNotification, object: clip)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = document
        scroll.wantsLayer = true
        addSubview(scroll)
      } else {
        addSubview(document)
      }
    }

    func update(_ strip: MacTabStripGroup, environment: NativeViewContext) {
      let selected = strip.tabs.first { $0.id == strip.activeID }?.id
      if selected != activeID { reveal = true }
      activeID = selected
      reduceMotion = environment.accessibilityReduceMotion
      if document.update(strip, environment: environment) || reveal { requestLayout() }
    }

    override func arrange(in rect: CGRect) {
      if let scroll, scroll.frame != rect {
        if let active = document.buttons.first(where: { $0.tabID == activeID }),
          scroll.contentView.bounds.intersects(active.frame)
        {
          reveal = true
        }
        scroll.place(in: rect)
      }
      let width = scroll?.contentSize.width ?? rect.width
      guard width > 0 else { return }
      document.place(
        in: NSRect(x: 0, y: 0, width: document.measure(viewportWidth: width), height: rect.height))
      document.positionButtons()
      if let scroll, reveal {
        let clip = scroll.contentView
        let button = document.buttons.first { $0.tabID == activeID }
        let initial =
          document.userInterfaceLayoutDirection == .rightToLeft ? document.bounds.maxX - width : 0
        let current = firstLayout ? initial : clip.bounds.minX
        let target = Self.revealOrigin(
          current: current, viewport: width, content: document.bounds.width, button: button?.frame)
        let origin = NSPoint(x: target, y: clip.bounds.minY)
        let windowVisible = unsafe window?.isVisible == true
        if !firstLayout && !reduceMotion && windowVisible && clip.bounds.origin != origin {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            clip.animator().setBoundsOrigin(origin)
          }
        } else {
          clip.scroll(to: origin)
        }
      }
      firstLayout = false
      reveal = false
      updateFade()
    }

    static func revealOrigin(current: CGFloat, viewport: CGFloat, content: CGFloat, button: NSRect?)
      -> CGFloat
    {
      let maximum = max(0, content - viewport)
      guard let button else { return min(max(0, current), maximum) }
      let origin = min(button.minX, max(current, button.maxX - viewport))
      return min(max(0, origin), maximum)
    }

    @objc private func updateFade() {
      if let scroll { fade.update(scroll) }
    }
  }

  // MARK: - MacTabStripControls

  /// Native controls for the trailing edge of the workspace tab strip.
  struct MacTabStripControls {
    let overview: TabOverviewMenu
    let entries: (() -> [TabMenuEntry])?
    let arrange: (() -> Void)?

    private struct Item: Equatable {
      let view: NSView
      var width: CGFloat = WorkspaceToolbarIcon.side
      var height: CGFloat = WorkspaceToolbarIcon.side
    }

    final class Controls: NSView {
      private let overview = TabOverviewMenu.makeButton()
      private lazy var newTab = Button()
      private lazy var launchers: MacDeferredMenuButton = {
        let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
        button.configureTabMenuFace(
          "plus", size: WorkspaceToolbarIcon.points, weight: .medium, id: "tab-new")
        return button
      }()
      private lazy var pane = Button()
      private lazy var warning: NativeIcon = {
        let view = NativeIcon(symbol: "exclamationmark.triangle")
        view.configureAccessibility(id: "tab-issue", isElement: true)
        return view
      }()
      private var items: [Item] = []
      private var width: CGFloat = 0
      private var rightToLeft = false
      private var hoverColor = NSColor.clear
      private var hoverFrame = CGRect.zero

      override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        addTrackingArea(
          NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited],
            owner: self))
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      override var intrinsicContentSize: NSSize {
        CGSize(width: width, height: WorkspaceToolbarIcon.side)
      }

      func show(_ controls: MacTabStripControls, in environment: NativeViewContext) {
        let model = controls.overview
        let locale = environment.locale
        model.configure(overview, locale: locale)
        var next: [Item] = []
        if let entries = controls.entries {
          launchers.entries = entries
          launchers.identify("tab-new", label: String(localized: "New tab", locale: locale))
          launchers.toolTip = String(
            localized: "Open a side chat, terminal or browser in a new tab", locale: locale)
          next.append(Item(view: launchers))
        } else {
          newTab.show(
            symbol: "plus", label: String(localized: "New tab", locale: locale),
            help: String(localized: "New tab (Command-T)", locale: locale), id: "tab-new",
            run: model.actions.newTab)
          next.append(Item(view: newTab))
        }
        if let arrange = controls.arrange {
          pane.show(
            symbol: "rectangle.3.group", label: String(localized: "Layout", locale: locale),
            help: String(localized: "Arrange Panes", locale: locale), id: "arrange-panes",
            run: arrange)
          next.append(Item(view: pane))
        } else if let toggle = model.actions.toggleSplit {
          let label =
            model.state.split == nil
            ? String(localized: "Show Split View", locale: locale)
            : String(localized: "Hide Split View", locale: locale)
          pane.show(
            symbol: "rectangle.split.2x1", label: label, help: label, id: "tab-toggle-split",
            run: toggle)
          next.append(Item(view: pane))
        }
        next.append(Item(view: overview))
        if let issue = model.state.issue {
          warning.toolTip = issue
          warning.setAccessibilityLabel(issue)
          warning.contentTintColor = Theme.warning.resolve(in: environment)
          next.append(Item(view: warning, width: 16))
        }
        let rtl = environment.isRightToLeft
        if rtl != rightToLeft {
          rightToLeft = rtl
          needsLayout = true
        }
        hoverColor = ThemeColor.hover.resolve(in: environment)
        install(next)
      }

      private func install(_ next: [Item]) {
        let views = next.map(\.view)
        guard items != next else { return }
        for item in items where !views.contains(item.view) { item.view.removeFromSuperview() }
        for view in views where unsafe view.superview !== self { addSubview(view) }
        items = next
        setAccessibilityChildren(views)
        width =
          next.reduce(0) { $0 + $1.width } + CGFloat(next.count - 1) * WorkspaceToolbarIcon.gap
        invalidateIntrinsicContentSize()
        needsLayout = true
        updateHover(.zero)
      }

      override func layout() {
        super.layout()
        var leading: CGFloat = 0
        for item in items {
          let rect = NSRect(
            x: rightToLeft ? bounds.width - leading - item.width : leading,
            y: (bounds.height - item.height) / 2, width: item.width, height: item.height)
          item.view.frame = item.view.frame(forAlignmentRect: rect)
          leading += item.width + WorkspaceToolbarIcon.gap
        }
      }

      override func mouseMoved(with event: NSEvent) { hover(at: event) }
      override func mouseEntered(with event: NSEvent) { hover(at: event) }
      override func mouseExited(with event: NSEvent) { updateHover(.zero) }

      private func hover(at event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let active = items.first { item in
          let view = item.view
          return view !== overview && view is NSButton
            && view.alignmentRect(forFrame: view.frame).contains(point)
        }
        updateHover(active.map { $0.view.alignmentRect(forFrame: $0.view.frame) } ?? .zero)
      }

      private func updateHover(_ rect: CGRect) {
        if rect != hoverFrame {
          hoverFrame = rect
          needsDisplay = true
        }
      }

      override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !hoverFrame.isEmpty else { return }
        hoverColor.setFill()
        NSBezierPath(
          roundedRect: hoverFrame, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
        ).fill()
      }
    }

    private final class Button: MacPressButton {
      private var run: (() -> Void)?
      private var symbol: String?

      override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

      override init(frame: NSRect) {
        super.init(frame: frame)
        cell = AccessibleCell(textCell: "")
        isBordered = false
        imagePosition = .imageOnly
        WorkspaceToolbarIcon.style(self)
        target = self
        action = #selector(activate)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      func show(symbol: String, label: String, help: String, id: String, run: @escaping () -> Void)
      {
        self.run = run
        if self.symbol != symbol {
          self.symbol = symbol
          image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        toolTip = help
        identify(id, label: label)
      }

      @objc private func activate() { run?() }
    }
  }
#endif
