#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// One table inside the grouped form. Its outer document owns scrolling.
  struct MacSessionChangedFiles: NativeControlConfiguration {
    let files: [SectionReading.ChangedFile]

    typealias Coordinator = Void
    typealias Control = MacSessionFileTable
    func makeControl(context: Context) -> MacSessionFileTable { MacSessionFileTable() }

    func refresh(_ view: MacSessionFileTable, context: Context) {
      view.show(files)
    }

    func measure(
      _ proposal: ControlSizeLimit, control nsView: MacSessionFileTable, context: Context
    )
      -> CGSize?
    {
      CGSize(width: proposal.width ?? 0, height: nsView.rowHeight * CGFloat(files.count))
    }
  }

  final class MacSessionFileTable: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    private var files: [SectionReading.ChangedFile] = []
    private static let columnID = NSUserInterfaceItemIdentifier("file")
    private static let cellID = NSUserInterfaceItemIdentifier("session-file")

    override init(frame: NSRect) {
      super.init(frame: frame)
      headerView = nil
      style = .plain
      intercellSpacing = .zero
      rowHeight = ceil(NSFont.preferredFont(forTextStyle: .body).pointSize) + 16
      backgroundColor = .clear
      selectionHighlightStyle = .none
      gridStyleMask = .solidHorizontalGridLineMask
      gridColor = .separatorColor
      let column = NSTableColumn(identifier: Self.columnID)
      column.minWidth = 0
      addTableColumn(column)
      columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      delegate = self
      dataSource = self
      setAccessibilityLabel("Changed Files")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ files: [SectionReading.ChangedFile]) {
      guard self.files != files else { return }
      self.files = files
      reloadData()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { files.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      guard files.indices.contains(row) else { return nil }
      let cell =
        makeView(withIdentifier: Self.cellID, owner: self) as? MacSessionFileCell
        ?? MacSessionFileCell()
      cell.identifier = Self.cellID
      cell.show(files[row])
      return cell
    }
  }

  final class MacSessionFileCell: NSTableCellView {
    private let status = NSTextField(labelWithString: "")
    private let name = NSTextField(labelWithString: "")
    private let folder = NSTextField(labelWithString: "")
    private var file: SectionReading.ChangedFile?

    override init(frame: NSRect) {
      super.init(frame: frame)
      status.alignment = .center
      status.font = .monospacedSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .bold)
      name.font = .preferredFont(forTextStyle: .body)
      folder.font = .preferredFont(forTextStyle: .caption1)
      folder.textColor = .tertiaryLabelColor
      name.lineBreakMode = .byTruncatingTail
      folder.lineBreakMode = .byTruncatingHead
      for label in [status, name, folder] {
        label.maximumNumberOfLines = 1
        label.setAccessibilityElement(false)
        addSubview(label)
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      let action = NSAccessibilityCustomAction(name: "Copy Path") { [weak self] in
        self?.copyPath() ?? false
      }
      setAccessibilityCustomActions([action])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ file: SectionReading.ChangedFile) {
      guard self.file != file else { return }
      self.file = file
      let url = URL(filePath: file.path)
      status.stringValue = file.letter
      name.stringValue = url.lastPathComponent
      folder.stringValue = url.deletingLastPathComponent().relativePath
      switch file.letter {
      case "A": status.textColor = .systemGreen
      case "D": status.textColor = .systemRed
      case "R": status.textColor = .systemPurple
      default: status.textColor = .systemOrange
      }
      toolTip = file.path
      setAccessibilityLabel("\(file.path), \(file.status)")
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let gap = Theme.Spacing.small
      let nameStart = 14 + gap
      let space = max(0, bounds.width - nameStart - gap)
      let nameWidth = min(
        name.intrinsicContentSize.width, max(0.6 * space, space - folder.intrinsicContentSize.width)
      )
      func place(_ field: NSTextField, position: CGFloat, width: CGFloat) {
        let height = ceil(field.intrinsicContentSize.height)
        field.frame = CGRect(
          x: userInterfaceLayoutDirection == .rightToLeft
            ? bounds.width - position - width : position,
          y: floor((bounds.height - height) / 2), width: width, height: height)
      }
      place(status, position: 0, width: 14)
      place(name, position: nameStart, width: nameWidth)
      place(folder, position: nameStart + nameWidth + gap, width: space - nameWidth)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      // The row owns its Copy Path menu, including secondary clicks over its labels.
      super.hitTest(point) == nil ? nil : self
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard let file else { return nil }
      let menu = NSMenu()
      let item = menu.addItem(
        withTitle: "Copy Path", action: #selector(copyMenuPath(_:)), keyEquivalent: "")
      item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
      item.representedObject = file.path
      item.target = self
      return menu
    }

    @objc private func copyMenuPath(_ sender: NSMenuItem) {
      if let path = sender.representedObject as? String { Pasteboard.copy(path) }
    }

    private func copyPath() -> Bool {
      guard let file else { return false }
      return Pasteboard.write(file.path)
    }
  }
#endif
