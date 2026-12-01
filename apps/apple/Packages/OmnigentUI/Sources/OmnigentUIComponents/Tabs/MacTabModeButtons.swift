#if os(macOS)
  import AppKit
  import QuartzCore
  import SwiftUI

  final class MacTabModeButtons: NSView {
    private let chat = NSButton()
    private let terminal = NSButton()
    private let pill = CALayer()
    private var selected: SessionViewMode?
    private var accent = NSColor.clear
    private var background = NSColor.clear
    private let choose: (SessionViewMode) -> Void

    init(choose: @escaping (SessionViewMode) -> Void) {
      self.choose = choose
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = TabViewModeSwitch.radius + 1
      layer?.cornerCurve = .continuous
      pill.cornerCurve = .continuous
      pill.cornerRadius = TabViewModeSwitch.radius
      pill.borderWidth = 1
      layer?.addSublayer(pill)
      configure(chat, side: .chat)
      configure(terminal, side: .terminal)
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel(TabViewModeSwitch.label)
      setAccessibilityIdentifier(TabViewModeSwitch.groupIdentifier)
      setAccessibilityChildren([chat, terminal])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure(_ button: NSButton, side: SessionViewMode) {
      button.title = ""
      button.isBordered = false
      button.wantsLayer = true
      button.imagePosition = .imageOnly
      button.target = self
      button.action = #selector(chooseSide(_:))
      button.toolTip = TabViewModeSwitch.help(side)
      button.setAccessibilityHelp(button.toolTip)
      button.setAccessibilityLabel(side.title)
      button.setAccessibilityIdentifier(TabViewModeSwitch.identifier(side))
      addSubview(button)
    }

    func show(_ mode: SessionViewMode, environment: EnvironmentValues, hoverColor: NSColor) {
      let tint = NSColor(Theme.accent.resolve(in: environment))
      let selectionChanged = selected != mode
      let tintChanged = tint != accent
      if hoverColor != background {
        background = hoverColor
        layer?.backgroundColor = hoverColor.cgColor
      }
      guard selectionChanged || tintChanged else { return }
      let animated =
        selected != nil && selectionChanged && Theme.Motion.isEnabled
        && !environment.accessibilityReduceMotion
      selected = mode
      accent = tint
      for (button, side) in [(chat, SessionViewMode.chat), (terminal, .terminal)] {
        let chosen = mode == side
        if selectionChanged {
          button.image = MacTabFaceView.symbol(
            side.systemImage, size: 11, weight: chosen ? .semibold : .regular)
          button.setAccessibilitySelected(chosen)
          button.setAccessibilityValue(chosen ? TabViewModeSwitch.shown : "")
        }
        button.contentTintColor = chosen ? tint : .tertiaryLabelColor
      }
      if tintChanged {
        pill.backgroundColor = tint.withAlphaComponent(0.18).cgColor
        pill.borderColor = tint.withAlphaComponent(0.45).cgColor
      }
      if selectionChanged { positionPill(animated: animated) }
    }

    @objc private func chooseSide(_ sender: NSButton) {
      choose(sender === chat ? .chat : .terminal)
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      chat.frame = Self.frame(for: .chat, in: bounds, rightToLeft: rtl)
      terminal.frame = Self.frame(for: .terminal, in: bounds, rightToLeft: rtl)
      positionPill(animated: false)
    }

    static func frame(for side: SessionViewMode, in bounds: CGRect, rightToLeft: Bool) -> CGRect {
      let size = TabViewModeSwitch.side
      let leading = (side == .chat) != rightToLeft
      return CGRect(
        x: leading ? bounds.minX + 1 : bounds.maxX - size.width - 1,
        y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func positionPill(animated: Bool) {
      guard let selected else { return }
      let frame = selected == .chat ? chat.frame : terminal.frame
      guard !frame.isEmpty && pill.frame != frame else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(!animated)
      CATransaction.setAnimationDuration(0.16)
      CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
      pill.frame = frame
      CATransaction.commit()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }
#endif
