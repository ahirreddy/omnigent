#if os(macOS)
  import AppKit
  import SwiftUI

  /// The selected approval owns Command-Return. Its sibling controls only send their own actions.
  struct MacDecisionActionButton: NSViewRepresentable {
    let title: String
    let enabled: Bool
    let shortcut: Bool
    let identifier: String
    let large: Bool
    let prominent: Bool
    var borderless = false
    var hint: String?
    let action: () -> Void

    func makeNSView(context: Context) -> MacDecisionButton {
      let button = MacDecisionButton(frame: .zero)
      return button
    }

    func updateNSView(_ button: MacDecisionButton, context: Context) {
      button.secondary = borderless
      button.onPress = { _ in action() }
      let size: NSControl.ControlSize = large ? .large : .regular
      let label = shortcut ? "\(title)  \u{2318}\u{21A9}" : title
      let key = shortcut ? "\r" : ""
      if button.controlSize != size { button.controlSize = size }
      button.identify(identifier, title: label)
      if button.keyEquivalent != key {
        button.keyEquivalent = key
        button.keyEquivalentModifierMask = .command
      }
      let tint = prominent ? NSColor(Theme.accent.resolve(in: context.environment)) : nil
      button.applyTint(tint, enabled: enabled && context.environment.isEnabled)
      if button.accessibilityHelp() != hint { button.setAccessibilityHelp(hint) }
      let help = shortcut ? "\(title) (Command-Return)" : title
      if button.toolTip != help { button.toolTip = help }
      if button.accessibilityLabel() != title { button.setAccessibilityLabel(title) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MacDecisionButton, context: Context)
      -> CGSize?
    {
      let size = nsView.intrinsicContentSize
      return CGSize(
        width: borderless ? size.width + 8 : max(80, size.width + 24),
        height: max(large ? 32 : 24, size.height + 6))
    }
  }

  final class MacDecisionButton: NSButton {
    var onPress: ((MacDecisionButton) -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      setButtonType(.momentaryPushIn)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      isBordered = false
      bezelStyle = .regularSquare
      focusRingType = .exterior
      target = self
      action = #selector(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var secondary = false
    private var accent: NSColor?
    private var trackingPress = false

    func identify(_ identifier: String?, title nextTitle: String) {
      guard accessibilityIdentifier() != identifier || title != nextTitle else { return }
      trackingPress = false
      highlight(false)
      title = nextTitle
      setAccessibilityIdentifier(identifier)
    }

    override func mouseDown(with event: NSEvent) {
      guard isEnabled else { return }
      trackingPress = true
      highlight(true)
    }

    override func mouseDragged(with event: NSEvent) {
      guard trackingPress else { return }
      highlight(bounds.contains(convert(event.locationInWindow, from: nil)))
    }

    override func mouseUp(with event: NSEvent) {
      guard trackingPress else { return }
      trackingPress = false
      highlight(false)
      if bounds.contains(convert(event.locationInWindow, from: nil)) { press() }
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      trackingPress = false
      highlight(false)
    }

    override func accessibilityPerformPress() -> Bool {
      guard isEnabled else { return false }
      press()
      return true
    }

    func applyTint(_ tint: NSColor?, enabled: Bool) {
      guard tint != accent || isEnabled != enabled else { return }
      accent = tint
      isEnabled = enabled
      if !enabled {
        trackingPress = false
        highlight(false)
      }
      needsDisplay = true
      contentTintColor = tint == nil ? .labelColor : .white
    }

    override func draw(_ dirtyRect: NSRect) {
      if !secondary || isHighlighted {
        let fill = accent ?? NSColor.controlBackgroundColor
        fill.withAlphaComponent(isEnabled ? (isHighlighted ? 0.65 : 1) : 0.25).setFill()
        let outline = NSBezierPath(
          roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        outline.fill()
        if accent == nil, !secondary {
          NSColor.separatorColor.setStroke()
          outline.stroke()
        }
      }
      super.draw(dirtyRect)
    }

    @objc var drawnText: String { title }

    @objc private func press() {
      guard isEnabled else { return }
      onPress?(self)
    }
  }
#endif
