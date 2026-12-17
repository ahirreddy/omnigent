#if os(macOS)
  import AppKit
  import OmnigentPlatform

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
