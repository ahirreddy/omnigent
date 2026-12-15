#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacThemeMenu: NSPopUpButton {
    private var choices: [OmnigentTheme] = []
    private var selection = ""
    private var scheme: InterfaceScheme = .light
    private var rtl = false
    private var needsMenu = true
    private var choose: NativeValue<String>?

    override init(frame buttonFrame: NSRect, pullsDown flag: Bool) {
      super.init(frame: buttonFrame, pullsDown: flag)
      lineBreakMode = .byTruncatingTail
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu),
        name: NSPopUpButton.willPopUpNotification, object: self)
    }

    required init?(coder: NSCoder) { nil }

    func apply(_ model: MacThemeColorControls, in environment: NativeViewContext) {
      choose = model.$selection
      let newRTL = environment.layoutDirection == .rightToLeft
      guard
        choices != model.choices || selection != model.selection
          || scheme != environment.colorScheme || rtl != newRTL
      else { return }
      choices = model.choices
      selection = model.selection
      scheme = environment.colorScheme
      rtl = newRTL
      needsMenu = true
      menu?.removeAllItems()
      let current = option(model.theme)
      menu?.addItem(current)
      select(current)
    }

    @objc private func prepareMenu() {
      guard needsMenu else { return }
      let expanded = NSMenu()
      for choice in choices { expanded.addItem(option(choice)) }
      menu = expanded
      select(expanded.items.first { ($0.representedObject as? String) == selection })
      needsMenu = false
    }

    private func option(_ theme: OmnigentTheme) -> NSMenuItem {
      let item = NSMenuItem(title: theme.name, action: #selector(pick(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = theme.id
      let palette = theme.palette(for: scheme)
      let colors = [
        palette.accent, palette.brandAccent, palette.canvas ?? NativeColor(white: 0.5, alpha: 1),
      ]
      let swatches = rtl ? Array(colors.reversed()) : colors
      item.image = NSImage(size: NSSize(width: 31, height: 9), flipped: false) { _ in
        for (index, color) in swatches.enumerated() {
          let rect = NSRect(x: CGFloat(index) * 11 + 0.25, y: 0.25, width: 8.5, height: 8.5)
          let circle = NSBezierPath(ovalIn: rect)
          color.setFill()
          circle.fill()
          NSColor.separatorColor.setStroke()
          circle.lineWidth = 0.5
          circle.stroke()
        }
        return true
      }
      return item
    }

    @objc private func pick(_ item: NSMenuItem) {
      guard isEnabled, (menu?.index(of: item) ?? -1) >= 0,
        let id = item.representedObject as? String
      else { return }
      choose?.wrappedValue = id
    }
  }
#endif
