#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacInspectorTabControl: NSView {
    private static let side = MacWorkspaceInspectorHeader.controlSize
    private static let compactSide: CGFloat = 22
    private var tabs: [InspectorTab] = []
    private var buttons: [InspectorTab: MacInspectorTabButton] = [:]
    private var selection: InspectorTab?
    private var select: ((InspectorTab) -> Void)?
    private var rightToLeft = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Right panel tab")
      setAccessibilityHelp("Switches the right panel")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var preferredWidth: CGFloat {
      max(
        0, CGFloat(tabs.count) * (Self.side + Theme.Spacing.extraSmall) - Theme.Spacing.extraSmall)
    }

    private func capacity(_ width: CGFloat) -> Int {
      let gap = Theme.Spacing.tiny
      return min(tabs.count, Int((max(0, width) + gap) / (Self.compactSide + gap)))
    }

    func width(fitting available: CGFloat) -> CGFloat {
      if available >= preferredWidth { return preferredWidth }
      let gap = Theme.Spacing.tiny
      return max(0, CGFloat(capacity(available)) * (Self.compactSide + gap) - gap)
    }

    func update(
      tabs next: [InspectorTab], selected: InspectorTab?, label: (InspectorTab) -> String,
      select: @escaping (InspectorTab) -> Void, environment: NativeViewContext
    ) {
      self.select = select
      let changedTabs = tabs != next
      let restoreFocus = changedTabs && replaceTabs(next)
      if changedTabs || selection != selected || rightToLeft != environment.isRightToLeft {
        rightToLeft = environment.isRightToLeft
        selection = selected
        needsLayout = true
      }
      let primary = ThemeColor.primary.resolve(in: environment)
      let secondary = ThemeColor.mutedText.resolve(in: environment)
      let fill = primary.applyingOpacity(
        environment.colorSchemeContrast == .increased ? 0.22 : 0.11)
      for tab in tabs {
        guard let button = buttons[tab] else { continue }
        let title = label(tab)
        if button.toolTip != title {
          button.toolTip = title
          button.setAccessibilityLabel(title)
        }
        button.show(selected: selected == tab, primary: primary, secondary: secondary, fill: fill)
      }
      if restoreFocus, let tab = selected ?? tabs.first, let replacement = buttons[tab] {
        _ = unsafe window?.makeFirstResponder(replacement)
      }
    }

    private func replaceTabs(_ next: [InspectorTab]) -> Bool {
      var restoreFocus = false
      let focused = unsafe window?.firstResponder
      for old in tabs where !next.contains(old) {
        if let button = buttons.removeValue(forKey: old) {
          if focused === button { restoreFocus = true }
          button.removeFromSuperview()
        }
      }
      tabs = next
      for tab in next where buttons[tab] == nil {
        let button = MacInspectorTabButton(frame: .zero)
        button.target = self
        button.action = #selector(activate(_:))
        button.isBordered = false
        button.title = tab.shortTitle
        button.image = NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .regular)
        button.setAccessibilityElement(true)
        button.setAccessibilityRole(.button)
        button.setAccessibilityChildren([])
        button.setAccessibilityIdentifier("inspector-tab-\(tab.rawValue)")
        buttons[tab] = button
        addSubview(button)
      }
      return restoreFocus
    }

    @objc private func activate(_ sender: NSButton) {
      if let tab = tabs.first(where: { buttons[$0] === sender }) { select?(tab) }
    }

    override func layout() {
      super.layout()
      let compact = bounds.width < preferredWidth
      let side = compact ? Self.compactSide : Self.side
      let gap = compact ? Theme.Spacing.tiny : Theme.Spacing.extraSmall
      // Keep the active panel in the last slot when the others move into Select panel.
      var visible = Array(tabs.prefix(capacity(bounds.width)))
      if let selection, !visible.isEmpty, !visible.contains(selection) {
        visible[visible.count - 1] = selection
      }
      let focused = unsafe window?.firstResponder
      for (tab, button) in buttons {
        guard let index = visible.firstIndex(of: tab) else {
          if focused === button, let selection, let replacement = buttons[selection] {
            replacement.isHidden = false
            _ = unsafe window?.makeFirstResponder(replacement)
          }
          button.isHidden = true
          continue
        }
        button.isHidden = false
        let leading = CGFloat(index) * (side + gap)
        button.place(
          in: NSRect(
            x: rightToLeft ? bounds.width - side - leading : leading,
            y: (bounds.height - side) / 2, width: side, height: side))
      }
      setAccessibilityChildren(visible.compactMap { buttons[$0] })
    }
  }

  private final class MacInspectorTabButton: MacPressButton {
    private var primary = NSColor.labelColor
    private var secondary = NSColor.secondaryLabelColor
    private var fill = NSColor.clear
    private var selected = false
    private var hovered = false

    override init(frame: NSRect) {
      super.init(frame: frame)
      addTrackingArea(
        NSTrackingArea(
          rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
          owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(selected: Bool, primary: NSColor, secondary: NSColor, fill: NSColor) {
      guard
        self.selected != selected || self.primary != primary || self.secondary != secondary
          || self.fill != fill
      else { return }
      self.selected = selected
      self.primary = primary
      self.secondary = secondary
      self.fill = fill
      setAccessibilitySelected(selected)
      updateFace()
    }

    override func mouseEntered(with event: NSEvent) {
      hovered = true
      updateFace()
    }

    override func mouseExited(with event: NSEvent) {
      hovered = false
      updateFace()
    }

    private func updateFace() {
      contentTintColor = selected || hovered ? primary : secondary
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      if selected || hovered {
        (selected ? fill : fill.applyingOpacity(0.55)).setFill()
        drawFocusRingMask()
      }
      super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
  }
#endif
