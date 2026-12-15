#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacSidebarHeadingButton: NSButton {
    private var control: MacSidebarHeadingSource.Control?
    private var locale = Locale.current

    override init(frame: NSRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      imagePosition = .imageOnly
      contentTintColor = .secondaryLabelColor
      target = self
      action = #selector(activate)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ next: MacSidebarHeadingSource.Control, environment: NativeViewContext) {
      if control?.symbol != next.symbol {
        image = NSImage(systemSymbolName: next.symbol, accessibilityDescription: nil)
      }
      control = next
      locale = environment.locale
      isEnabled = environment.isEnabled
      toolTip = next.title
      setAccessibilityLabel(next.title)
      setAccessibilityIdentifier(next.id)
      setAccessibilityHelp(next.hint)
      setAccessibilityRole(next.menu == nil ? .button : .popUpButton)
    }

    private func currentMenu() -> NSMenu? {
      control?.menu?(locale)
    }

    override func menu(for event: NSEvent) -> NSMenu? { currentMenu() }

    override func accessibilityPerformShowMenu() -> Bool {
      guard isEnabled, let menu = currentMenu() else { return false }
      menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
      return true
    }

    @objc private func activate() {
      if let press = control?.press { press() } else { _ = accessibilityPerformShowMenu() }
    }
  }
#endif
