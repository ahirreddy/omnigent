#if os(macOS)
  import AppKit
  import SwiftUI

  final class MacPinnedTabButton: NSButton {
    let tabID: String
    private weak var strip: MacPinnedTabStripView?
    private let icon = MacTabFaceIcon()
    private let badge = NSTextField(labelWithString: "")
    private var hover: TabHoverCard.Anchor?
    private var titlebarMenu: TitlebarMenuClickView?
    private var preview: TabHoverDetails?
    private var base = NSColor.clear
    private var border = NSColor.clear
    private var highlight = NSColor.clear
    private var isHovered = false
    private var stripDragging = false
    private var start: CGPoint?
    private var didDrag = false

    init(id: String, strip: MacPinnedTabStripView) {
      tabID = id
      self.strip = strip
      super.init(frame: .zero)
      isBordered = false
      isTransparent = true
      wantsLayer = true
      target = self
      action = #selector(selectTab)
      badge.alignment = .center
      badge.font = .monospacedDigitSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold)
      badge.wantsLayer = true
      badge.layer?.cornerRadius = 3
      badge.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      for child in [icon, badge] {
        addSubview(child)
        child.setAccessibilityElement(false)
      }
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
          owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
      super.hitTest(point) == nil ? nil : self
    }

    func show(_ tab: TabItemState, strip: MacPinnedTabStrip, environment: EnvironmentValues) {
      let active = tab.id == strip.activeID
      let selected = active && strip.isFocused
      let shown = !selected && (active || tab.paneNumber != nil)
      let status = selected ? environment.tabStatusDetails?.detail(of: tab.id) : nil
      icon.show(tab, selected: selected, environment: environment)
      badge.isHidden = tab.paneNumber == nil
      badge.stringValue = tab.paneNumber.map(String.init) ?? ""
      setAccessibilityLabel(TabItemView.accessibilityLabel(tab))
      setAccessibilityValue(TabItemView.accessibilityValue(tab, isVisibleInOtherPane: shown))
      setAccessibilitySelected(selected)
      setAccessibilityHelp(TabItemView.help(tab, liveStatus: status))
      setAccessibilityIdentifier("tab-\(tab.kind.rawValue)-\(tabID)")
      base = NSColor(
        ThemeColor.surface.opacity(selected ? 1 : (shown ? 0.5 : 0)).resolve(in: environment))
      border = NSColor(
        ThemeColor.border.opacity(selected ? 1 : (shown ? 0.6 : 0)).resolve(in: environment))
      highlight = NSColor(ThemeColor.hover.resolve(in: environment))
      preview = TabHoverDetails(
        tab, liveStatus: status, hasSplit: strip.isSplit || strip.numberedPanes.count > 1)
      stripDragging = strip.drag != nil
      updateHover()
      if strip.isInTitlebar && titlebarMenu == nil {
        let monitor = TitlebarMenuClickView()
        monitor.makeMenu = { [weak self] in self?.currentMenu() ?? NSMenu() }
        addSubview(monitor)
        titlebarMenu = monitor
      } else if !strip.isInTitlebar, let titlebarMenu {
        titlebarMenu.stop()
        titlebarMenu.removeFromSuperview()
        self.titlebarMenu = nil
      }
      needsDisplay = true
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let size = Theme.Control.icon
      let badgeWidth = badge.isHidden ? 0 : max(14, badge.intrinsicContentSize.width + 3)
      let gap = badge.isHidden ? 0 : Theme.Spacing.small - 2
      let left = (bounds.width - size - gap - badgeWidth) / 2
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      icon.frame = NSRect(
        x: rtl ? left : left + badgeWidth + gap, y: (bounds.height - size) / 2,
        width: size, height: size)
      badge.frame = NSRect(
        x: rtl ? left + size + gap : left, y: (bounds.height - 15) / 2, width: badgeWidth,
        height: 15)
      hover?.frame = bounds
      titlebarMenu?.frame = bounds
    }

    override func draw(_ dirtyRect: NSRect) {
      let shape = NSBezierPath(
        roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25),
        xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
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
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        .fill()
    }

    override func mouseEntered(with event: NSEvent) { setHovered(true) }
    override func mouseExited(with event: NSEvent) { setHovered(false) }

    private func setHovered(_ value: Bool) {
      isHovered = value
      updateHover()
      needsDisplay = true
    }

    private func updateHover() {
      if isHovered && !stripDragging && !didDrag, let preview {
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

    private func currentMenu() -> NSMenu? {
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
