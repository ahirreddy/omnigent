#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform
  final class MacTabStripGroupView: NSView {
    private(set) var buttons: [MacTabStripButton] = []
    weak var viewport: MacTabScrollViewport?
    private var widths = (selected: TabMetrics.pinnedWidth, other: TabMetrics.pinnedWidth)
    private var (titlebarMenu, group, faceApp, env): (TitlebarMenuClickView?, TabStripGroup?, TabThemeAppearance?, TabCtx) = (nil, nil, nil, .init())
    var actions: TabActions? { group?.section.actions }
    nonisolated override var isFlipped: Bool { true }
    override init(frame: NSRect) {
      super.init(frame: frame)
      clipsToBounds = false
      configureAccessibility(role: .group, isElement: true)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    @discardableResult func update(_ next: TabStripGroup, env: TabCtx) -> (reposition: Bool, replacedAll: Bool) {
      let (nextApp, sec, old) = (TabThemeAppearance(env), next.section, group?.section)
      let orderChg = !buttons.elementsEqual(next.tabs) { $0.tabID == $1.id }
      let reposition = orderChg || old?.activeID != sec.activeID || old?.drag != sec.drag || old?.isInTitlebar != sec.isInTitlebar || group?.pinned != next.pinned || faceApp?.layoutDirection != nextApp.layoutDirection
      let refresh = faceApp != nextApp || group?.hasSplit != next.hasSplit || (old?.drag != nil) != (sec.drag != nil) || (old?.actions.setViewMode != nil) != (sec.actions.setViewMode != nil)
      if group?.pinned != next.pinned { setAccessibilityLabel(next.pinned ? "Pinned tabs" : "Tabs") }
      (faceApp, group, self.env) = (nextApp, next, env)
      var replacedAll = false
      if orderChg {
        var prev = buttons.keyed(by: \.tabID)
        let hadButtons = !prev.isEmpty
        var reusedAny = false
        buttons = next.tabs.map { tab in
          if let existing = prev.removeValue(forKey: tab.id) {
            reusedAny = true
            return existing
          }
          return MacTabStripButton(id: tab.id, strip: self).tabWith { addSubview($0) }
        }
        replacedAll = hadButtons && !reusedAny
        for removed in prev.values { removed.removeFromSuperview() }
        setAccessibilityChildren(buttons)
      }
      for (btn, tab) in zip(buttons, next.tabs) { btn.show(tab, next, env, refresh: refresh) }
      if sec.isInTitlebar {
        _ = ensure(&titlebarMenu) {
          TitlebarMenuClickView().tabWith { mon in
            mon.menuAtPoint = { [weak self] pos in
              self?.buttons.first { $0.frame.contains(pos) }.map { hit in { @MainActor [weak hit] in hit?.currentMenu() ?? NSMenu() } }
            }
          }
        }
      } else if let menu = titlebarMenu {
        menu.stop()
        detachView(&titlebarMenu)
      }
      return (reposition, replacedAll)
    }
    func measure(viewportWidth: CGFloat) -> CGFloat {
      guard let group else { return viewportWidth }
      let hasActive = group.tabs.contains { $0.id == group.section.activeID }
      widths = group.pinned ? (TabMetrics.pinnedWidth, TabMetrics.pinnedWidth) : TabStrip.widths(available: viewportWidth, count: buttons.count, includesSelected: hasActive)
      return max(viewportWidth, widths.other * CGFloat(buttons.count) + (hasActive ? widths.selected - widths.other : 0) + CGFloat(max(0, buttons.count - 1)) * TabMetrics.spacing)
    }
    func positionButtons() {
      guard let group else { return }
      titlebarMenu?.frame = bounds
      let (rtl, sec) = (isLayoutRightToLeft, group.section)
      var lead: CGFloat = 0
      for btn in buttons {
        let drag = sec.drag.flatMap { $0.id == btn.tabID ? $0 : nil }
        let wid = btn.tabID == sec.activeID ? widths.selected : widths.other
        let (off, lift) = (lead + (drag?.offset ?? 0), drag?.isTearing == true ? drag?.lift ?? 0 : 0)
        btn.place(x: rtl ? bounds.width - wid - off : off, y: (bounds.height - TabMetrics.height) / 2 + lift, width: wid, height: TabMetrics.height)
        let (depth, alpha): (CGFloat, CGFloat) = (drag == nil ? 0 : 1, drag?.isTearing == true ? 0.75 : 1)
        if btn.layer?.zPosition != depth { btn.layer?.zPosition = depth }
        if btn.alphaValue != alpha { btn.alphaValue = alpha }
        lead += wid + TabMetrics.spacing
      }
    }
    override func mouseDown(with event: NSEvent) {
      guard let sec = group?.section else { return }
      if event.clickCount == 2 {
        if sec.isInTitlebar, let win = unsafe window {
          switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
          case "Minimize": win.performMiniaturize(nil)
          case "None": break
          default: win.performZoom(nil)
          }
        } else if !sec.isInTitlebar { sec.actions.newTab() }
      } else if sec.isInTitlebar { unsafe window?.performDrag(with: event) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { group?.section.isInTitlebar == true || super.acceptsFirstMouse(for: event) }
    func menu(for id: String) -> NSMenu? {
      guard let group, let tab = group.tabs.first(where: { $0.id == id }) else { return nil }
      return group.section.contextMenu(for: tab, right: !tab.isPinned && tab.id != group.tabs.last?.id).tabMacMenu(copy: env.copyWithConfirmation)
    }
    func globalLocation(_ event: NSEvent) -> CGPoint {
      let sec = unsafe viewport?.superview as? TabStripSectionContainer
      let loc = (sec as NSView? ?? viewport ?? self).convert(event.locationInWindow, from: nil)
      return CGPoint(x: loc.x + (group?.origin.x ?? 0), y: loc.y + (group?.origin.y ?? 0))
    }
    func drag(_ id: String, from start: CGPoint, to pos: CGPoint, ended: Bool) {
      guard let group, let tab = group.tabs.first(where: { $0.id == id }) else { return }
      if ended {
        group.section.dragEnded(pos, tab)
        return
      }
      let (sec, wid) = (group.section, widths)
      let ptr = TabDrag.Pointer(translation: CGSize(width: isLayoutRightToLeft ? start.x - pos.x : pos.x - start.x, height: pos.y - start.y), location: pos)
      sec.dragChanged(ptr, tab, group.tabs) { $0.id == sec.activeID ? wid.selected : wid.other }
    }
  }
  final class MacTabStripButton: NSButton {
    private struct LayoutTier: Equatable {
      let (iconOnly, hideMode, hideHoverClose, narrow): (Bool, Bool, Bool, Bool)
      init(width: CGFloat = 0, selected: Bool = false, pinned: Bool = false) {
        guard !pinned, width > 0 else {
          (iconOnly, hideMode, hideHoverClose, narrow) = (false, false, false, false)
          return
        }
        iconOnly = width < (selected ? 44 : 56)
        hideMode = selected ? width < 96 : width < 120
        hideHoverClose = !selected && width < 60
        narrow = width < 108
      }
    }
    let tabID: String
    private weak var strip: MacTabStripGroupView?
    private let face = TabFaceView()
    private var (mode, close, tab, liveStatus, profileCol): (TabModeSwitchView?, MacTabCloseButton?, TabItemState?, String?, NativeColor?) = (nil, nil, nil, nil, nil)
    private var (selected, shown, isCloseHovered, isHovered, stripDragging, didDrag, env) = (false, false, false, false, false, false, TabCtx())
    private var (badge, hover, hoverTrack, preview, start): (TabPaneBadgeLabel?, TabHoverAnchor?, NativeHoverTracker?, TabHoverDetails?, CGPoint?) = (nil, nil, nil, nil, nil)
    private var (base, border, hoverColor, tier) = (NSColor.clear, NSColor.clear, NSColor.clear, LayoutTier())
    init(id: String, strip: MacTabStripGroupView) {
      (tabID, self.strip) = (id, strip)
      super.init(frame: .zero)
      (isBordered, isTransparent, wantsLayer, target, action) = (false, true, true, self, #selector(selectTab))
      addSubview(face)
      hoverTrack = onHover { [weak self] inside in self?.setHovered(inside) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard super.hitTest(point) != nil else { return nil }
      let loc = convert(point, from: unsafe superview)
      return (close?.isHidden == false ? close?.hitTest(loc) : nil) ?? (mode?.isHidden == false ? mode?.hitTest(loc) : nil) ?? self
    }
    func show(_ tab: TabItemState, _ group: TabStripGroup, _ env: TabCtx, refresh: Bool) {
      let (sec, col) = (group.section, tab.profileColor?.resolved(in: env))
      let (sel, shown) = sec.tabHighlight(tab)
      let status = sel ? env.tabStatusDetails?.detail(of: tab.id) : nil
      self.env = env
      guard refresh || self.tab != tab || selected != sel || self.shown != shown || status != liveStatus || col != profileCol else { return }
      (self.tab, selected, self.shown, liveStatus, profileCol, hoverColor) = (tab, sel, shown, status, col, env.tint(.hover))
      close?.show(title: tab.displayTitle, id: tabID, hoverColor: hoverColor)
      if !tab.isPinned, let val = tab.viewMode, strip?.actions?.setViewMode != nil {
        let had = mode != nil
        let btns = ensure(&mode) { TabModeSwitchView { [weak self] side in if let self { strip?.actions?.setViewMode?(tabID, side) } } }
        if !had { syncAccessible() }
        btns.show(val, env: env, hoverColor: hoverColor)
      } else if mode != nil {
        detachView(&mode)
        syncAccessible()
      }
      tier = LayoutTier(width: bounds.width, selected: sel, pinned: tab.isPinned)
      updateFace()
      TabPaneBadgeLabel.sync(&badge, tab.paneNumber, in: self, NSFont.preferredFont(forTextStyle: .caption2).pointSize)
      tab.tabA11y(on: self, sel: sel, shown: shown, live: status)
      (base, border) = (env.tint(ThemeColor.surface.opacity(sel ? 1 : (shown ? 0.5 : 0))), env.tint(ThemeColor.border.opacity(sel ? 1 : (shown ? 0.6 : 0))))
      (preview, stripDragging) = (TabHoverDetails(tab, liveStatus: status, hasSplit: group.hasSplit), sec.drag != nil)
      updateHover()
      (needsDisplay, needsLayout) = (true, true)
    }
    private func syncAccessible() { setAccessibilityChildren(([mode, close] as [NSView?]).compactMap { $0?.isHidden == false ? $0 : nil }) }
    override func layout() {
      super.layout()
      guard let tab else { return }
      let nextTier = LayoutTier(width: bounds.width, selected: selected, pinned: tab.isPinned)
      if nextTier != tier {
        tier = nextTier
        updateFace(requestLayout: false)
      }
      let closeW = close?.isHidden == false ? TabMetrics.closeSize : 0
      let closeInset: CGFloat = tier.narrow ? Space.extraSmall + 2 : Space.small + 2
      let activeMode = mode?.isHidden == false ? mode : nil
      TabStripItemFrames.layout(
        in: bounds, pin: tab.isPinned || tier.iconOnly, rtl: isLayoutRightToLeft, badge: (badge, 3),
        mode: activeMode, close: (close, closeW, TabMetrics.closeSize, closeInset), face: face,
        faceH: TabMetrics.height, narrow: tier.narrow)
      hover?.frame = bounds
    }
    private var tabShape: NSBezierPath {
      let box = bounds.insetBy(dx: 0.25, dy: env.tabsInTitlebar ? 1.25 : 0.25)
      let rad = env.tabsInTitlebar ? box.height / 2 : Theme.Radius.small
      return NSBezierPath(roundedRect: box, xRadius: rad, yRadius: rad)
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
    private func setHovered(_ val: Bool) {
      isHovered = val
      if !val { isCloseHovered = false }
      updateFace()
      updateHover()
      needsDisplay = true
    }
    private func updateFace(requestLayout: Bool = true) {
      guard let tab else { return }
      let modeHidden = tier.hideMode
      if let mode, mode.isHidden != modeHidden {
        mode.isHidden = modeHidden
        syncAccessible()
      }
      let showsIcon = mode == nil || modeHidden
      let showClose = face.show(
        tab, sel: selected, shown: shown, hov: isHovered, showsIcon: showsIcon,
        iconOnly: tier.iconOnly, allowsHoverClose: !tier.hideHoverClose, env: env)
      if (close?.isHidden == false) != showClose {
        if showClose {
          let btn = ensure(&close) {
            MacTabCloseButton().tabWith { btn in
              (btn.target, btn.action) = (self, #selector(closeTab))
              btn.hoverChanged = { [weak self] inside in
                self?.isCloseHovered = inside
                self?.updateHover()
              }
            }
          }
          btn.isHidden = false
          btn.show(title: tab.displayTitle, id: tabID, hoverColor: hoverColor)
        } else {
          close?.setHovered(false)
          close?.isHidden = true
        }
        syncAccessible()
      }
      if close?.isHidden != false { isCloseHovered = false }
      if requestLayout { needsLayout = true }
    }
    private func updateHover() {
      if isHovered && !isCloseHovered && !stripDragging && !didDrag, let preview {
        if let hover {
          if hover.details != preview {
            hover.details = preview
            hover.updateCard()
          }
        } else { ensure(&hover) { TabHoverAnchor(frame: bounds) }.details = preview }
      } else if let hover {
        hover.dismiss()
        detachView(&self.hover)
      }
    }
    func currentMenu() -> NSMenu? {
      setHovered(false)
      return strip?.menu(for: tabID)
    }
    override func menu(for event: NSEvent) -> NSMenu? { currentMenu() }
    override func accessibilityPerformShowMenu() -> Bool {
      currentMenu()?.popUp(positioning: nil, at: CGPoint(x: bounds.midX, y: bounds.minY), in: self) ?? false
    }
    override func accessibilityPerformPress() -> Bool {
      selectTab()
      return true
    }
    @objc private func selectTab() { strip?.actions?.select(tabID) }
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
      let pos = strip.globalLocation(event)
      guard didDrag || hypot(pos.x - start.x, pos.y - start.y) >= 5 else { return }
      didDrag = true
      updateHover()
      strip.drag(tabID, from: start, to: pos, ended: false)
    }
    override func mouseUp(with event: NSEvent) {
      guard let start, let strip else { return }
      self.start = nil
      if didDrag {
        didDrag = false
        strip.drag(tabID, from: start, to: strip.globalLocation(event), ended: true)
      } else if bounds.contains(convert(event.locationInWindow, from: nil)) { selectTab() }
    }
  }
  private final class MacTabCloseButton: NSButton {
    var hoverChanged: ((Bool) -> Void)?
    private var (hovered, hoverColor, tracker): (Bool, NSColor, NativeHoverTracker?) = (false, .clear, nil)
    init() {
      super.init(frame: .zero)
      (title, isBordered, imagePosition, contentTintColor, image) = ("", false, .imageOnly, .secondaryLabelColor, .sym("xmark", 10, .bold))
      setToolTip(TabItemState.closeHelp)
      setAccessibilityHelp(TabItemState.closeHelp)
      tracker = onHover { [weak self] inside in self?.setHovered(inside) }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func show(title: String, id: String, hoverColor: NSColor) {
      tabCloseA11y(id: id, title: title)
      if self.hoverColor != hoverColor {
        self.hoverColor = hoverColor
        if hovered { needsDisplay = true }
      }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard let hit = super.hitTest(point) else { return nil }
      let loc = convert(point, from: unsafe superview)
      return hypot(loc.x - bounds.midX, loc.y - bounds.midY) <= bounds.width / 2 ? hit : nil
    }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }
    override func draw(_ dirtyRect: NSRect) {
      if hovered {
        hoverColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
      }
      super.draw(dirtyRect)
    }
    func setHovered(_ val: Bool) {
      guard val != hovered else { return }
      (hovered, needsDisplay) = (val, true)
      hoverChanged?(val)
    }
  }
  final class MacTabScrollViewport: NativeLayoutView {
    private let (doc, fade) = (MacTabStripGroupView(), TabOverflowFadeMask())
    private let scroll: NSScrollView?
    private var (activeID, reveal, firstLayout, snapReveal, reduceMotion): (String?, Bool, Bool, Bool, Bool) = (nil, true, true, false, false)
    init(pinned: Bool) {
      scroll = pinned ? nil : NSScrollView()
      super.init(frame: .zero)
      (clipsToBounds, doc.viewport) = (false, self)
      if let scroll {
        let clip = scroll.contentView
        (clip.drawsBackground, clip.postsBoundsChangedNotifications) = (false, true)
        NotificationCenter.default.addObserver(self, selector: #selector(updateFade), name: NSView.boundsDidChangeNotification, object: clip)
        (scroll.drawsBackground, scroll.borderType, scroll.wantsLayer, scroll.hasHorizontalScroller, scroll.hasVerticalScroller, scroll.verticalScrollElasticity, scroll.documentView) = (false, .noBorder, true, false, false, .none, doc)
        addSubview(scroll)
      } else { addSubview(doc) }
    }
    func update(_ group: TabStripGroup, env: TabCtx) {
      let sel = group.tabs.first { $0.id == group.section.activeID }?.id
      if sel != activeID { reveal = true }
      (activeID, reduceMotion) = (sel, env.accessibilityReduceMotion)
      let result = doc.update(group, env: env)
      if result.replacedAll { (reveal, snapReveal) = (true, true) }
      if result.reposition || reveal { requestLayout() }
    }
    override func arrange(in rect: CGRect) {
      if let scroll, scroll.frame != rect {
        if let active = doc.buttons.first(where: { $0.tabID == activeID }), scroll.contentView.bounds.intersects(active.frame) { reveal = true }
        scroll.place(in: rect)
      }
      let wid = scroll?.contentSize.width ?? rect.width
      guard wid > 0 else { return }
      doc.place(x: 0, y: 0, width: doc.measure(viewportWidth: wid), height: rect.height)
      doc.positionButtons()
      if let scroll, reveal {
        let clip = scroll.contentView
        let snap = firstLayout || snapReveal
        let dst = Self.revealOrigin(current: snap ? (doc.isLayoutRightToLeft ? doc.bounds.maxX - wid : 0) : clip.bounds.minX, viewport: wid, content: doc.bounds.width, button: doc.buttons.first { $0.tabID == activeID }?.frame)
        let pos = NSPoint(x: dst, y: clip.bounds.minY)
        if !snap, !reduceMotion, unsafe window?.isVisible == true, clip.bounds.origin != pos {
          NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            clip.animator().setBoundsOrigin(pos)
          }
        } else { clip.scroll(to: pos) }
      }
      (firstLayout, reveal, snapReveal) = (false, false, false)
      updateFade()
    }
    static func revealOrigin(current: CGFloat, viewport: CGFloat, content: CGFloat, button: NSRect?) -> CGFloat {
      let top = max(0, content - viewport)
      guard let button else { return min(max(0, current), top) }
      return min(max(0, min(button.minX, max(current, button.maxX - viewport))), top)
    }
    @objc private func updateFade() { if let scroll { fade.update(scroll) } }
  }
  final class MacTabStripControlsView: NSView {
    private let overview = TabOverviewMenu.makeButton()
    private lazy var newTab = Button()
    private lazy var splitMenu = MacDeferredMenuButton(frame: .zero, pullsDown: true).tabWith { btn in
      (btn.isBordered, btn.imagePosition, btn.contentTintColor, btn.symbolConfiguration) = (false, .imageOnly, .labelColor, .init(pointSize: WorkspaceToolbarIcon.points, weight: .medium))
      (btn.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      btn.addItem(withTitle: "")
      btn.item(at: 0)?.image = .sym("rectangle.split.2x1")
      btn.synchronizeTitleAndSelectedItem()
      btn.menu?.autoenablesItems = false
      btn.alwaysRefreshes = true
      btn.identify("tab-split-menu")
    }
    private lazy var launchers = MacDeferredMenuButton(frame: .zero, pullsDown: true).tabWith { btn in
      (btn.isBordered, btn.imagePosition, btn.contentTintColor, btn.symbolConfiguration) = (false, .imageOnly, .labelColor, .init(pointSize: WorkspaceToolbarIcon.points, weight: .medium))
      (btn.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      btn.addItem(withTitle: "")
      btn.item(at: 0)?.image = .sym("plus")
      btn.synchronizeTitleAndSelectedItem()
      btn.menu?.autoenablesItems = false
      btn.identify("tab-new")
    }
    private lazy var warning = NativeIcon(symbol: "exclamationmark.triangle").tabWith { $0.configureAccessibility(id: "tab-issue", isElement: true) }
    private var (items, width, rtl, hoverColor, hoverFrame): ([NSView], CGFloat, Bool, NSColor, CGRect) = ([], 0, false, .clear, .zero)
    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(false)
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited], owner: self))
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { .init(width: width, height: WorkspaceToolbarIcon.side) }
    func show(_ model: TabStripControls, in env: TabCtx, open: @escaping @MainActor () -> Void, arrange: (@MainActor () -> Void)?) {
      let loc = env.locale
      TabOverviewMenu.configure(overview, state: model.state, actions: model.actions, showAll: open, locale: loc)
      var next: [NSView] = []
      if let entries = model.actions.newTabEntries(store: env.settingsDefaults, locale: loc) {
        (launchers.entries, launchers.toolTip) = (entries, loc.loc("Open a side chat, terminal or browser in a new tab"))
        launchers.identify("tab-new", label: loc.loc("New tab"))
        next.append(launchers)
      } else {
        newTab.show("plus", loc.loc("New tab"), loc.loc("New tab (Command-T)"), "tab-new", model.actions.newTab)
        next.append(newTab)
      }
      next.append(overview)
      if model.hasSplitMenu(arrange: arrange) {
        let enabled = env.isEnabled
        splitMenu.entries = { model.splitMenuEntries(arrange: arrange, locale: loc, isEnabled: enabled) }
        splitMenu.toolTip = loc.loc("Split and pane layout")
        splitMenu.identify("tab-split-menu", label: loc.loc("Split and Layout"))
        next.append(splitMenu)
      }
      if let issue = model.state.issue {
        (warning.toolTip, warning.contentTintColor) = (issue, env.tint(Theme.warning))
        warning.setAccessibilityLabel(issue)
        next.append(warning)
      }
      if env.isRightToLeft != rtl { (rtl, needsLayout) = (env.isRightToLeft, true) }
      hoverColor = env.tint(.hover)
      guard !items.elementsEqual(next, by: ===) else { return }
      for item in items where !next.contains(where: { $0 === item }) { item.removeFromSuperview() }
      for view in next where unsafe view.superview !== self { addSubview(view) }
      items = next
      setAccessibilityChildren(next)
      width = next.reduce(0) { $0 + ($1 === warning ? 16 : WorkspaceToolbarIcon.side) } + CGFloat(next.count - 1) * WorkspaceToolbarIcon.gap
      invalidateIntrinsicContentSize()
      needsLayout = true
      if hoverFrame != .zero { (hoverFrame, needsDisplay) = (.zero, true) }
    }
    override func layout() {
      super.layout()
      var lead: CGFloat = 0
      for item in items {
        let wid: CGFloat = item === warning ? 16 : WorkspaceToolbarIcon.side
        item.frame = item.frame(forAlignmentRect: bounds.horizontalSlot(lead, wid, WorkspaceToolbarIcon.side, rtl: rtl))
        lead += wid + WorkspaceToolbarIcon.gap
      }
    }
    override func mouseMoved(with event: NSEvent) { hover(at: event) }
    override func mouseEntered(with event: NSEvent) { hover(at: event) }
    override func mouseExited(with event: NSEvent) { if hoverFrame != .zero { (hoverFrame, needsDisplay) = (.zero, true) } }
    private func hover(at event: NSEvent) {
      let pos = convert(event.locationInWindow, from: nil)
      let hit = items.first { $0 !== overview && $0 is NSButton && $0.alignmentRect(forFrame: $0.frame).contains(pos) }
      let box = hit.map { $0.alignmentRect(forFrame: $0.frame) } ?? .zero
      if box != hoverFrame { (hoverFrame, needsDisplay) = (box, true) }
    }
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard !hoverFrame.isEmpty else { return }
      hoverColor.setFill()
      NSBezierPath(roundedRect: hoverFrame, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small).fill()
    }
    private final class Button: MacPressButton {
      private var (run, symbol): ((() -> Void)?, String?) = (nil, nil)
      override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
      override init(frame: NSRect) {
        super.init(frame: frame)
        (cell, isBordered, imagePosition, target, action) = (AccessibleCell(textCell: ""), false, .imageOnly, self, #selector(activate))
        WorkspaceToolbarIcon.style(self)
      }
      @available(*, unavailable) required init?(coder: NSCoder) { nil }
      func show(_ sym: String, _ lbl: String, _ help: String, _ id: String, _ run: @escaping () -> Void) {
        (self.run, toolTip) = (run, help)
        if symbol != sym { (symbol, image) = (sym, .sym(sym)) }
        identify(id, label: lbl)
      }
      @objc private func activate() { run?() }
    }
  }
  final class TabHoverCardView: NativeLayoutView {
    private let (material, icon, labels) = (NativeBlurSurface(style: .popover, cornerRadius: 8), NativeIcon(), MacTabHoverLabels())
    private var symbol: String?
    override var acceptsFirstResponder: Bool { false }
    init(details: TabHoverDetails) {
      super.init(frame: .zero)
      hitTestBehavior = .ignoreAll
      material.effectView.layer?.borderWidth = 1
      addSubviews([material, icon, labels])
      setAccessibilityChildren([])
      applyBorder()
      show(details)
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyBorder()
      labels.needsDisplay = true
    }
    private func applyBorder() { effectiveAppearance.performAsCurrentDrawingAppearance { material.effectView.layer?.borderColor = NSColor.separatorColor.cgColor } }
    func show(_ info: TabHoverDetails) {
      if symbol != info.symbol { (symbol, icon.image) = (info.symbol, .sym(info.symbol)) }
      labels.show([info.title, info.context] + info.details)
    }
    func fit(in availableWidth: CGFloat) {
      let (ins, wid, rtl) = (CGFloat(14), max(0, min(284, availableWidth)), isLayoutRightToLeft)
      let textW = max(0, wid - 2 * ins)
      let symW = min(16, textW)
      let size = labels.measure(width: textW, symbolWidth: symW, rtl: rtl)
      labels.place(x: ins, y: ins, width: size.width, height: size.height)
      icon.place(x: rtl ? wid - ins - symW : ins, y: ins, width: symW, height: symW)
      let cardS = CGSize(width: wid, height: size.height + 2 * ins)
      if frame.size != cardS { setFrameSize(cardS) }
      material.place(in: bounds.insetBy(dx: 4, dy: 4))
    }
    override func arrange(in rect: CGRect) {}
  }
  private final class MacTabHoverLabels: NSView {
    private var (texts, rendered) = ([String](), [(value: NSAttributedString, frame: CGRect)]())
    private let styles: [NSFont.TextStyle] = [.headline, .subheadline, .caption1]
    nonisolated override var isFlipped: Bool { true }
    @objc var drawnText: String { texts.joined(separator: "\n") }
    func show(_ list: [String]) { if texts != list { (texts, needsDisplay) = (list, true) } }
    func measure(width: CGFloat, symbolWidth: CGFloat, rtl: Bool) -> CGSize {
      let style = NSMutableParagraphStyle()
      style.alignment = rtl ? .right : .left
      let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
      var top: CGFloat = 0
      rendered = texts.enumerated().map { idx, str in
        let font = NSFont.preferredFont(forTextStyle: styles[min(idx, styles.count - 1)])
        let val = NSAttributedString(string: str, attributes: [.font: font, .foregroundColor: idx < 2 ? NSColor.labelColor : .secondaryLabelColor, .paragraphStyle: style])
        let lead = idx == 0 ? min(width, symbolWidth + 6) : 0
        let avail = width - lead
        let hgt = max(idx == 0 ? symbolWidth : 0, ceil(val.boundingRect(with: CGSize(width: avail, height: .greatestFiniteMagnitude), options: opts).height))
        let box = CGRect(x: rtl ? 0 : lead, y: top, width: avail, height: hgt)
        top += hgt + 4
        return (val, box)
      }
      needsDisplay = true
      return CGSize(width: width, height: max(0, top - 4))
    }
    override func draw(_ dirtyRect: NSRect) {
      let opts: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
      for line in rendered where line.frame.intersects(dirtyRect) { line.value.draw(with: line.frame, options: opts) }
    }
  }
  final class TitlebarMenuClickView: MacWindowEventMonitorView {
    var menuAtPoint: ((NSPoint) -> (@MainActor () -> NSMenu)?)?
    var present: @MainActor (NSMenu, NSPoint, NSView) -> Void = { $0.popUp(positioning: nil, at: $1, in: $2) }
    override var eventMask: NSEvent.EventTypeMask { [.leftMouseDown, .rightMouseDown] }
    override func handleMonitorEvent(_ event: NSEvent) -> NSEvent? {
      // coverage:off the monitor sees only real clicks; the tab menu flow
      takes(event) ? nil : event  // coverage:on
    }
    func takes(_ event: NSEvent) -> Bool {
      guard let win = unsafe window, event.window === win, !isHiddenOrHasHiddenAncestor else { return false }
      let pos = convert(event.locationInWindow, from: nil)
      let isMenu = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
      guard visibleRect.contains(pos), isMenu, let make = menuAtPoint?(pos) else { return false }
      Task { @MainActor [weak self] in if let self { present(make(), pos, self) } }
      return true
    }
  }
#endif
