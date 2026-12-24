#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// The native sheet's fixed controls and existing interactive pane map.
  final class MacPaneEditorContent: NSView {
    var dismiss: (((() -> Void)?) -> Void)?
    private var source: PaneArrangerButton?
    private var environment = NativeViewContext()
    private var moveSource: String?
    private var placement: TabPaneEdge?
    private var partner: String?

    let done = NSButton()
    private let heading = NSTextField(labelWithString: "")
    private let selected = NSTextField(labelWithString: "")
    private let instruction = NSTextField(labelWithString: "")
    private let moveLabel = NSTextField(labelWithString: "")
    private let partnerLabel = NSTextField(labelWithString: "")
    private let preview = PanePreviewView(frame: .zero)
    private let presets = NSStackView()
    private let selection = NSStackView()
    private let moveRow = NSStackView()
    private let cancelRow = NSStackView()
    private let partnerRow = NSStackView()
    private let splitRow = NSStackView()
    private let separator = NSBox()
    private let move = NSButton()
    private let hide = NSButton()
    private let close = NSButton()
    private let cancel = NSButton()
    private let right = NSButton()
    private let down = NSButton()
    private let position = NSPopUpButton()
    private let partners = NSPopUpButton()
    private var presetButtons: [PaneArrangement: NSButton] = [:]

    override init(frame: NSRect) {
      super.init(frame: frame)
      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 14
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      let header = NSStackView()
      for row in [
        header, presets, preview, moveRow, cancelRow, selection, separator, partnerRow, splitRow,
      ] {
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
      }
      let margin: CGFloat = 20
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
        stack.topAnchor.constraint(equalTo: topAnchor, constant: margin),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -margin),
        preview.heightAnchor.constraint(greaterThanOrEqualToConstant: 110),
      ])
      separator.boxType = .separator
      heading.font = NSFontManager.shared.convert(
        .preferredFont(forTextStyle: .title2), toHaveTrait: .boldFontMask)
      selected.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
      selected.lineBreakMode = .byTruncatingTail
      selected.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      add([heading, NSView(), done], to: header)
      add([selected, NSView(), move, hide, close], to: selection)
      add([moveLabel, position], to: moveRow)
      add([instruction, NSView(), cancel], to: cancelRow)
      add([partnerLabel, partners], to: partnerRow)
      add([right, down], to: splitRow)
      configureControls()
    }

    private func configureControls() {
      install(done, "arrange-done", #selector(finish))
      install(move, "arrange-move", #selector(beginMove))
      install(hide, "arrange-hide", #selector(hidePane))
      install(close, "arrange-close-pane", #selector(closePane))
      install(cancel, "arrange-cancel-move", #selector(cancelMove))
      install(right, "arrange-split-right", #selector(splitRight))
      install(down, "arrange-split-down", #selector(splitDown))
      done.keyEquivalent = "\r"
      for preset in PaneArrangement.allCases {
        let button = NSButton()
        presetButtons[preset] = button
        presets.addArrangedSubview(button)
        install(button, "arrange-preset-\(preset.rawValue)", #selector(applyPreset(_:)))
        symbol(preset.symbol, on: button)
      }
      symbol("rectangle.split.2x1", on: right)
      symbol("rectangle.split.1x2", on: down)
      for (popup, id) in [(position, "arrange-placement"), (partners, "arrange-partner")] {
        popup.setAccessibilityIdentifier(id)
        popup.cell?.setAccessibilityIdentifier(id)
        popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        popup.menu?.delegate = self
        popup.menu?.autoenablesItems = false
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func add(_ views: [NSView], to row: NSStackView) {
      row.alignment = .centerY
      row.spacing = 8
      for view in views { row.addArrangedSubview(view) }
    }

    private func install(_ button: NSButton, _ id: String, _ action: Selector) {
      button.bezelStyle = .rounded
      button.target = self
      button.action = action
      button.setAccessibilityIdentifier(id)
      button.cell?.setAccessibilityIdentifier(id)
    }

    private func symbol(_ name: String, on button: NSButton) {
      button.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      button.imagePosition = .imageLeading
    }

    private func text(_ resource: LocalizedStringResource) -> String {
      var resource = resource
      resource.locale = environment.locale
      return String(localized: resource)
    }

    func show(_ source: PaneArrangerButton, in environment: NativeViewContext) {
      self.source = source
      self.environment = environment
      if let moveSource, !source.layout.keys.contains(moveSource) { self.moveSource = nil }
      if let partner, !source.available.contains(where: { $0.id == partner }) { self.partner = nil }
      refresh()
    }

    private func refresh() {
      guard let source else { return }
      let count = source.layout.keys.count
      let isMoving = moveSource != nil
      refreshPresets(count)
      heading.stringValue = text("Arrange Panes")
      unsafe window?.title = heading.stringValue
      done.title = text("Done")
      selection.isHidden = isMoving
      let title = source.title(source.focused)
      selected.stringValue = title
      selected.toolTip = title
      move.title = text("Move or Swap…")
      move.isHidden = count < 2
      hide.title = text("Hide Pane")
      hide.toolTip = text("Keep this tab open in the tab strip")
      hide.isHidden = count < 2 || source.hide == nil
      close.title = text(source.closeTitle)
      close.toolTip = title
      close.isHidden = source.closeTab == nil
      moveRow.isHidden = !isMoving
      cancelRow.isHidden = !isMoving
      if let moveSource {
        moveLabel.stringValue = text("Move \(source.title(moveSource))")
        let title =
          placement.map { text(LocalizedStringResource(stringLiteral: $0.label)) }
          ?? text("Swap positions")
        updateChoice(in: position, title: title, id: placement?.rawValue)
        position.setAccessibilityLabel(moveLabel.stringValue)
      }
      instruction.stringValue = text("Choose a destination pane in the layout.")
      cancel.title = text("Cancel Move")
      splitRow.isHidden = isMoving || source.split == nil
      separator.isHidden = splitRow.isHidden
      partnerRow.isHidden = splitRow.isHidden || source.available.isEmpty || source.insert == nil
      right.title = text("Split Right")
      down.title = text("Split Down")
      partnerLabel.stringValue = text("Open in split")
      partners.setAccessibilityLabel(partnerLabel.stringValue)
      let partnerTitle =
        source.available.first { $0.id == partner }?.displayTitle ?? text("New Tab")
      updateChoice(in: partners, title: partnerTitle, id: partner)
      preview.show(
        PaneArrangementPreview(
          layout: source.layout, focused: moveSource ?? source.focused, title: source.title,
          select: { [weak self] in self?.choose($0) },
          move: { [weak self] in self?.applyMove($0, to: $1, edge: $2) }),
        in: environment)
    }

    private func refreshPresets(_ count: Int) {
      presets.isHidden = count < 2
      for (preset, button) in presetButtons {
        button.title = text(LocalizedStringResource(stringLiteral: preset.rawValue))
        button.isHidden = preset == .grid && count < 3
      }
    }

    @objc private func finish() { dismiss?(nil) }
    @objc private func hidePane() { if let source { source.hide?(source.focused) } }
    @objc private func splitRight() { addSplit(.right) }
    @objc private func splitDown() { addSplit(.below) }

    private func addSplit(_ edge: TabPaneEdge) {
      guard let source else { return }
      let selected = partner
      partner = nil
      if let selected, source.available.contains(where: { $0.id == selected }),
        let insert = source.insert
      {
        insert(selected, source.focused, edge)
      } else {
        source.split?(source.focused, edge.axis)
      }
      refresh()
    }

    @objc private func closePane() {
      guard let source, let close = source.closeTab else { return }
      let id = source.focused
      dismiss? { close(id) }
    }

    @objc private func applyPreset(_ button: NSButton) {
      guard let source, let preset = presetButtons.first(where: { $0.value === button })?.key else {
        return
      }
      moveSource = nil
      source.apply(source.layout.arranged(preset), source.focused)
      refresh()
    }

    @objc private func beginMove() {
      moveSource = source?.focused
      placement = nil
      refresh()
    }

    @objc private func cancelMove() {
      moveSource = nil
      refresh()
    }

    private func choose(_ id: String) {
      if let moveSource {
        if moveSource != id { applyMove(moveSource, to: id, edge: placement) }
      } else {
        source?.select(id)
      }
    }

    private func applyMove(_ id: String, to target: String, edge: TabPaneEdge?) {
      guard let source else { return }
      moveSource = nil
      source.apply(source.layout.moving(id, to: target, edge: edge), id)
      refresh()
    }
  }

  extension MacPaneEditorContent: NSMenuDelegate {
    private func updateChoice(in popup: NSPopUpButton, title: String, id: String?) {
      if let item = popup.itemArray.first(where: { ($0.representedObject as? String) == id }) {
        item.title = title
        popup.select(item)
      } else {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = id
        popup.menu?.addItem(item)
        popup.select(item)
      }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      guard let source else { return }
      menu.removeAllItems()
      if menu === partners.menu {
        addChoice(
          text("New Tab"), id: nil, selected: partner, to: menu, action: #selector(setPartner(_:)))
        for tab in source.available {
          addChoice(
            tab.displayTitle, id: tab.id, selected: partner, to: menu,
            action: #selector(setPartner(_:)))
        }
        partners.select(menu.items.first { ($0.representedObject as? String) == partner })
      } else {
        addChoice(
          text("Swap positions"), id: nil, selected: placement?.rawValue, to: menu,
          action: #selector(setPlacement(_:)))
        for edge in TabPaneEdge.allCases {
          addChoice(
            text(LocalizedStringResource(stringLiteral: edge.label)), id: edge.rawValue,
            selected: placement?.rawValue, to: menu, action: #selector(setPlacement(_:)))
        }
        position.select(
          menu.items.first { ($0.representedObject as? String) == placement?.rawValue })
      }
    }

    private func addChoice(
      _ title: String, id: String?, selected: String?, to menu: NSMenu, action: Selector
    ) {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      item.representedObject = id
      item.state = id == selected ? .on : .off
      menu.addItem(item)
    }

    @objc private func setPlacement(_ item: NSMenuItem) {
      placement = (item.representedObject as? String).flatMap(TabPaneEdge.init(rawValue:))
      refresh()
    }

    @objc private func setPartner(_ item: NSMenuItem) {
      let id = item.representedObject as? String
      if let id, source?.available.contains(where: { $0.id == id }) != true { return }
      partner = id
      refresh()
    }
  }

  // MARK: - MacPaneEditorSheet

  /// Presents the workspace editor on the initiating workspace window.
  struct MacPaneEditorSheet {
    let source: PaneArrangerButton
    let dismissed: () -> Void

    var panel: MacAttachedPanel<Panel> {
      MacAttachedPanel<Panel> { dismiss in
        let panel = Panel()
        panel.editor.dismiss = dismiss
        return panel
      } update: { panel, environment in
        panel.editor.show(source, in: environment)
      } dismissed: {
        dismissed()
      }
    }

    final class Panel: NSPanel {
      let editor = MacPaneEditorContent()

      init() {
        super.init(
          contentRect: CGRect(x: 0, y: 0, width: 530, height: 445),
          styleMask: [.titled], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        contentView = editor
        defaultButtonCell = editor.done.cell as? NSButtonCell
        initialFirstResponder = editor.done
        setAccessibilityIdentifier("arrange-panes-sheet")
      }

      override func cancelOperation(_ sender: Any?) { sheetParent?.endSheet(self) }
    }
  }
#endif
