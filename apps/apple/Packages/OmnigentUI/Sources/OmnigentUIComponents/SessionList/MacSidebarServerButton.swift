#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The pull-down's first item supplies its closed face. The other items are built on opening.
  final class MacSidebarServerButton: NSPopUpButton {
    private var source: SidebarServerMenu?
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

    func updateMenu(_ header: MacSidebarHeader, environment: NativeViewContext) {
      source = SidebarServerMenu(
        state: header.state, actions: header.actions, locale: environment.locale,
        openSettingsScreen: environment.openSettingsScreen,
        openAppearanceSettings: environment.openAppearanceSettings,
        openNotificationSettings: environment.openNotificationSettings)
    }

    @objc private func prepareMenu() {
      guard let source, let face = item(at: 0)?.copy() as? NSMenuItem else { return }
      let contents = NSMenu.sidebarMenu()
      face.isEnabled = false
      contents.addItem(face)
      for group in source.groups where !group.items.isEmpty {
        if let title = group.title {
          contents.addItem(.sectionHeader(title: title))
        } else if contents.numberOfItems > 1 {
          contents.addItem(.separator())
        }
        for item in group.items {
          contents.sidebarAction(
            item.title, symbol: item.symbol, checked: item.checked, enabled: item.enabled,
            identifier: item.identifier
          ) { [weak self] in
            guard let self, isEnabled, !isHidden, let latest = self.source else { return }
            item.perform(latest)
          }
        }
      }
      menu = contents
      synchronizeTitleAndSelectedItem()
    }
  }
#endif
