#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacInspectorTabBar: NSViewRepresentable {
    let tabs: [InspectorTab]
    let selection: InspectorTab?
    let label: (InspectorTab) -> String
    let select: (InspectorTab) -> Void

    func makeNSView(context: Context) -> MacInspectorTabControl {
      let control = MacInspectorTabControl()
      updateNSView(control, context: context)
      return control
    }

    func updateNSView(_ control: MacInspectorTabControl, context: Context) {
      control.update(
        tabs: tabs, selected: selection, label: label, select: select,
        environment: context.environment)
    }

    func sizeThatFits(
      _ proposal: ProposedViewSize, nsView: MacInspectorTabControl, context: Context
    ) -> CGSize? {
      let size = nsView.intrinsicContentSize
      return CGSize(width: min(proposal.width ?? size.width, size.width), height: size.height)
    }
  }

  final class MacInspectorTabControl: NSView {
    private struct Palette: Equatable {
      let background: Color
      let surface: Color
      let primary: Color
      let secondary: Color

      init(_ environment: EnvironmentValues) {
        background = ThemeColor.hover.resolve(in: environment)
        surface = ThemeColor.surface.resolve(in: environment)
        primary = ThemeColor.primary.resolve(in: environment)
        secondary = ThemeColor.mutedText.resolve(in: environment)
      }
    }

    private static let font = NSFont.preferredFont(forTextStyle: .callout)
    private static let selectedFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
    private static let widths = Dictionary(
      uniqueKeysWithValues: InspectorTab.allCases.map {
        (
          $0,
          ceil($0.shortTitle.size(withAttributes: [.font: selectedFont]).width) + 2
            * Theme.Spacing.small
        )
      })

    private var tabs: [InspectorTab] = []
    private var buttons: [InspectorTab: MacInspectorTabButton] = [:]
    private var selection: InspectorTab?
    private var select: ((InspectorTab) -> Void)?
    private var palette: Palette?
    private var idealWidth: CGFloat = 0
    private var rightToLeft = false
    private var showsTitles = true

    override init(frame: NSRect) {
      super.init(frame: frame)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel("Right panel tab")
      setAccessibilityHelp("Switches the right panel")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
      NSSize(
        width: idealWidth,
        height: Theme.Control.target - Theme.Spacing.extraSmall + 2 * Theme.Spacing.tiny)
    }

    func update(
      tabs next: [InspectorTab], selected: InspectorTab?, label: (InspectorTab) -> String,
      select: @escaping (InspectorTab) -> Void, environment: EnvironmentValues
    ) {
      self.select = select
      let colors = Palette(environment)
      let styleChanged = palette != colors
      let newDirection = environment.layoutDirection == .rightToLeft
      let changedTabs = tabs != next
      let previous = selection
      selection = selected
      palette = colors
      let restoreFocus = changedTabs && replaceTabs(next)
      for tab in tabs {
        guard let button = buttons[tab] else { continue }
        let title = label(tab)
        if button.toolTip != title {
          button.toolTip = title
          button.setAccessibilityLabel(title)
        }
        if changedTabs || styleChanged || (previous == tab) != (selected == tab) {
          let active = selected == tab
          let color = NSColor(active ? colors.primary : colors.secondary)
          button.updateFace(font: active ? Self.selectedFont : Self.font, color: color)
          button.setAccessibilitySelected(active)
        }
      }
      if restoreFocus, let tab = selected ?? tabs.first, let replacement = buttons[tab] {
        _ = unsafe window?.makeFirstResponder(replacement)
      }
      if changedTabs || rightToLeft != newDirection {
        rightToLeft = newDirection
        needsLayout = true
      }
      if changedTabs || previous != selected || styleChanged { needsDisplay = true }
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
      idealWidth = tabs.reduce(Theme.Spacing.tiny * CGFloat(tabs.count + 1)) {
        $0 + (Self.widths[$1] ?? 0)
      }
      invalidateIntrinsicContentSize()
      for tab in next where buttons[tab] == nil { _ = makeButton(for: tab) }
      setAccessibilityChildren(next.compactMap { buttons[$0] })
      return restoreFocus
    }

    private func makeButton(for tab: InspectorTab) -> NSButton {
      let button = MacInspectorTabButton(
        title: tab.shortTitle, target: self, action: #selector(activate(_:)))
      button.isBordered = false
      if !showsTitles { button.showSymbol(tab.systemImage) }
      button.imagePosition = showsTitles ? .noImage : .imageOnly
      button.setAccessibilityElement(true)
      button.setAccessibilityRole(.button)
      button.setAccessibilityChildren([])
      button.setAccessibilityIdentifier("inspector-tab-\(tab.rawValue)")
      buttons[tab] = button
      addSubview(button)
      return button
    }

    @objc private func activate(_ sender: NSButton) {
      if let tab = tabs.first(where: { buttons[$0] === sender }) { select?(tab) }
    }

    override func layout() {
      super.layout()
      let spacing = Theme.Spacing.tiny
      let titles = bounds.width >= idealWidth
      let available = max(0, bounds.width - spacing * CGFloat(tabs.count + 1))
      var start = spacing
      for (index, tab) in tabs.enumerated() {
        guard let button = buttons[tab] else { continue }
        if titles != showsTitles {
          if !titles { button.showSymbol(tab.systemImage) }
          button.imagePosition = titles ? .noImage : .imageOnly
        }
        let end =
          titles
          ? start + (Self.widths[tab] ?? 0)
          : spacing * CGFloat(index + 1)
            + floor(available * CGFloat(index + 1) / CGFloat(tabs.count))
        button.frame = NSRect(
          x: rightToLeft ? bounds.width - end : start, y: spacing,
          width: max(0, end - start), height: max(0, bounds.height - 2 * spacing))
        start = end + spacing
      }
      showsTitles = titles
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let palette else { return }
      NSColor(palette.background).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: Theme.Radius.small, yRadius: Theme.Radius.small)
        .fill()
      if let selection, let button = buttons[selection] {
        let radius = Theme.Radius.small - 2
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
        shadow.shadowBlurRadius = 1
        shadow.shadowOffset = CGSize(width: 0, height: -0.5)
        shadow.set()
        NSColor(palette.surface).setFill()
        NSBezierPath(roundedRect: button.frame, xRadius: radius, yRadius: radius).fill()
        NSGraphicsContext.restoreGraphicsState()
      }
    }
  }

  /// Draw wide labels without constructing AppKit’s image and title subviews for every tab.
  private final class MacInspectorTabButton: NSButton {
    private var face: NSAttributedString?
    private var textSize = NSSize.zero

    func updateFace(font: NSFont, color: NSColor) {
      let label = NSAttributedString(
        string: title, attributes: [.font: font, .foregroundColor: color])
      face = label
      textSize = label.size()
      contentTintColor = color
      needsDisplay = true
    }

    func showSymbol(_ name: String) {
      if image == nil { image = NSImage(systemSymbolName: name, accessibilityDescription: nil) }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard imagePosition == .noImage, let face else {
        super.draw(dirtyRect)
        return
      }
      if isHighlighted {
        NSColor.labelColor.withAlphaComponent(0.08).setFill()
        drawFocusRingMask()
      }
      face.draw(
        at: NSPoint(
          x: (bounds.width - textSize.width) * 0.5, y: (bounds.height - textSize.height) * 0.5))
    }

    override func accessibilityPerformPress() -> Bool {
      guard isEnabled else { return false }
      return sendAction(action, to: target)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
      NSBezierPath(
        roundedRect: bounds, xRadius: Theme.Radius.small - 2, yRadius: Theme.Radius.small - 2
      ).fill()
    }
  }
#endif
