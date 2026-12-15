import OmnigentPlatform

#if os(macOS)
  import AppKit

  /// The same native action row for selectable transcript grids and drawn TextKit tables.
  final class MessageTableControlsView: NSView {
    var table: MarkdownTable?
    var onExpand: (() -> Void)?
    var direction: InterfaceDirection? {
      didSet { if oldValue != direction { needsLayout = true } }
    }
    var showsExpand = true {
      didSet { if showsExpand != oldValue { subviews.last?.isHidden = !showsExpand } }
    }
    private let environment: TranscriptTableEnvironment?
    private var stamp: MessageTextChromeStamp?

    init(environment: TranscriptTableEnvironment?, stamp: MessageTextChromeStamp? = nil) {
      self.environment = environment
      self.stamp = stamp
      super.init(frame: .zero)
      if stamp == nil { mountButtons() }
    }

    /// Keep the drawn controls current until the row settles or receives a click.
    func updateStamp(_ image: MessageTextChromeStamp?) {
      guard stamp != nil else { return }
      guard let image else {
        mountButtons()
        return
      }
      if stamp?.image !== image.image {
        stamp = image
        needsDisplay = true
      }
    }

    func mountButtons() {
      guard subviews.isEmpty else { return }
      stamp = nil
      for control in MarkdownTableControl.allCases {
        let button: NSButton
        if control == .expand {
          button = NSButton()
          button.target = self
          button.action = #selector(openTable)
        } else {
          button = menuButton(actions: control.actions)
        }
        configure(button, for: control)
        if control == .expand { button.isHidden = !showsExpand }
        addSubview(button)
      }
      needsLayout = true
      needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let stamp, let context = NSGraphicsContext.current?.cgContext else { return }
      MessageTextRaster.drawImage(stamp.image, in: stamp.frame(in: bounds), context: context)
    }

    override func mouseDown(with event: NSEvent) {
      if stamp != nil {
        mountButtons()
        layoutSubtreeIfNeeded()
        let point = convert(event.locationInWindow, from: nil)
        if let button = subviews.first(where: { !$0.isHidden && $0.frame.contains(point) }) {
          button.mouseDown(with: event)
          return
        }
      }
      super.mouseDown(with: event)
    }

    convenience init(table: MarkdownTable, palette: MessageTextPalette) {
      let style = palette.style
      var values = NativeViewContext()
      values.typeRamp = style.ramp
      values.colorScheme = style.isDark ? .dark : .light
      let environment = TranscriptTableEnvironment()
      environment.values = values
      self.init(environment: environment)
      self.table = table
      appearance = NSAppearance(named: style.isDark ? .darkAqua : .aqua)
    }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let rightToLeft =
        direction.map { $0 == .rightToLeft }
        ?? (userInterfaceLayoutDirection == .rightToLeft)
      for (control, button) in zip(MarkdownTableControl.allCases, subviews) {
        let frame = control.frame(
          in: bounds, rightToLeft: rightToLeft)
        if button.frame != frame { button.frame = frame }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func menuButton(actions: [MarkdownTableAction]) -> NSPopUpButton {
      let button = NSPopUpButton(frame: .zero, pullsDown: true)
      (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      button.addItem(withTitle: "")
      for action in actions {
        let item = NSMenuItem(
          title: action.rawValue, action: #selector(performItem(_:)), keyEquivalent: "")
        item.target = self
        button.menu?.addItem(item)
      }
      return button
    }

    private func configure(_ button: NSButton, for control: MarkdownTableControl) {
      button.isBordered = false
      button.title = ""
      let image = NSImage(systemSymbolName: control.systemImage, accessibilityDescription: nil)
      if let menu = button as? NSPopUpButton {
        menu.item(at: 0)?.image = image
        menu.synchronizeTitleAndSelectedItem()
      } else {
        button.image = image
      }
      button.imagePosition = .imageOnly
      button.contentTintColor = .secondaryLabelColor
      button.toolTip = control.label
      button.setAccessibilityLabel(control.label)
      button.setAccessibilityIdentifier(control.identifier)
    }

    @objc private func performItem(_ item: NSMenuItem) {
      guard let table, let action = MarkdownTableAction(rawValue: item.title) else { return }
      action.run(on: table) { file in
        MessageTextExport.save(file.text, name: file.name, type: file.type, from: self)
      }
    }

    func presentNativeTable(in values: NativeViewContext?) -> Bool {
      guard let parent = unsafe window, let table else { return false }
      let context = values ?? NativeViewContext(view: self)
      parent.beginSheet(MacExpandedMarkdownTable(table: table, values: context, owner: parent))
      return true
    }

    @objc private func openTable() {
      if let onExpand { onExpand() } else { _ = presentNativeTable(in: environment?.values) }
    }
  }
#endif
