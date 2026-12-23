#if os(macOS)
  import AppKit

  final class FileTreeControlRow: NSView, NSTextFieldDelegate, NSMenuDelegate {
    private let field = NSTextField()
    private let magnifier = NSImageView()
    private var searchRect = NSRect.zero
    private let filters = NSButton()
    private let sort = NSPopUpButton(frame: .zero, pullsDown: true)
    private let hiddenButton = NSButton()
    private let reload = NSButton()
    private var folderButton: NSPopUpButton?
    private var folderMenu: FileTreeFolderMenu?
    private var needsFolderItems = true
    private var hasSortItems = false
    private var model: FileTreeModel?
    private var refresh: (() -> Void)?
    private var showsFilters = false
    private var showsHiddenFiles = false
    private var order: FileTreeSort?
    private var rightToLeft = false

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      magnifier.show(symbol: "magnifyingglass")
      addSubview(magnifier)
      field.isBordered = false
      field.drawsBackground = false
      field.usesSingleLineMode = true
      field.focusRingType = .none
      field.font = WorkspaceTextStyle.body.font
      field.setAccessibilityLabel(String(localized: "Find files by name"))
      field.setAccessibilityIdentifier("workspace.tree.filter")
      field.delegate = self
      addSubview(field)
      configure(filters, id: "searchFilters", action: #selector(toggleFilters))
      filters.setButtonType(.toggle)
      filters.setAccessibilityLabel(String(localized: "Search filters"))
      configure(sort, id: "sort", action: nil)
      (sort.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
      sort.removeAllItems()
      sort.addItem(withTitle: "")
      sort.item(at: 0)?.image = NSImage(
        systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)
      sort.menu?.delegate = self
      configure(hiddenButton, id: "hidden", action: #selector(toggleHidden))
      hiddenButton.setButtonType(.toggle)
      configure(reload, id: "refresh", action: #selector(refreshFiles))
      reload.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
      reload.toolTip = String(localized: "Refresh files")
      reload.setAccessibilityLabel(reload.toolTip)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func configure(_ button: NSButton, id: String, action: Selector?) {
      button.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .regular)
      button.contentTintColor = .secondaryLabelColor
      button.isBordered = false
      button.title = ""
      button.imagePosition = .imageOnly
      button.target = self
      button.action = action
      button.setAccessibilityIdentifier("workspace.tree.\(id)")
      addSubview(button)
    }

    func show(
      _ model: FileTreeModel, isRefreshing: Bool, refresh: @escaping () -> Void, rightToLeft: Bool,
      folder: FileTreeFolderMenu?
    ) {
      let firstUpdate = self.model == nil
      self.model = model
      self.refresh = refresh
      showFolder(folder)
      if self.rightToLeft != rightToLeft {
        self.rightToLeft = rightToLeft
        needsLayout = true
      }
      if model.filter != field.stringValue,
        (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
      {
        field.stringValue = model.filter
      }
      let filtering = model.showsSearchFilters
      if firstUpdate || showsFilters != filtering {
        showsFilters = filtering
        filters.state = filtering ? .on : .off
        filters.contentTintColor = filtering ? .labelColor : .secondaryLabelColor
        filters.image = NSImage(
          systemSymbolName: filtering
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
          accessibilityDescription: nil)
        filters.toolTip =
          filtering
          ? String(localized: "Hide search filters") : String(localized: "Show search filters")
      }
      let showsHidden = model.showsHidden
      if firstUpdate || showsHiddenFiles != showsHidden {
        showsHiddenFiles = showsHidden
        let help =
          showsHidden
          ? String(localized: "Hide hidden files") : String(localized: "Show hidden files")
        hiddenButton.state = showsHidden ? .on : .off
        hiddenButton.contentTintColor = showsHidden ? .labelColor : .secondaryLabelColor
        hiddenButton.image = NSImage(
          systemSymbolName: showsHidden ? "eye.slash" : "eye", accessibilityDescription: nil)
        hiddenButton.toolTip = help
        hiddenButton.setAccessibilityLabel(help)
      }
      showSort(model.sort)
      reload.isEnabled = !isRefreshing
    }

    private func showSort(_ order: FileTreeSort) {
      if self.order != order {
        self.order = order
        let sortHelp = String(localized: "Sort files: \(order.title)")
        sort.toolTip = sortHelp
        sort.setAccessibilityLabel(sortHelp)
        if hasSortItems {
          for item in sort.itemArray.dropFirst() {
            item.state = item.representedObject as? String == order.rawValue ? .on : .off
          }
        }
      }
    }

    private func showFolder(_ folder: FileTreeFolderMenu?) {
      folderMenu = folder
      needsFolderItems = true
      guard let folder else {
        if let folderButton {
          folderButton.removeFromSuperview()
          self.folderButton = nil
          needsLayout = true
        }
        return
      }
      let button: NSPopUpButton
      if let folderButton {
        button = folderButton
      } else {
        button = NSPopUpButton(frame: .zero, pullsDown: true)
        configure(button, id: "folder", action: nil)
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.removeAllItems()
        button.addItem(withTitle: "")
        button.item(at: 0)?.image = NSImage(
          systemSymbolName: "folder", accessibilityDescription: nil)
        button.menu?.autoenablesItems = false
        button.menu?.delegate = self
        let name = String(localized: "Folder actions")
        button.setAccessibilityLabel(name)
        button.cell?.setAccessibilityLabel(name)
        folderButton = button
        needsLayout = true
      }
      button.toolTip =
        folder.source.absoluteLocation(of: folder.model.root) ?? String(localized: "Folder actions")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
      if menu === sort.menu {
        guard !hasSortItems else { return }
        hasSortItems = true
        for order in FileTreeSort.allCases {
          let item = NSMenuItem(
            title: order.title, action: #selector(chooseSort(_:)), keyEquivalent: "")
          item.image = NSImage(systemSymbolName: order.symbol, accessibilityDescription: nil)
          item.representedObject = order.rawValue
          item.state = order == model?.sort ? .on : .off
          item.target = self
          menu.addItem(item)
        }
      } else if needsFolderItems, menu === folderButton?.menu, let folderMenu {
        needsFolderItems = false
        while menu.numberOfItems > 1 { menu.removeItem(at: menu.numberOfItems - 1) }
        for command in folderMenu.items {
          let item = WorkspaceMenuItem(title: command.title, symbol: command.symbol) {
            command.perform()
          }
          item.isEnabled = command.enabled
          menu.addItem(item)
        }
      }
    }

    func menuDidClose(_ menu: NSMenu) {
      if menu === folderButton?.menu { needsFolderItems = true }
    }

    private static let searchHeight: CGFloat = 30
    private static let buttonSize: CGFloat = 24
    private static let gap: CGFloat = 2
    private var actionsWidth: CGFloat {
      (folderButton == nil ? 4 : 5) * (Self.buttonSize + Self.gap)
    }

    func height(for width: CGFloat) -> CGFloat {
      let wrap = width - actionsWidth < 110
      return Self.searchHeight + (wrap ? Self.buttonSize + 4 : 0)
    }

    override func layout() {
      super.layout()
      let wrap = height(for: bounds.width) > Self.searchHeight
      let width = max(0, bounds.width - (wrap ? 0 : actionsWidth))
      let search = NSRect(
        x: rightToLeft ? bounds.width - width : 0, y: 0, width: width, height: Self.searchHeight)
      if searchRect != search {
        searchRect = search
        needsDisplay = true
      }
      magnifier.place(x: rightToLeft ? search.maxX - 24 : 8, y: 7, width: 16, height: 16)
      let placeholder =
        width < 156 ? String(localized: "Find files") : String(localized: "Find files by name")
      if field.placeholderAttributedString?.string != placeholder {
        field.placeholderAttributedString = NSAttributedString(
          string: placeholder, attributes: [.foregroundColor: NSColor.secondaryLabelColor])
      }
      let fieldHeight = field.intrinsicContentSize.height
      field.place(
        x: search.minX + (rightToLeft ? 6 : 28), y: floor(search.midY - fieldHeight / 2),
        width: width - 34, height: fieldHeight)
      let buttonY = wrap ? Self.searchHeight + 4 : (Self.searchHeight - Self.buttonSize) / 2
      let buttons: [NSButton] = [sort, filters, hiddenButton, reload, folderButton].compactMap {
        $0
      }
      let stride = min(Self.buttonSize + Self.gap, bounds.width / CGFloat(buttons.count))
      for (index, button) in buttons.enumerated() {
        let side = min(Self.buttonSize, stride)
        let trailing = CGFloat(buttons.count - index - 1) * stride
        let start = wrap && index < 3 ? CGFloat(index) * stride : bounds.width - trailing - side
        button.place(
          x: rightToLeft ? bounds.width - start - side : start, y: buttonY, width: side,
          height: side)
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard !searchRect.isEmpty else { return }
      let focused = field.currentEditor() != nil
      let border = NSBezierPath(
        roundedRect: searchRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
      (focused ? NSColor.keyboardFocusIndicatorColor : .separatorColor).setStroke()
      border.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      if hit === magnifier
        || (hit === self && searchRect.contains(convert(point, from: unsafe superview)))
      {
        return field
      }
      return hit
    }
  }

  extension FileTreeControlRow {
    func controlTextDidBeginEditing(_ notification: Notification) { needsDisplay = true }
    func controlTextDidEndEditing(_ notification: Notification) { needsDisplay = true }

    func controlTextDidChange(_ notification: Notification) { model?.filter = field.stringValue }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool
    {
      guard command == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(),
        let model
      else { return false }
      Task { await model.searchNow() }
      return true
    }

    @objc private func toggleFilters() { model?.showsSearchFilters.toggle() }
    @objc private func toggleHidden() { model?.showsHidden.toggle() }
    @objc private func refreshFiles() { refresh?() }
    @objc private func chooseSort(_ item: NSMenuItem) {
      guard let raw = item.representedObject as? String, let order = FileTreeSort(rawValue: raw)
      else { return }
      model?.sort = order
    }
  }
#endif
