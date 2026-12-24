#if os(macOS)
  import AppKit
  import OmnigentCoreFFI
  import OmnigentPlatform

  // MARK: - Table

  struct MacFileTreeTable {
    let model: FileTreeModel
    let source: any WorkspaceDataSource
    let actions: WorkspaceActions
    let openFile: ((WorkspaceEntry) -> Void)?

    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
      let table = FileTreeTableView()
      private let entryID = NSUserInterfaceItemIdentifier("file-tree-entry")
      private let statusID = NSUserInterfaceItemIdentifier("file-tree-status")
      private var rows: [FileTreeModel.Row] = []
      private var tree: MacFileTreeTable?
      private var updating = false

      lazy var scroll: NSScrollView = {
        table.style = .plain
        table.backgroundColor = .clear
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = 30
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: entryID)
        column.minWidth = 0
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.action = #selector(clickedRow)
        table.setAccessibilityLabel("Files")
        table.setAccessibilityIdentifier("workspace.tree")
        table.onKey = { [weak self] code in self?.handleKey(code) ?? false }
        table.pathMenu = { [weak self] row in self?.menu(at: row) }
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        scroll.documentView = table
        return scroll
      }()

      func update(_ tree: MacFileTreeTable) {
        updating = true
        defer { updating = false }
        self.tree = tree
        let newRows = tree.model.rows
        let countChanged = rows.count != newRows.count
        rows = newRows
        if countChanged { table.noteNumberOfRowsChanged() }
        var replaced = IndexSet()
        table.enumerateAvailableRowViews { rowView, index in
          guard self.rows.indices.contains(index) else { return }
          let row = self.rows[index]
          let view = rowView.view(atColumn: 0)
          if let entry = row.entry, let cell = view as? MacFileTreeCell {
            self.configure(cell, entry: entry, row: row)
          } else if row.entry == nil, let cell = view as? FileTreeStatusCell {
            self.configure(cell, row: row)
          } else {
            replaced.insert(index)
          }
        }
        if !replaced.isEmpty {
          table.reloadData(forRowIndexes: replaced, columnIndexes: IndexSet(integer: 0))
        }
        let selected = table.selectedRow
        if (rows.indices.contains(selected) ? rows[selected].id : nil) != tree.model.selection {
          if let id = tree.model.selection, let index = rows.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
          } else {
            table.deselectAll(nil)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        rows.indices.contains(row) && rows[row].entry != nil
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int)
        -> NSView?
      {
        guard rows.indices.contains(index) else { return nil }
        let row = rows[index]
        if let entry = row.entry {
          let cell =
            tableView.makeView(withIdentifier: entryID, owner: self) as? MacFileTreeCell
            ?? MacFileTreeCell()
          cell.identifier = entryID
          configure(cell, entry: entry, row: row)
          return cell
        }
        let cell =
          tableView.makeView(withIdentifier: statusID, owner: self) as? FileTreeStatusCell
          ?? FileTreeStatusCell()
        cell.identifier = statusID
        configure(cell, row: row)
        return cell
      }

      private func configure(_ cell: MacFileTreeCell, entry: WorkspaceEntry, row: FileTreeModel.Row)
      {
        cell.open = { [weak self] entry in self?.activate(entry) }
        cell.toggle = { [weak self] path in
          guard let model = self?.tree?.model else { return }
          Task { await model.toggle(path) }
        }
        cell.show(entry, row: row, download: tree?.actions.download)
      }

      private func configure(_ cell: FileTreeStatusCell, row: FileTreeModel.Row) {
        if let model = tree?.model { cell.show(row, model: model) }
      }

      func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updating else { return }
        let index = table.selectedRow
        tree?.model.selection = rows.indices.contains(index) ? rows[index].entry?.path : nil
      }

      @objc private func clickedRow() {
        let index = table.clickedRow
        if rows.indices.contains(index), let entry = rows[index].entry { activate(entry) }
      }

      private func activate(_ entry: WorkspaceEntry) {
        guard let tree else { return }
        tree.model.selection = entry.path
        Task { await tree.model.activate(entry, openFile: tree.openFile) }
      }

      private func handleKey(_ code: UInt16) -> Bool {
        guard let tree else { return false }
        switch code {
        case 125: tree.model.moveSelection(by: 1)
        case 126: tree.model.moveSelection(by: -1)
        case 124: Task { await tree.model.stepIn() }
        case 123: tree.model.stepOut()
        case 36, 76:
          if let entry = tree.model.selectedEntry { activate(entry) }
        default: return false
        }
        return true
      }

      private func menu(at index: Int) -> NSMenu? {
        guard let tree, rows.indices.contains(index), let entry = rows[index].entry else {
          return nil
        }
        return PathMenu(entry: entry, model: tree.model, source: tree.source, actions: tree.actions)
          .macMenu
      }
    }
  }

  final class FileTreeTableView: WorkspacePathTableView {
    var onKey: ((UInt16) -> Bool)?
    override func keyDown(with event: NSEvent) {
      if event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
        onKey?(event.keyCode) == true
      {
        return
      }
      super.keyDown(with: event)
    }
  }

  // MARK: - Row Cell

  final class MacFileTreeCell: NSTableCellView {
    private(set) var disclosure: NSButton?
    private(set) var downloadButton: NSButton?
    private let icon = NSImageView()
    private let name = NSTextFieldCell(textCell: "")
    private var nameFrame = NSRect.zero
    private let detail = NSTextFieldCell(textCell: "")
    private var detailFrame = NSRect.zero
    private(set) var row: FileTreeModel.Row?
    var open: ((WorkspaceEntry) -> Void)?
    var toggle: ((String) -> Void)?
    private var download: ((String) -> Void)?
    private var iconSymbol: String?
    private var showsMatchStyle = false
    private var expandedFolder = false
    private var disclosureTitle: String?

    override init(frame: NSRect) {
      super.init(frame: frame)
      icon.setAccessibilityElement(false)
      addSubview(icon)
      name.font = WorkspaceTextStyle.body.font
      name.textColor = .labelColor
      detail.textColor = .secondaryLabelColor
      for label in [name, detail] {
        label.isBordered = false
        label.drawsBackground = false
        label.usesSingleLineMode = true
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func makeButton(action: Selector) -> NSButton {
      let button = NSButton()
      button.title = ""
      button.isBordered = false
      button.imagePosition = .imageOnly
      button.target = self
      button.action = action
      addSubview(button)
      return button
    }

    func show(_ entry: WorkspaceEntry, row: FileTreeModel.Row, download: ((String) -> Void)?) {
      self.download = download
      let showsDownload = download != nil && !entry.kind.isDirectory
      let downloadChanged = (downloadButton?.isHidden == false) != showsDownload
      guard self.row != row || downloadChanged else { return }
      let oldRow = self.row
      self.row = row
      updateDownload(entry, visible: showsDownload, changed: downloadChanged)
      let isMatch: Bool
      let expanded: Bool
      if case .entry(_, let isExpanded) = row.content {
        isMatch = false
        expanded = isExpanded
      } else {
        isMatch = true
        expanded = false
      }
      let styleChanged = oldRow == nil || showsMatchStyle != isMatch
      if styleChanged {
        updateTextStyle(isMatch: isMatch)
      }
      name.stringValue = entry.name
      if isMatch {
        detail.stringValue = row.directory
      } else if oldRow?.entry?.size != entry.size || oldRow?.entry?.kind != entry.kind
        || styleChanged
      {
        detail.stringValue = row.sizeLabel ?? ""
      }
      updateIcon(entry, expanded: expanded)
      updateDisclosure(
        entry, isMatch: isMatch, expanded: expanded,
        downloadChanged: oldRow == nil || downloadChanged)
      setAccessibilityIdentifier("workspace.tree.row." + entry.path)
      setAccessibilityLabel(entry.name)
      let value = [
        detail.stringValue,
        disclosure?.isHidden == false ? (expanded ? "Expanded" : "Collapsed") : "",
      ]
      .filter { !$0.isEmpty }.joined(separator: ", ")
      setAccessibilityValue(value)
      needsDisplay = true
      needsLayout = true
    }

    private func updateDownload(_ entry: WorkspaceEntry, visible: Bool, changed: Bool) {
      if visible, downloadButton == nil {
        let button = makeButton(action: #selector(downloadFile))
        button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        downloadButton = button
      }
      if changed { downloadButton?.isHidden = !visible }
      if visible, let downloadButton {
        downloadButton.toolTip = "Download " + entry.name
        downloadButton.setAccessibilityLabel("Download " + entry.name)
        downloadButton.setAccessibilityIdentifier("workspace.row.download." + entry.path)
      }
    }

    private func updateIcon(_ entry: WorkspaceEntry, expanded: Bool) {
      let symbol = entry.treeSymbol(expanded: expanded)
      guard symbol != iconSymbol else { return }
      iconSymbol = symbol
      icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      icon.contentTintColor = .secondaryLabelColor
    }

    private func updateDisclosure(
      _ entry: WorkspaceEntry, isMatch: Bool, expanded: Bool, downloadChanged: Bool
    ) {
      let showsFolder = entry.kind.isDirectory && !isMatch
      let wasHidden = disclosure?.isHidden != false
      if showsFolder, disclosure == nil {
        let button = makeButton(action: #selector(toggleFolder))
        button.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        disclosure = button
      }
      if wasHidden == showsFolder { disclosure?.isHidden = !showsFolder }
      if showsFolder, wasHidden || expandedFolder != expanded {
        expandedFolder = expanded
        disclosure?.image = NSImage(
          systemSymbolName: expanded ? "chevron.down" : "chevron.forward",
          accessibilityDescription: nil)
      }
      let title = showsFolder ? (expanded ? "Collapse " : "Expand ") + entry.name : nil
      if title != disclosureTitle || downloadChanged {
        disclosureTitle = title
        disclosure?.setAccessibilityLabel(title)
        setActions(disclosureTitle: title)
      }
    }

    private func updateTextStyle(isMatch: Bool) {
      showsMatchStyle = isMatch
      name.lineBreakMode = isMatch ? .byTruncatingTail : .byTruncatingMiddle
      detail.font =
        isMatch ? .systemFont(ofSize: 10) : .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
      detail.alignment = isMatch ? .natural : .right
      detail.lineBreakMode = isMatch ? .byTruncatingHead : .byClipping
    }

    private func setActions(disclosureTitle: String?) {
      var actions: [NSAccessibilityCustomAction] = []
      if let disclosureTitle {
        actions.append(
          NSAccessibilityCustomAction(name: disclosureTitle) { [weak self] in
            guard let self else { return false }
            toggleFolder()
            return true
          })
      }
      if downloadButton?.isHidden == false {
        actions.append(
          NSAccessibilityCustomAction(name: "Download") { [weak self] in
            guard let self else { return false }
            downloadFile()
            return true
          })
      }
      setAccessibilityCustomActions(actions)
    }

    override func accessibilityPerformPress() -> Bool {
      guard let entry = row?.entry, let open else { return false }
      open(entry)
      return true
    }

    @objc private func toggleFolder() {
      if let path = row?.entry?.path { toggle?(path) }
    }

    @objc private func downloadFile() {
      if let entry = row?.entry, !entry.kind.isDirectory { download?(entry.path) }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
      didSet {
        name.backgroundStyle = backgroundStyle
        detail.backgroundStyle = backgroundStyle
        needsDisplay = true
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      if nameFrame.intersects(dirtyRect) { name.drawInterior(withFrame: nameFrame, in: self) }
      if detailFrame.intersects(dirtyRect) { detail.drawInterior(withFrame: detailFrame, in: self) }
    }

    override func layout() {
      super.layout()
      guard let row else { return }
      func frame(leading: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(
          x: userInterfaceLayoutDirection == .rightToLeft
            ? bounds.width - leading - width : leading,
          y: floor((bounds.height - height) / 2), width: max(0, width), height: height)
      }
      let indent = min(CGFloat(row.depth) * 14 + 12, max(12, bounds.width - 80))
      disclosure?.frame = frame(leading: indent, width: 16, height: 24)
      icon.frame = frame(leading: indent + 20, width: 16, height: 16)
      let leading = indent + 40
      let end = bounds.width - (downloadButton?.isHidden == false ? 28 : 10)
      downloadButton?.frame = frame(leading: bounds.width - 22, width: 20, height: 20)
      let available = max(0, end - leading)
      let measured = ceil(detail.cellSize.width)
      if case .match = row.content {
        let title = min(available, ceil(name.cellSize.width))
        nameFrame = frame(leading: leading, width: title, height: 18)
        detailFrame = frame(leading: leading + title + 4, width: available - title - 4, height: 15)
      } else {
        let detailWidth = min(measured, available)
        nameFrame = frame(leading: leading, width: available - detailWidth - 4, height: 18)
        detailFrame = frame(leading: end - detailWidth, width: detailWidth, height: 15)
      }
    }
  }

  // MARK: - Controls

  final class FileTreeControlRow: NSView, NSTextFieldDelegate, NSMenuDelegate {
    private let field = NSTextField()
    private let magnifier = NativeIcon()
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

  // MARK: - Status Cell

  final class FileTreeStatusCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()
    private let button = NSButton()
    private var labelWidth: CGFloat = 0
    private var buttonWidth: CGFloat = 0
    private var indentation: CGFloat = 8
    private var status: FileTreeStatus?
    private var directory = ""
    private weak var model: FileTreeModel?

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      spinner.style = .spinning
      spinner.controlSize = .mini
      spinner.isDisplayedWhenStopped = false
      icon.contentTintColor = .systemOrange
      icon.setAccessibilityElement(false)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
      label.textColor = .secondaryLabelColor
      label.lineBreakMode = .byTruncatingTail
      button.isBordered = false
      button.controlSize = .small
      button.contentTintColor = .controlAccentColor
      button.target = self
      button.action = #selector(activateStatus)
      for item in [spinner, icon, label, button] { addSubview(item) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ row: FileTreeModel.Row, model: FileTreeModel) {
      self.model = model
      directory = row.directory
      let inset = CGFloat(row.depth) * 14 + 8
      if indentation != inset {
        indentation = inset
        needsLayout = true
      }
      guard let next = FileTreeStatus(row.content), status != next else { return }
      status = next
      label.stringValue = next.text
      label.isHidden = next.text.isEmpty
      icon.image = next.symbol.flatMap {
        NSImage(systemSymbolName: $0, accessibilityDescription: nil)
      }
      icon.isHidden = next.symbol == nil
      spinner.isHidden = !next.loading
      if next.loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
      button.title = next.action?.title ?? ""
      button.isHidden = next.action == nil
      toolTip = next.text.isEmpty ? nil : next.text
      labelWidth = ceil(label.intrinsicContentSize.width)
      buttonWidth = ceil(button.intrinsicContentSize.width)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      var leading = min(indentation, max(8, bounds.width - 55))
      func place(_ item: NSView, width: CGFloat, height: CGFloat) {
        guard !item.isHidden else { return }
        let origin =
          userInterfaceLayoutDirection == .rightToLeft ? bounds.width - leading - width : leading
        item.frame = CGRect(
          x: origin, y: floor((bounds.height - height) / 2), width: width, height: height)
        leading += width + 5
      }
      place(spinner, width: 12, height: 12)
      place(icon, width: 14, height: 14)
      let reserved = button.isHidden ? 0 : buttonWidth + 5
      place(
        label, width: min(labelWidth, max(0, bounds.width - leading - reserved - 5)), height: 18)
      place(button, width: buttonWidth, height: 20)
    }

    @objc private func activateStatus() {
      guard let action = status?.action, let model else { return }
      let path = directory
      Task { await action.perform(in: path, model: model) }
    }
  }
#endif
