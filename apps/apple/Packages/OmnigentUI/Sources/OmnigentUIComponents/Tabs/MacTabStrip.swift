#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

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
  }

  final class MacTabStripGroupView: NSView {
    private(set) var buttons: [MacTabStripButton] = []
    weak var viewport: MacTabScrollViewport?
    private var widths = (selected: TabMetrics.pinnedWidth, other: TabMetrics.pinnedWidth)
    private var titlebarMenu: TitlebarMenuClickView?
    private var strip: MacTabStripGroup?
    private var faceAppearance: TabThemeAppearance?
    var actions: TabActions? { strip?.actions }
    private var environment = NativeViewContext()
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      configureAccessibility(role: .group, isElement: true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    @discardableResult
    func update(_ strip: MacTabStripGroup, environment: NativeViewContext) -> Bool {
      let nextAppearance = TabThemeAppearance(environment)
      let orderChanged = !buttons.elementsEqual(strip.tabs) { $0.tabID == $1.id }
      let reposition =
        orderChanged || self.strip?.activeID != strip.activeID || self.strip?.drag != strip.drag
        || self.strip?.isInTitlebar != strip.isInTitlebar || self.strip?.pinned != strip.pinned
        || faceAppearance?.layoutDirection != nextAppearance.layoutDirection
      let refresh =
        faceAppearance != nextAppearance || self.strip?.hasSplit != strip.hasSplit
        || (self.strip?.drag != nil) != (strip.drag != nil)
        || (self.strip?.actions.setViewMode != nil) != (strip.actions.setViewMode != nil)
      if self.strip?.pinned != strip.pinned {
        setAccessibilityLabel(strip.pinned ? "Pinned tabs" : "Tabs")
      }
      (faceAppearance, self.strip, self.environment) = (nextAppearance, strip, environment)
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
        let offset = leading + (drag?.offset ?? 0)
        button.place(
          in: NSRect(
            x: rtl ? bounds.width - width - offset : offset,
            y: (bounds.height - TabMetrics.height) / 2 + (drag?.isTearing == true ? drag?.lift ?? 0 : 0),
            width: width, height: TabMetrics.height))
        let (depth, alpha): (CGFloat, CGFloat) = (drag == nil ? 0 : 1, drag?.isTearing == true ? 0.75 : 1)
        if button.layer?.zPosition != depth { button.layer?.zPosition = depth }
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
        } else { strip.actions.newTab() }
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
      let local = (section as NSView? ?? viewport ?? self).convert(
        event.locationInWindow, from: nil)
      return CGPoint(x: local.x + (strip?.origin.x ?? 0), y: local.y + (strip?.origin.y ?? 0))
    }

    func drag(_ id: String, from start: CGPoint, to point: CGPoint, ended: Bool) {
      guard let strip, let tab = strip.tabs.first(where: { $0.id == id }) else { return }
      if ended {
        strip.dragEnded(point, tab)
        return
      }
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

  final class MacTabStripButton: NSButton {
    let tabID: String
    private weak var strip: MacTabStripGroupView?
    private let face = TabFaceView(frame: .zero)
    private var mode: TabModeSwitchView?
    private var close: MacTabCloseButton?
    private lazy var closeButton: MacTabCloseButton = {
      let button = MacTabCloseButton()
      (button.target, button.action) = (self, #selector(closeTab))
      button.hoverChanged = { [weak self] hovered in
        self?.isCloseHovered = hovered
        self?.updateHover()
      }
      return button
    }()
    private var tab: TabItemState?
    private var liveStatus: String?
    private var profileColor: NativeColor?
    private var selected = false
    private var shown = false
    private var environment = NativeViewContext()
    private var isCloseHovered = false
    private var badge: TabPaneBadgeLabel?
    private var hover: TabHoverCard.Anchor?
    private var hoverTracker: NativeHoverTracker?
    private var preview: TabHoverDetails?
    private var base = NSColor.clear
    private var border = NSColor.clear
    private var hoverColor = NSColor.clear
    private var isHovered = false
    private var stripDragging = false
    private var start: CGPoint?
    private var didDrag = false

    init(id: String, strip: MacTabStripGroupView) {
      (tabID, self.strip) = (id, strip)
      super.init(frame: .zero)
      (isBordered, isTransparent, wantsLayer, target, action) = (
        false, true, true, self, #selector(selectTab)
      )
      addSubview(face)
      hoverTracker = onHover { [weak self] inside in self?.setHovered(inside) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard super.hitTest(point) != nil else { return nil }
      let local = convert(point, from: unsafe superview)
      return close?.hitTest(local) ?? mode?.hitTest(local) ?? self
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
      (self.tab, self.selected, self.shown, liveStatus, profileColor, hoverColor) = (
        tab, selected, shown, status, color, ThemeColor.hover.resolve(in: environment)
      )
      close?.show(title: tab.displayTitle, id: tabID, hoverColor: hoverColor)
      syncModeSwitch(tab: tab, environment: environment)
      updateFace()
      TabPaneBadgeLabel.sync(
        &badge, number: tab.paneNumber, in: self,
        fontSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize)
      configureAccessibility(
        id: "tab-\(tab.kind.rawValue)-\(tabID)", label: TabItemView.accessibilityLabel(tab),
        value: TabItemView.accessibilityValue(tab, isVisibleInOtherPane: shown),
        help: TabItemView.help(tab, liveStatus: status), selected: selected)
      (base, border, preview, stripDragging) = (
        ThemeColor.surface.opacity(selected ? 1 : (shown ? 0.5 : 0)).resolve(in: environment),
        ThemeColor.border.opacity(selected ? 1 : (shown ? 0.6 : 0)).resolve(in: environment),
        TabHoverDetails(tab, liveStatus: status, hasSplit: strip.hasSplit), strip.drag != nil
      )
      updateHover()
      (needsDisplay, needsLayout) = (true, true)
    }

    private func syncModeSwitch(tab: TabItemState, environment: NativeViewContext) {
      if !tab.isPinned, let value = tab.viewMode, strip?.actions?.setViewMode != nil {
        let buttons =
          mode
          ?? TabModeSwitchView { [weak self] side in
            if let self { strip?.actions?.setViewMode?(tabID, side) }
          }
        if mode == nil {
          mode = buttons
          addSubview(buttons)
          syncAccessibleControls()
        }
        buttons.show(value, environment: environment, hoverColor: hoverColor)
      } else if let mode {
        mode.removeFromSuperview()
        self.mode = nil
        syncAccessibleControls()
      }
    }

    private func syncCloseButton(_ show: Bool, title: String) {
      guard (close != nil) != show else { return }
      if show {
        closeButton.show(title: title, id: tabID, hoverColor: hoverColor)
        close = closeButton
        addSubview(closeButton)
      } else {
        close?.clearHover()
        close?.removeFromSuperview()
        close = nil
      }
      syncAccessibleControls()
    }

    private func syncAccessibleControls() {
      setAccessibilityChildren(([mode, close] as [NSView?]).compactMap { $0 })
    }

    override func layout() {
      super.layout()
      guard let tab else { return }
      let badgeWidth =
        badge.flatMap { $0.isHidden ? nil : max(14, $0.intrinsicContentSize.width + 3) } ?? 0
      TabStripItemFrames(
        in: bounds, pinned: tab.isPinned, rtl: userInterfaceLayoutDirection == .rightToLeft,
        badgeWidth: badgeWidth, hasMode: mode != nil,
        closeWidth: close == nil ? 0 : TabMetrics.closeSize, closeHeight: TabMetrics.closeSize,
        closeMargin: Theme.Spacing.small + 2, faceHeight: TabMetrics.height
      ).apply(badge: badge, mode: mode, close: close, face: face)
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
        hoverColor.setFill()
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
        tab, selected: selected, shown: shown, showsIcon: mode == nil, marks: marks,
        environment: environment)
      syncCloseButton(marks.close, title: tab.displayTitle)
      if close == nil { isCloseHovered = false }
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
      currentMenu()?.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.minY), in: self)
        ?? false
    }
    override func accessibilityPerformPress() -> Bool {
      selectTab()
      return true
    }
    @objc private func selectTab() { strip?.select(tabID) }
    @objc private func closeTab() { strip?.actions?.close(tabID) }

    override func mouseDown(with event: NSEvent) {
      if event.modifierFlags.contains(.control), let menu = currentMenu() {
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return
      }
      (start, didDrag) = (strip?.globalLocation(event), false)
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

  private final class MacTabCloseButton: NSButton {
    var hoverChanged: ((Bool) -> Void)?
    private var hovered = false
    private var hoverColor = NSColor.clear
    private var hoverTracker: NativeHoverTracker?

    init() {
      super.init(frame: .zero)
      (title, isBordered, imagePosition, contentTintColor) = (
        "", false, .imageOnly, .secondaryLabelColor
      )
      image = NativeImage.symbol("xmark", pointSize: 10, weight: .bold)
      setToolTip(TabCloseButton.help)
      setAccessibilityHelp(TabCloseButton.help)
      hoverTracker = onHover { [weak self] inside in self?.setHovered(inside) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(title: String, id: String, hoverColor: NSColor) {
      configureAccessibility(id: TabCloseButton.identifier(id), label: TabCloseButton.label(title))
      if self.hoverColor != hoverColor {
        self.hoverColor = hoverColor
        if hovered { needsDisplay = true }
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      let local = convert(point, from: unsafe superview)
      return hypot(local.x - bounds.midX, local.y - bounds.midY) <= bounds.width / 2 ? hit : nil
    }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }
    override func draw(_ dirtyRect: NSRect) {
      if hovered {
        hoverColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
      }
      super.draw(dirtyRect)
    }
    func clearHover() { setHovered(false) }
    private func setHovered(_ value: Bool) {
      guard value != hovered else { return }
      (hovered, needsDisplay) = (value, true)
      hoverChanged?(value)
    }
  }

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
      (clipsToBounds, document.viewport) = (false, self)
      if let scroll {
        let clip = scroll.contentView
        (clip.drawsBackground, clip.postsBoundsChangedNotifications) = (false, true)
        NotificationCenter.default.addObserver(
          self, selector: #selector(updateFade), name: NSView.boundsDidChangeNotification,
          object: clip)
        (
          scroll.drawsBackground, scroll.borderType, scroll.hasHorizontalScroller,
          scroll.hasVerticalScroller, scroll.verticalScrollElasticity, scroll.documentView,
          scroll.wantsLayer
        ) = (false, .noBorder, false, false, .none, document, true)
        addSubview(scroll)
      } else {
        addSubview(document)
      }
    }

    func update(_ strip: MacTabStripGroup, environment: NativeViewContext) {
      let selected = strip.tabs.first { $0.id == strip.activeID }?.id
      if selected != activeID { reveal = true }
      (activeID, reduceMotion) = (selected, environment.accessibilityReduceMotion)
      if document.update(strip, environment: environment) || reveal { requestLayout() }
    }

    override func arrange(in rect: CGRect) {
      if let scroll, scroll.frame != rect {
        if let active = document.buttons.first(where: { $0.tabID == activeID }),
          scroll.contentView.bounds.intersects(active.frame)
        { reveal = true }
        scroll.place(in: rect)
      }
      let width = scroll?.contentSize.width ?? rect.width
      guard width > 0 else { return }
      document.place(
        in: NSRect(x: 0, y: 0, width: document.measure(viewportWidth: width), height: rect.height))
      document.positionButtons()
      if let scroll, reveal {
        let clip = scroll.contentView
        let initial =
          document.userInterfaceLayoutDirection == .rightToLeft ? document.bounds.maxX - width : 0
        let target = Self.revealOrigin(
          current: firstLayout ? initial : clip.bounds.minX, viewport: width,
          content: document.bounds.width,
          button: document.buttons.first { $0.tabID == activeID }?.frame)
        let origin = NSPoint(x: target, y: clip.bounds.minY)
        if !firstLayout, !reduceMotion, unsafe window?.isVisible == true,
          clip.bounds.origin != origin
        {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            clip.animator().setBoundsOrigin(origin)
          }
        } else { clip.scroll(to: origin) }
      }
      (firstLayout, reveal) = (false, false)
      updateFade()
    }

    static func revealOrigin(current: CGFloat, viewport: CGFloat, content: CGFloat, button: NSRect?)
      -> CGFloat
    {
      let maximum = max(0, content - viewport)
      guard let button else { return min(max(0, current), maximum) }
      return min(max(0, min(button.minX, max(current, button.maxX - viewport))), maximum)
    }
    @objc private func updateFade() { if let scroll { fade.update(scroll) } }
  }

  struct MacTabStripControls {
    let overview: TabOverviewMenu
    let entries: (() -> [TabMenuEntry])?
    let arrange: (() -> Void)?

    final class Controls: NSView {
      private let overview = TabOverviewMenu.makeButton()
      private lazy var newTab = Button()
      private lazy var launchers: MacDeferredMenuButton = {
        let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
        (button.isBordered, button.imagePosition, button.symbolConfiguration,
          button.contentTintColor) = (
          false, .imageOnly, .init(pointSize: WorkspaceToolbarIcon.points, weight: .medium),
          .labelColor
        )
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.addItem(withTitle: "")
        button.item(at: 0)?.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        button.synchronizeTitleAndSelectedItem()
        button.menu?.autoenablesItems = false
        button.identify("tab-new")
        return button
      }()
      private lazy var pane = Button()
      private lazy var warning: NativeIcon = {
        let view = NativeIcon(symbol: "exclamationmark.triangle")
        view.configureAccessibility(id: "tab-issue", isElement: true)
        return view
      }()
      private var items: [NSView] = []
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
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      override var intrinsicContentSize: NSSize {
        CGSize(width: width, height: WorkspaceToolbarIcon.side)
      }
      private func itemWidth(_ view: NSView) -> CGFloat {
        view === warning ? 16 : WorkspaceToolbarIcon.side
      }

      func show(_ controls: MacTabStripControls, in environment: NativeViewContext) {
        let (model, locale) = (controls.overview, environment.locale)
        model.configure(overview, locale: locale)
        var next: [NSView] = []
        if let entries = controls.entries {
          launchers.entries = entries
          launchers.identify("tab-new", label: String(localized: "New tab", locale: locale))
          launchers.toolTip = String(
            localized: "Open a side chat, terminal or browser in a new tab", locale: locale)
          next.append(launchers)
        } else {
          newTab.show(
            symbol: "plus", label: String(localized: "New tab", locale: locale),
            help: String(localized: "New tab (Command-T)", locale: locale), id: "tab-new",
            run: model.actions.newTab)
          next.append(newTab)
        }
        if let arrange = controls.arrange {
          pane.show(
            symbol: "rectangle.3.group", label: String(localized: "Layout", locale: locale),
            help: String(localized: "Arrange Panes", locale: locale), id: "arrange-panes",
            run: arrange)
          next.append(pane)
        } else if let toggle = model.actions.toggleSplit {
          let label = String(
            localized: model.state.split == nil ? "Show Split View" : "Hide Split View",
            locale: locale)
          pane.show(
            symbol: "rectangle.split.2x1", label: label, help: label, id: "tab-toggle-split",
            run: toggle)
          next.append(pane)
        }
        next.append(overview)
        if let issue = model.state.issue {
          (warning.toolTip, warning.contentTintColor) = (
            issue, Theme.warning.resolve(in: environment)
          )
          warning.setAccessibilityLabel(issue)
          next.append(warning)
        }
        if environment.isRightToLeft != rightToLeft {
          (rightToLeft, needsLayout) = (environment.isRightToLeft, true)
        }
        hoverColor = ThemeColor.hover.resolve(in: environment)
        guard !items.elementsEqual(next, by: ===) else { return }
        for item in items where !next.contains(where: { $0 === item }) { item.removeFromSuperview() }
        for view in next where unsafe view.superview !== self { addSubview(view) }
        items = next
        setAccessibilityChildren(next)
        width =
          next.reduce(0) { $0 + itemWidth($1) } + CGFloat(next.count - 1) * WorkspaceToolbarIcon.gap
        invalidateIntrinsicContentSize()
        needsLayout = true
        updateHover(.zero)
      }

      override func layout() {
        super.layout()
        var leading: CGFloat = 0
        for item in items {
          let itemWidth = self.itemWidth(item)
          item.frame = item.frame(
            forAlignmentRect: bounds.horizontalSlot(
              leading, width: itemWidth, height: WorkspaceToolbarIcon.side, rtl: rightToLeft))
          leading += itemWidth + WorkspaceToolbarIcon.gap
        }
      }

      override func mouseMoved(with event: NSEvent) { hover(at: event) }
      override func mouseEntered(with event: NSEvent) { hover(at: event) }
      override func mouseExited(with event: NSEvent) { updateHover(.zero) }

      private func hover(at event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let active = items.first {
          $0 !== overview && $0 is NSButton && $0.alignmentRect(forFrame: $0.frame).contains(point)
        }
        updateHover(active.map { $0.alignmentRect(forFrame: $0.frame) } ?? .zero)
      }

      private func updateHover(_ rect: CGRect) {
        if rect != hoverFrame { (hoverFrame, needsDisplay) = (rect, true) }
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
        (cell, isBordered, imagePosition, target, action) = (
          AccessibleCell(textCell: ""), false, .imageOnly, self, #selector(activate)
        )
        WorkspaceToolbarIcon.style(self)
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }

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

  extension TabHoverCard {
    final class Card: NativeLayoutView {
      private let material = NativeBlurSurface(style: .popover, cornerRadius: 8)
      private let icon = NativeIcon()
      private let labels = MacTabHoverLabels()
      private var symbol: String?
      override var acceptsFirstResponder: Bool { false }

      init(details: TabHoverDetails) {
        super.init(frame: .zero)
        hitTestBehavior = .ignoreAll
        material.effectView.layer?.borderWidth = 1
        for child in [material, icon, labels] as [NSView] { addSubview(child) }
        setAccessibilityChildren([])
        applyBorder()
        show(details)
      }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBorder()
        labels.needsDisplay = true
      }

      private func applyBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
          material.effectView.layer?.borderColor = NSColor.separatorColor.cgColor
        }
      }

      func show(_ details: TabHoverDetails) {
        if symbol != details.symbol {
          symbol = details.symbol
          icon.image = NSImage(systemSymbolName: details.symbol, accessibilityDescription: nil)
        }
        labels.show([details.title, details.context] + details.details)
      }

      func fit(in availableWidth: CGFloat) {
        let inset: CGFloat = 14
        let width = max(0, min(284, availableWidth))
        let textWidth = max(0, width - 2 * inset)
        let (symbolWidth, rtl) = (min(16, textWidth), isLayoutRightToLeft)
        let size = labels.measure(width: textWidth, symbolWidth: symbolWidth, rtl: rtl)
        labels.place(x: inset, y: inset, width: size.width, height: size.height)
        icon.place(
          x: rtl ? width - inset - symbolWidth : inset, y: inset, width: symbolWidth,
          height: symbolWidth)
        let cardSize = CGSize(width: width, height: size.height + 2 * inset)
        if frame.size != cardSize { setFrameSize(cardSize) }
        material.place(in: bounds.insetBy(dx: 4, dy: 4))
      }
      override func arrange(in rect: CGRect) {}
    }
  }

  private final class MacTabHoverLabels: NSView {
    private var texts: [String] = []
    private var rendered: [(value: NSAttributedString, frame: CGRect)] = []
    private let styles: [NSFont.TextStyle] = [.headline, .subheadline, .caption1]
    override var isFlipped: Bool { true }
    @objc var drawnText: String { texts.joined(separator: "\n") }

    func show(_ strings: [String]) {
      if texts != strings { (texts, needsDisplay) = (strings, true) }
    }

    func measure(width: CGFloat, symbolWidth: CGFloat, rtl: Bool) -> CGSize {
      let style = NSMutableParagraphStyle()
      style.alignment = rtl ? .right : .left
      var top: CGFloat = 0
      rendered = texts.enumerated().map { index, string in
        let font = NSFont.preferredFont(forTextStyle: styles[min(index, styles.count - 1)])
        let value = NSAttributedString(
          string: string,
          attributes: [
            .font: font, .foregroundColor: index < 2 ? NSColor.labelColor : .secondaryLabelColor,
            .paragraphStyle: style,
          ])
        let leading = index == 0 ? min(width, symbolWidth + 6) : 0
        let available = width - leading
        let measured = ceil(
          value.boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
          ).height)
        let height = max(index == 0 ? symbolWidth : 0, measured)
        let rect = CGRect(x: rtl ? 0 : leading, y: top, width: available, height: height)
        top += height + 4
        return (value, rect)
      }
      needsDisplay = true
      return CGSize(width: width, height: max(0, top - 4))
    }

    override func draw(_ dirtyRect: NSRect) {
      for line in rendered where line.frame.intersects(dirtyRect) {
        line.value.draw(with: line.frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
      }
    }
  }

  final class TitlebarMenuClickView: NSView {
    var makeMenu: (@MainActor () -> NSMenu)?
    var menuAtPoint: ((NSPoint) -> (@MainActor () -> NSMenu)?)?
    var present: @MainActor (NSMenu, NSPoint, NSView) -> Void = { menu, point, view in
      menu.popUp(positioning: nil, at: point, in: view)
    }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      guard unsafe window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
        [weak self] event in
        // coverage:off the monitor sees only real clicks; the tab menu flow
        self?.takes(event) == true ? nil : event
        // coverage:on
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }
    func menuBuilder(at point: NSPoint) -> (@MainActor () -> NSMenu)? {
      menuAtPoint?(point) ?? makeMenu
    }

    func takes(_ event: NSEvent) -> Bool {
      guard let window = unsafe window, event.window === window, !isHiddenOrHasHiddenAncestor else {
        return false
      }
      let point = convert(event.locationInWindow, from: nil)
      guard
        Self.isMenuClick(
          isRightButton: event.type == .rightMouseDown, modifiers: event.modifierFlags,
          isInside: visibleRect.contains(point)), let makeMenu = menuBuilder(at: point)
      else { return false }
      Task { @MainActor [weak self] in
        if let self { present(makeMenu(), point, self) }
      }
      return true
    }

    static func isMenuClick(isRightButton: Bool, modifiers: NSEvent.ModifierFlags, isInside: Bool)
      -> Bool
    { isInside && (isRightButton || modifiers.contains(.control)) }
  }
#endif
