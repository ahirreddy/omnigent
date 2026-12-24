#if os(macOS)
  import AppKit
  import OmnigentCoreFFI

  extension TabHoverCard {
    /// A pointer preview. Its tab exposes the same information to VoiceOver.
    final class Card: NSView {
      private let material = NSVisualEffectView()
      private let icon = NSImageView()
      private let labels = MacTabHoverLabels()
      private var symbol: String?

      override var isFlipped: Bool { true }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
      override var acceptsFirstResponder: Bool { false }

      init(details: TabHoverDetails) {
        super.init(frame: .zero)
        material.material = .popover
        material.blendingMode = .withinWindow
        material.wantsLayer = true
        material.layer?.cornerRadius = 8
        material.layer?.masksToBounds = true
        material.layer?.borderWidth = 1
        addSubview(material)
        addSubview(icon)
        addSubview(labels)
        setAccessibilityElement(false)
        setAccessibilityChildren([])
        show(details)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
          material.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        labels.needsDisplay = true
      }

      func show(_ details: TabHoverDetails) {
        if symbol != details.symbol {
          symbol = details.symbol
          icon.image = NSImage(systemSymbolName: details.symbol, accessibilityDescription: nil)
        }
        labels.show([details.title, details.context] + details.details)
      }

      func fit(in availableWidth: CGFloat) {
        let inset: CGFloat = 14
        let width = max(0, min(284, availableWidth))
        let textWidth = max(0, width - 2 * inset)
        let symbolWidth = min(16, textWidth)
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let size = labels.measure(width: textWidth, symbolWidth: symbolWidth, rtl: rtl)
        let frame = CGRect(origin: CGPoint(x: inset, y: inset), size: size)
        if labels.frame != frame { labels.frame = frame }
        let symbolFrame = CGRect(
          x: rtl ? width - inset - symbolWidth : inset, y: inset, width: symbolWidth,
          height: symbolWidth)
        if icon.frame != symbolFrame { icon.frame = symbolFrame }
        let cardSize = CGSize(width: width, height: size.height + 2 * inset)
        if self.frame.size != cardSize { setFrameSize(cardSize) }
        let backdrop = bounds.insetBy(dx: 4, dy: 4)
        if material.frame != backdrop { material.frame = backdrop }
      }
    }

  }

  final class MacTabHoverLabels: NSView {
    private struct Line {
      var value: NSAttributedString
      var frame = CGRect.zero
      var measuredWidth: CGFloat?
      var height: CGFloat = 0
    }

    private var lines: [Line] = []
    private var paragraph = NSParagraphStyle.default
    private let styles: [NSFont.TextStyle] = [.headline, .subheadline, .caption1]

    override var isFlipped: Bool { true }
    @objc var drawnText: String { lines.map { $0.value.string }.joined(separator: "\n") }
    var titleFrame: CGRect { lines.first?.frame ?? .zero }

    func show(_ strings: [String]) {
      while lines.count > strings.count { setNeedsDisplay(lines.removeLast().frame) }
      for (index, string) in strings.enumerated() {
        if index < lines.count, lines[index].value.string == string { continue }
        let font = NSFont.preferredFont(forTextStyle: styles[min(index, styles.count - 1)])
        let color: NSColor = index < 2 ? .labelColor : .secondaryLabelColor
        let value = NSAttributedString(
          string: string,
          attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        if index == lines.count {
          lines.append(Line(value: value))
        } else {
          setNeedsDisplay(lines[index].frame)
          lines[index].value = value
          lines[index].measuredWidth = nil
        }
      }
    }

    func measure(width: CGFloat, symbolWidth: CGFloat, rtl: Bool) -> CGSize {
      let alignment: NSTextAlignment = rtl ? .right : .left
      if paragraph.alignment != alignment {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        paragraph = style
        for index in lines.indices {
          let text = NSMutableAttributedString(attributedString: lines[index].value)
          text.addAttribute(
            .paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
          lines[index].value = text
          lines[index].measuredWidth = nil
        }
        needsDisplay = true
      }
      var top: CGFloat = 0
      for index in lines.indices {
        let leading = index == 0 ? min(width, symbolWidth + 6) : 0
        let available = width - leading
        if lines[index].measuredWidth != available {
          let measured = lines[index].value.boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
          lines[index].height = ceil(measured.height)
          lines[index].measuredWidth = available
        }
        let height = max(index == 0 ? symbolWidth : 0, lines[index].height)
        let rect = CGRect(x: rtl ? 0 : leading, y: top, width: available, height: height)
        if lines[index].frame != rect {
          setNeedsDisplay(lines[index].frame)
          lines[index].frame = rect
          setNeedsDisplay(rect)
        }
        top += height + 4
      }
      return CGSize(width: width, height: max(0, top - 4))
    }

    override func draw(_ dirtyRect: NSRect) {
      for line in lines where line.frame.intersects(dirtyRect) {
        line.value.draw(with: line.frame, options: [.usesLineFragmentOrigin, .usesFontLeading])
      }
    }
  }

  // MARK: - MacTabContextMenu

  extension TabContextMenu {
    func macMenu(copy: CopyAction) -> NSMenu {
      let menu = NSMenu()
      MacTabMenu.append(commands(copy: copy), to: menu)
      return menu
    }
  }

  extension NSPopUpButton {
    func configureTabMenuFace(_ symbol: String, size: CGFloat, weight: NSFont.Weight, id: String) {
      isBordered = false
      (cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      addItem(withTitle: "")
      item(at: 0)?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      imagePosition = .imageOnly
      symbolConfiguration = .init(pointSize: size, weight: weight)
      contentTintColor = .labelColor
      synchronizeTitleAndSelectedItem()
      menu?.autoenablesItems = false
      setAccessibilityIdentifier(id)
      cell?.setAccessibilityIdentifier(id)
    }
  }

  enum MacTabMenu {
    static func append(_ entries: [TabMenuEntry], to menu: NSMenu) {
      menu.autoenablesItems = false
      for entry in entries {
        switch entry {
        case .divider:
          menu.addItem(.separator())
        case .submenu(let title, let children, let symbol, let identifier):
          let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
          let submenu = NSMenu(title: title)
          append(children, to: submenu)
          item.submenu = submenu
          item.image = symbol.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)
          }
          if let identifier { item.setAccessibilityIdentifier(identifier) }
          item.isEnabled = !children.isEmpty
        case .action(let command):
          let target = TranscriptMenuAction(command.run)
          let item = menu.addItem(
            withTitle: command.title, action: #selector(TranscriptMenuAction.performAction(_:)),
            keyEquivalent: "")
          item.target = target
          item.representedObject = target
          item.toolTip = command.help
          item.isEnabled = command.enabled
          if let symbol = command.symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
          }
          if let identifier = command.identifier {
            item.setAccessibilityIdentifier(identifier)
          }
        }
      }
    }
  }

  // MARK: - MacNewTabMenu

  enum MacNewTabMenu {
    static func makeButton() -> MacDeferredMenuButton {
      let button = MacDeferredMenuButton(frame: .zero, pullsDown: true)
      button.configureTabMenuFace(
        "plus", size: WorkspaceToolbarIcon.points, weight: .medium, id: "tab-new")
      return button
    }

    static func update(
      _ button: MacDeferredMenuButton, entries: @escaping () -> [TabMenuEntry], locale: Locale
    ) {
      button.entries = entries
      let label = String(localized: "New tab", locale: locale)
      button.setAccessibilityLabel(label)
      button.cell?.setAccessibilityLabel(label)
      button.toolTip = String(
        localized: "Open a side chat, terminal or browser in a new tab", locale: locale)
    }
  }

  // MARK: - TitlebarTabMenu

  /// Shows a menu for a secondary click inside its visible frame. It takes no clicks itself.
  final class TitlebarMenuClickView: NSView {
    var makeMenu: (@MainActor () -> NSMenu)?
    var menuAtPoint: ((NSPoint) -> (@MainActor () -> NSMenu)?)?
    /// Shows the menu at a point of this view. Replaced in tests, which have no menu tracking.
    var present: @MainActor (NSMenu, NSPoint, NSView) -> Void = { menu, point, view in
      menu.popUp(positioning: nil, at: point, in: view)
    }
    private var monitor: Any?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      stop()
      // AppKit declares `window` unowned(unsafe); it is only compared here, never retained.
      guard unsafe window != nil else { return }
      let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
      monitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
        // coverage:off the monitor sees only real clicks; the tab menu flow
        self?.takes(event) == true ? nil : event
        // coverage:on
      }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func stop() {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
    }

    func menuBuilder(at point: NSPoint) -> (@MainActor () -> NSMenu)? {
      menuAtPoint?(point) ?? makeMenu
    }

    /// Shows the menu when `event` is a secondary click on this view.
    /// - Returns: Whether the click was taken, so nothing else answers it.
    func takes(_ event: NSEvent) -> Bool {
      guard let window = unsafe window, event.window === window,
        !isHiddenOrHasHiddenAncestor
      else { return false }
      let point = convert(event.locationInWindow, from: nil)
      guard
        Self.isMenuClick(
          isRightButton: event.type == .rightMouseDown, modifiers: event.modifierFlags,
          isInside: visibleRect.contains(point)), let makeMenu = menuBuilder(at: point)
      else { return false }
      // After the monitor returns: the menu tracks the mouse in a loop of its own.
      Task { @MainActor [weak self] in
        guard let self else { return }
        present(makeMenu(), point, self)
      }
      return true
    }

    /// A right click, or a Control-click, inside the view.
    static func isMenuClick(
      isRightButton: Bool, modifiers: NSEvent.ModifierFlags, isInside: Bool
    ) -> Bool {
      isInside && (isRightButton || modifiers.contains(.control))
    }
  }
#endif
