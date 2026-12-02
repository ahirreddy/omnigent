#if os(macOS)
  import AppKit
  import SwiftUI

  /// The pull-down's first item supplies its closed face. The other items are built on opening.
  final class MacSidebarServerButton: NSPopUpButton {
    private var makeMenu: (() -> NSMenu)?
    private var connectedColor: NSColor?

    override init(frame: NSRect, pullsDown: Bool) {
      super.init(frame: frame, pullsDown: pullsDown)
      isBordered = false
      font = .preferredFont(forTextStyle: .caption1)
      lineBreakMode = .byTruncatingMiddle
      imagePosition = .imageLeading
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      addItem(withTitle: "Server")
      setAccessibilityElement(true)
      setAccessibilityIdentifier("server-switcher")
      cell?.setAccessibilityIdentifier("server-switcher")
      NotificationCenter.default.addObserver(
        self, selector: #selector(prepareMenu), name: NSPopUpButton.willPopUpNotification,
        object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(name: String?, connected: Bool, color: NSColor, enabled: Bool, locale: Locale) {
      let display = name ?? String(localized: "Server", locale: locale)
      let face = item(at: 0)
      if face?.title != display { face?.title = display }
      if connectedColor != color {
        connectedColor = color
        let size = NSImage.SymbolConfiguration(pointSize: 6, weight: .regular)
        face?.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
          .withSymbolConfiguration(size.applying(.init(paletteColors: [color])))
      }
      synchronizeTitleAndSelectedItem()
      isEnabled = enabled
      let accessibleName = name ?? String(localized: "none", locale: locale)
      toolTip = String(
        localized: "Server: \(accessibleName). Switch server or open its settings", locale: locale)
      let label = String(localized: "Server: \(accessibleName)", locale: locale)
      let value =
        connected
        ? String(localized: "Connected", locale: locale)
        : String(localized: "Disconnected", locale: locale)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
      setAccessibilityValue(value)
      cell?.setAccessibilityValue(value)
      setAccessibilityHelp(
        String(
          localized: "Switches the server, connects another, or opens server settings",
          locale: locale))
    }

    func updateMenu(_ header: MacSidebarHeader, environment: EnvironmentValues) {
      makeMenu = {
        NSHostingMenu(
          rootView: SidebarServerMenuItems(state: header.state, actions: header.actions)
            .environment(\.self, environment))
      }
    }

    @objc private func prepareMenu() {
      guard let contents = makeMenu?(), let face = item(at: 0)?.copy() as? NSMenuItem else {
        return
      }
      face.isEnabled = false
      contents.insertItem(face, at: 0)
      menu = contents
      synchronizeTitleAndSelectedItem()
    }
  }
#endif
