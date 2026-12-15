#if os(macOS)
  import AppKit
  import OmnigentPlatform

  final class MacInspectorTaskCell: NSTableCellView {
    private let text = MacTaskRowTextView()
    private let glyph = NSImageView()
    private let number = NSTextField(labelWithString: "")
    private let busy = NSProgressIndicator()
    private let showChat = TaskMarkerButton()
    private let history = MacPressButton()
    private let actions = NSButton()
    private var background = NSColor.clear
    private var rowAppearance: InspectorTaskAppearance?
    private var row: TaskRowState?
    private var measuredWidth: CGFloat?
    private lazy var minHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 26)
    var open: (String) -> Void = { _ in }
    var toggle: (String) -> Void = { _ in }
    var perform: (String, TaskMenuAction) -> Void = { _, _ in }

    override init(frame: NSRect) {
      super.init(frame: frame)
      number.alignment = .center
      number.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
      number.wantsLayer = true
      number.layer?.cornerRadius = 9
      number.layer?.borderWidth = 1
      busy.style = .spinning
      busy.controlSize = .mini
      busy.isDisplayedWhenStopped = false
      actions.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
      for button in [showChat, actions, history] {
        button.title = ""
        button.isBordered = false
        button.target = self
      }
      actions.action = #selector(showMenu)
      history.action = #selector(toggleHistory)
      showChat.action = #selector(openChat)
      showChat.labelView = text
      for child in [glyph, number, busy] as [NSView] { child.setAccessibilityElement(false) }
      for child in [glyph, number, busy, text, showChat, actions, history] as [NSView] {
        addSubview(child)
      }
      minHeight.isActive = true
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: TaskRowState, expanded: Bool, flashed: Bool, environment: NativeViewContext,
      width: CGFloat
    ) {
      let nextAppearance = InspectorTaskAppearance(
        environment, expanded: expanded, flashed: flashed)
      guard self.row != row || rowAppearance != nextAppearance else {
        measure(width: width)
        return
      }
      rowAppearance = nextAppearance
      self.row = row
      measuredWidth = nil
      text.show(row, emphasized: row.emphasized, environment: environment, now: .now)
      background = row.tint(flashed: flashed).resolve(in: environment)
      let glyphInfo = row.glyph
      let color = glyphInfo.tint.resolve(in: environment)
      glyph.image = glyphInfo.symbol.flatMap {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil)
      }
      glyph.contentTintColor = color
      number.isHidden = glyphInfo.symbol != nil || row.state == .running
      if !number.isHidden {
        number.stringValue = "\(row.number)"
        number.textColor = color
        number.layer?.borderColor = color.cgColor
      }
      if row.state == .running { busy.startAnimation(nil) } else { busy.stopAnimation(nil) }
      showChat.isHidden = row.markerRowID == nil
      text.setAccessibilityElement(showChat.isHidden)
      showChat.toolTip = "Show in the chat"
      showChat.setAccessibilityHelp("Show in the chat")
      showChat.setAccessibilityIdentifier("tasks-row-show-\(row.id)")
      history.isHidden = row.isNative
      history.image = NSImage(
        systemSymbolName: expanded ? "chevron.down" : "chevron.forward",
        accessibilityDescription: nil)
      history.setAccessibilityLabel("\(expanded ? "Hide" : "Show") \(row.name) history")
      history.setAccessibilityIdentifier("tasks-row-history-\(row.id)")
      actions.isHidden = row.action == nil
      actions.setAccessibilityLabel("Actions for \(row.name)")
      actions.setAccessibilityIdentifier("tasks-row-menu-\(row.id)")
      setAccessibilityIdentifier("tasks-row-\(row.id)")
      setAccessibilityValue(row.stateLabel)
      measure(width: width)
      needsDisplay = true
      needsLayout = true
    }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      background.setFill()
      NSBezierPath(
        roundedRect: bounds.insetBy(dx: Theme.Spacing.medium, dy: 0),
        xRadius: Theme.Radius.small, yRadius: Theme.Radius.small
      ).fill()
    }

    private var inset: CGFloat { Theme.Spacing.medium + Theme.Spacing.extraSmall }
    private var controlsWidth: CGFloat {
      (actions.isHidden ? 0 : 24) + (history.isHidden ? 0 : 24)
    }
    private func textWidth(_ width: CGFloat) -> CGFloat {
      max(1, width - 2 * inset - 18 - Theme.Spacing.medium - controlsWidth)
    }

    func measure(width: CGFloat) {
      guard width > 2 * inset, measuredWidth != width else { return }
      measuredWidth = width
      let height = max(20, text.textHeight(width: textWidth(width))) + 2 * Theme.Spacing.extraSmall
      if minHeight.constant != height { minHeight.constant = height }
    }

    override func layout() {
      super.layout()
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func frame(_ offset: CGFloat, _ width: CGFloat, _ height: CGFloat, top: CGFloat) -> CGRect {
        CGRect(
          x: rtl ? bounds.width - offset - width : offset, y: top, width: width, height: height)
      }
      let top = Theme.Spacing.extraSmall
      glyph.frame = frame(inset, 18, 18, top: top + 2)
      number.frame = glyph.frame
      busy.frame = glyph.frame
      text.frame = frame(
        inset + 18 + Theme.Spacing.medium, textWidth(bounds.width), bounds.height - 2 * top,
        top: top)
      showChat.frame = frame(
        inset, max(1, bounds.width - 2 * inset - controlsWidth), bounds.height, top: 0)
      var trailing = bounds.width - inset
      for button in [history, actions] where !button.isHidden {
        trailing -= 24
        button.frame = frame(trailing, 24, 22, top: top)
      }
    }

    @objc private func openChat() { if let id = row?.id { open(id) } }
    @objc private func toggleHistory() { if let id = row?.id { toggle(id) } }

    @objc private func showMenu() {
      actionMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: actions.bounds.maxY), in: actions)
    }

    func actionMenu() -> NSMenu? {
      guard let row, let action = row.action else { return nil }
      let menu = action.menu(for: row.id, target: self, selector: #selector(choose(_:)))
      menu.items.first?.setAccessibilityIdentifier("tasks-row-\(action.kind.rawValue)-\(row.id)")
      return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
      guard let row, let action = row.action, sender.representedObject as? String == row.id,
        sender.identifier?.rawValue == action.kind.rawValue
      else { return }
      perform(row.id, action.kind)
    }
  }

  extension TaskMenuItem {
    func menu(for identifier: String?, target: AnyObject, selector: Selector) -> NSMenu {
      let menu = NSMenu()
      let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
      item.image = NSImage(
        systemSymbolName: TaskStyle.symbol(kind), accessibilityDescription: nil)
      item.identifier = .init(kind.rawValue)
      item.representedObject = identifier
      item.target = target
      menu.addItem(item)
      return menu
    }
  }

  private final class TaskMarkerButton: NSButton {
    weak var labelView: MacTaskRowTextView?
    override func accessibilityLabel() -> String? { labelView?.accessibilityLabel() }
  }
#endif
