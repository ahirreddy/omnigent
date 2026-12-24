import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  // MARK: - macOS Grid

  /// Native columns preserve user widths and selection while matches advance or rows reorder.
  final class DataTableGrid: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = DataGridTable()
    private var data: DataTableRows?
    private var context = NativeViewContext()
    var sort: ((Int) -> Void)?

    init() {
      super.init(frame: .zero)
      hasVerticalScroller = true
      hasHorizontalScroller = true
      table.usesAlternatingRowBackgroundColors = true
      table.allowsMultipleSelection = true
      table.allowsColumnReordering = true
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      table.style = .plain
      table.delegate = self
      table.dataSource = self
      documentView = table
      table.copyText = { [weak self] in
        guard let self, let data else { return nil }
        let selected = selectedIDs(data).sorted()
        return selected.isEmpty ? nil : selected.map(data.table.rowText).joined(separator: "\n")
      }
      table.commands = { [weak self] row, column in
        guard let self, let data, data.shown.indices.contains(row) else { return [] }
        let field = column.flatMap { Int($0.identifier.rawValue) }
        return data.copyCommands(row: data.shown[row], column: field)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ rows: DataTableRows, context: NativeViewContext) {
      let previous = data
      let changed = previous?.table != rows.table || previous?.shown != rows.shown
      let selected = changed ? previous.map(selectedIDs) ?? [] : []
      self.data = rows
      self.context = context
      table.isEnabled = context.isEnabled
      if previous?.table.columns != rows.table.columns { installColumns(rows) }
      updateIndicators(rows.sort)
      if changed {
        table.reloadData()
        if !selected.isEmpty {
          let positions = rows.shown.indices.filter { selected.contains(rows.shown[$0]) }
          table.selectRowIndexes(IndexSet(positions), byExtendingSelection: false)
        }
      } else {
        updateVisibleRows()
      }
      if let match = rows.find.currentMatch, changed || match != previous?.find.currentMatch,
        let index = rows.shown.firstIndex(of: match.row)
      {
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let origin = table.rect(ofRow: index).midY - contentView.bounds.height / 2
        let rect = CGRect(
          origin: CGPoint(x: contentView.bounds.minX, y: origin), size: contentView.bounds.size)
        contentView.scroll(to: contentView.constrainBoundsRect(rect).origin)
        let column = table.column(withIdentifier: .init(String(match.column)))
        if column >= 0 { table.scrollColumnToVisible(column) }
      }
    }

    private func selectedIDs(_ rows: DataTableRows) -> Set<Int> {
      Set(
        table.selectedRowIndexes.compactMap {
          rows.shown.indices.contains($0) ? rows.shown[$0] : nil
        })
    }

    private func installColumns(_ rows: DataTableRows) {
      for old in table.tableColumns { table.removeTableColumn(old) }
      for column in rows.table.columns {
        let field = NSTableColumn(identifier: .init(String(column.id)))
        field.title = rows.header(column)
        field.minWidth = 92
        field.width = max(140, min(320, field.headerCell.cellSize.width + 34))
        field.resizingMask = [.autoresizingMask, .userResizingMask]
        field.headerToolTip = field.title
        table.addTableColumn(field)
      }
    }

    private func updateIndicators(_ order: DataTableQuery.Sort?) {
      for column in table.tableColumns {
        let sorted = order?.column == Int(column.identifier.rawValue)
        let symbol = order?.ascending == true ? "chevron.up" : "chevron.down"
        let image = sorted ? NSImage(systemSymbolName: symbol, accessibilityDescription: nil) : nil
        table.setIndicatorImage(image, in: column)
        column.headerCell.setAccessibilitySortDirection(
          sorted ? (order?.ascending == true ? .ascending : .descending) : .unknown)
      }
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
      guard context.isEnabled, let field = Int(tableColumn.identifier.rawValue) else { return }
      sort?(field)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { data?.shown.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      guard let tableColumn else { return nil }
      let id = NSUserInterfaceItemIdentifier("workspace.table.cell")
      let label =
        (tableView.makeView(withIdentifier: id, owner: self) as? WorkspaceLabel)
        ?? WorkspaceLabel(lines: 1)
      label.identifier = id
      configure(label, column: tableColumn, row: row)
      return label
    }

    private func updateVisibleRows() {
      table.enumerateAvailableRowViews { view, index in
        for column in self.table.tableColumns.indices {
          guard let label = view.view(atColumn: column) as? WorkspaceLabel else { continue }
          self.configure(label, column: self.table.tableColumns[column], row: index)
        }
      }
    }

    private func configure(_ label: WorkspaceLabel, column: NSTableColumn, row: Int) {
      guard let data, data.shown.indices.contains(row), let field = Int(column.identifier.rawValue),
        let metadata = data.table.columns.first(where: { $0.id == field })
      else { return }
      let source = data.shown[row]
      let mark = data.highlight(source, field)
      let number = metadata.type == .number
      label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
      label.alignment = number != context.isRightToLeft ? .right : .left
      label.lineBreakMode = .byTruncatingTail
      label.value = data.table.cell(source, field)
      label.toolTip = label.value
      label.textColor = mark == .current ? .black : .labelColor
      label.wantsLayer = true
      label.layer?.cornerRadius = 3
      label.layer?.backgroundColor = mark.fill.cgColor
    }
  }

  final class DataGridTable: NSTableView {
    var copyText: (() -> String?)?
    var commands: ((Int, NSTableColumn?) -> [WorkspaceCommand])?

    @objc func copy(_ sender: Any?) {
      if let text = copyText?() { Pasteboard.copy(text) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      let point = convert(event.locationInWindow, from: nil)
      let index = column(at: point)
      let column = tableColumns.indices.contains(index) ? tableColumns[index] : nil
      guard let commands = commands?(row(at: point), column), !commands.isEmpty else { return nil }
      let menu = NSMenu()
      for command in commands {
        menu.addItem(
          WorkspaceMenuItem(
            title: command.title, symbol: command.symbol, perform: command.perform))
      }
      return menu
    }
  }
#endif

#if os(iOS)
  // MARK: - iOS Grid

  final class DataTableGrid: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate
  {
    private let geometry = MobileDataTableLayout()
    private var data: DataTableRows?
    private var selected = Set<Int>()
    private var pendingMatch: DataTableFind.Match?
    private var leading = false
    var sort: ((Int) -> Void)?

    init() {
      super.init(frame: .zero, collectionViewLayout: geometry)
      dataSource = self
      delegate = self
      backgroundColor = .systemBackground
      contentInsetAdjustmentBehavior = .never
      register(MobileDataCell.self, forCellWithReuseIdentifier: "field")
      register(DataTableSummary.self, forCellWithReuseIdentifier: "summary")
    }
    required init?(coder: NSCoder) { nil }

    func show(_ rows: DataTableRows, context: NativeViewContext) {
      let previous = data
      let changeLayout =
        previous?.compact != rows.compact || previous?.table.columns != rows.table.columns
      let changed = changeLayout || previous?.shown != rows.shown || previous?.table != rows.table
      leading = leading || changeLayout || geometry.rightToLeft != context.isRightToLeft
      data = rows
      isUserInteractionEnabled = context.isEnabled
      geometry.rightToLeft = context.isRightToLeft
      geometry.compact = rows.compact
      geometry.columnCount = rows.table.columns.count
      geometry.recordCount = rows.shown.count
      let body = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      geometry.headerHeight = max(44, ceil(body.lineHeight) + 16)
      geometry.recordHeight =
        rows.compact
        ? DataTableSummary.height(columns: geometry.columnCount, traits: traitCollection)
        : geometry.headerHeight
      geometry.invalidateLayout()
      if changed {
        selected.formIntersection(rows.shown)
        reloadData()
      } else {
        refreshVisibleRows()
      }
      if let match = rows.find.currentMatch, changed || match != previous?.find.currentMatch {
        selected = [match.row]
        pendingMatch = match
        setNeedsLayout()
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard bounds.width > 0, bounds.height > 0, let data else { return }
      if leading {
        leading = false
        let start = geometry.rightToLeft ? max(0, contentSize.width - bounds.width) : 0
        setContentOffset(CGPoint(x: start, y: bounds.minY), animated: false)
      }
      guard let match = pendingMatch else { return }
      pendingMatch = nil
      guard let row = data.shown.firstIndex(of: match.row),
        let column = data.table.columns.firstIndex(where: { $0.id == match.column })
      else { return }
      let path = geometry.index(record: row, column: column)
      scrollToItem(at: path, at: [.centeredHorizontally, .centeredVertically], animated: false)
      refreshVisibleRows()
    }

    func numberOfSections(in collectionView: UICollectionView) -> Int { 2 }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
      -> Int
    {
      guard let data else { return 0 }
      if section == 0 { return data.compact ? 0 : data.table.columns.count }
      return data.shown.count * (data.compact ? 1 : data.table.columns.count)
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath)
      -> UICollectionViewCell
    {
      let cell = dequeueReusableCell(
        withReuseIdentifier: data?.compact == true ? "summary" : "field", for: index)
      configure(cell, index: index)
      return cell
    }

    private func refreshVisibleRows() {
      for index in indexPathsForVisibleItems {
        if let cell = cellForItem(at: index) { configure(cell, index: index) }
      }
    }

    private func configure(_ cell: UICollectionViewCell, index: IndexPath) {
      guard let data else { return }
      let (record, field) = geometry.address(index)
      if let card = cell as? DataTableSummary, data.shown.indices.contains(record) {
        card.show(data, row: data.shown[record], rtl: geometry.rightToLeft)
      } else if let cell = cell as? MobileDataCell, data.table.columns.indices.contains(field) {
        let column = data.table.columns[field]
        if record < 0 {
          cell.showHeader(data, column: column, rtl: geometry.rightToLeft)
        } else if data.shown.indices.contains(record) {
          let row = data.shown[record]
          cell.show(
            data, row: row, column: column, selected: selected.contains(row),
            rtl: geometry.rightToLeft)
        }
      }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt index: IndexPath) {
      deselectItem(at: index, animated: false)
      guard let data else { return }
      let (record, field) = geometry.address(index)
      if record < 0 {
        sort?(data.table.columns[field].id)
        return
      }
      let row = data.shown[record]
      if data.compact {
        let details = DataTableRecord(data: data, row: row)
        containingController?.present(
          UINavigationController(rootViewController: details), animated: true)
      } else {
        if selected.contains(row) { selected.remove(row) } else { selected.insert(row) }
        refreshVisibleRows()
      }
    }

    func collectionView(
      _ collectionView: UICollectionView,
      contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let data, let index = paths.first, index.section != 0 else { return nil }
      let (record, field) = geometry.address(index)
      guard data.shown.indices.contains(record) else { return nil }
      return data.menu(
        row: data.shown[record], column: data.compact ? nil : data.table.columns[field].id)
    }
  }

  extension DataTableRows {
    func menu(row: Int, column: Int?) -> UIContextMenuConfiguration {
      let commands = copyCommands(row: row, column: column)
      return UIContextMenuConfiguration(actionProvider: { _ in
        UIMenu(
          children: commands.map { command in
            UIAction(
              title: command.title, image: command.symbol.flatMap { UIImage(systemName: $0) }
            ) { _ in
              command.perform()
            }
          })
      })
    }
  }

  private final class MobileDataCell: UICollectionViewCell {
    private let label = WorkspaceLabel(lines: 1)

    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(label)
      isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { nil }

    func showHeader(_ data: DataTableRows, column: DataTableColumn, rtl: Bool) {
      let sorted = column.id == data.sort?.column
      let ascending = data.sort?.ascending == true
      let arrow = sorted ? (ascending ? " ↑" : " ↓") : ""
      label.value = data.header(column) + arrow
      label.font = .preferredFont(forTextStyle: .headline)
      label.textColor = .label
      label.backgroundColor = .clear
      label.textAlignment = rtl ? .right : .left
      accessibilityLabel = data.header(column)
      accessibilityValue = sorted ? (ascending ? "Ascending" : "Descending") : nil
      accessibilityTraits = [.header, .button]
      contentView.backgroundColor = .secondarySystemBackground
    }

    func show(
      _ data: DataTableRows, row: Int, column: DataTableColumn, selected: Bool, rtl: Bool
    ) {
      let highlight = data.highlight(row, column.id)
      label.value = data.table.cell(row, column.id)
      label.textColor = highlight == .current ? .black : .label
      label.textAlignment = (column.type == .number) != rtl ? .right : .left
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      label.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
      label.backgroundColor = highlight.fill
      contentView.backgroundColor = selected ? tintColor.withAlphaComponent(0.15) : .clear
      accessibilityLabel = column.name
      accessibilityValue = label.value
      accessibilityTraits = selected ? [.staticText, .selected] : .staticText
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      label.frame = contentView.bounds.insetBy(dx: 8, dy: 4)
    }
  }

  // MARK: - iOS Layout

  /// Calculates just the visible cells, in both axes. A compact table has one card per record.
  final class MobileDataTableLayout: UICollectionViewLayout {
    var compact = false
    var columnCount = 1
    var recordHeight: CGFloat = 44
    var headerHeight: CGFloat = 44
    var rightToLeft = false

    private var columns: Int { compact ? 1 : max(1, columnCount) }
    private var heading: CGFloat { compact ? 0 : headerHeight }
    private var rowHeight: CGFloat { max(1, recordHeight) }
    var recordCount = 0
    private var rows: Int { recordCount + 1 }

    func address(_ path: IndexPath) -> (record: Int, column: Int) {
      (path.section == 0 ? -1 : path.item / columns, path.item % columns)
    }

    func index(record: Int, column: Int) -> IndexPath {
      IndexPath(item: record * columns + (compact ? 0 : column), section: 1)
    }

    private var fieldWidth: CGFloat {
      let width = collectionView?.bounds.width ?? 0
      return compact ? width : max(160, floor(width / CGFloat(columns)))
    }

    override var collectionViewContentSize: CGSize {
      CGSize(
        width: max(collectionView?.bounds.width ?? 0, fieldWidth * CGFloat(columns)),
        height: heading + CGFloat(max(0, rows - 1)) * rowHeight)
    }

    override func layoutAttributesForElements(in rect: CGRect)
      -> [UICollectionViewLayoutAttributes]
    {
      guard !rect.isNull, !rect.isEmpty, fieldWidth > 0, rows > 0 else { return [] }
      let start = max(0, Int(floor((rect.minY - heading) / rowHeight))) + 1
      let end = min(rows, max(start, Int(ceil((rect.maxY - heading) / rowHeight)) + 1))
      let first = max(0, Int(floor(rect.minX / fieldWidth)))
      let limit = min(columns, Int(ceil(rect.maxX / fieldWidth)))
      guard first < limit else { return [] }
      var items: [UICollectionViewLayoutAttributes] = []
      for position in first..<limit {
        let column = rightToLeft ? columns - 1 - position : position
        if !compact, let header = layoutAttributesForItem(at: IndexPath(item: column, section: 0)) {
          items.append(header)
        }
        for row in min(start, end)..<end {
          if let item = layoutAttributesForItem(at: index(record: row - 1, column: column)) {
            items.append(item)
          }
        }
      }
      return items
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      let position = address(path)
      let index = rightToLeft ? columns - 1 - position.column : position.column
      let header = path.section == 0
      if header && compact { return nil }
      let origin =
        header
        ? max(0, collectionView?.bounds.minY ?? 0)
        : heading + CGFloat(position.record) * rowHeight
      let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
      attributes.frame = CGRect(
        x: CGFloat(index) * fieldWidth, y: origin, width: fieldWidth,
        height: header ? heading : rowHeight)
      attributes.zIndex = header ? 1 : 0
      return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      guard let collectionView else { return true }
      return newBounds.size != collectionView.bounds.size
        || (!compact && newBounds.minY != collectionView.bounds.minY)
    }
  }

  // MARK: - iOS Record List

  private func displayText(_ cell: String) -> String {
    cell.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "\u{2014}" : cell
  }

  /// A compact record shows the first field as its title and the next three as name/value pairs.
  final class DataTableSummary: UICollectionViewCell {
    private static let fieldLimit = 3
    private let title = WorkspaceLabel(style: .heading, lines: 2)
    private let more = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
    private var labels: [(name: WorkspaceLabel, value: WorkspaceLabel)] = []
    private var rightToLeft = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubview(title)
      contentView.addSubview(more)
      isAccessibilityElement = true
      accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { nil }

    static func height(columns: Int, traits: UITraitCollection) -> CGFloat {
      let heading = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
      let caption = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
      let field = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits)
      let count = min(fieldLimit, max(0, columns - 1))
      return 20 + ceil(heading.lineHeight) * 2 + CGFloat(count) * (ceil(field.lineHeight) + 3)
        + (columns > count + 1 ? ceil(caption.lineHeight) + 3 : 0)
    }

    func show(_ data: DataTableRows, row: Int, rtl: Bool) {
      rightToLeft = rtl
      title.value = displayText(data.table.cell(row, 0))
      title.textAlignment = rtl ? .right : .left
      let columns = data.table.columns.dropFirst().prefix(Self.fieldLimit)
      while labels.count < columns.count {
        let name = WorkspaceLabel(secondary: true, lines: 1)
        let value = WorkspaceLabel(lines: 1)
        name.font = .preferredFont(forTextStyle: .subheadline)
        value.font = name.font
        labels.append((name, value))
        contentView.addSubview(name)
        contentView.addSubview(value)
      }
      var text = [title.value]
      for (index, pair) in labels.enumerated() {
        pair.name.isHidden = index >= columns.count
        pair.value.isHidden = pair.name.isHidden
        guard !pair.name.isHidden else { continue }
        let column = data.table.columns[index + 1]
        let cell = data.table.cell(row, column.id)
        pair.name.value = column.name
        pair.value.value = displayText(cell)
        pair.value.textColor = cell == pair.value.value ? .label : .tertiaryLabel
        pair.name.textAlignment = rtl ? .right : .left
        pair.value.textAlignment = rtl ? .left : .right
        text.append("\(column.name), \(pair.value.value)")
      }
      let extra = data.table.columns.count - columns.count - 1
      more.value = extra > 0 ? "\(extra.formatted()) more \(extra == 1 ? "field" : "fields")" : ""
      if extra > 0 { text.append(more.value) }
      contentView.backgroundColor =
        data.find.currentMatch?.row == row
        ? tintColor.withAlphaComponent(0.15) : .clear
      accessibilityLabel = text.joined(separator: ", ")
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = max(1, contentView.bounds.width - 32)
      let heading = min(2 * ceil(title.font.lineHeight), title.height(for: width))
      title.place(x: 16, y: 10, width: width, height: heading)
      var top = 13 + heading
      for (name, value) in labels where !name.isHidden {
        let columnWidth = min(width * 0.5, name.intrinsicContentSize.width)
        let height = ceil(name.font.lineHeight)
        name.place(
          x: rightToLeft ? 16 + width - columnWidth : 16, y: top, width: columnWidth,
          height: height)
        value.place(
          x: rightToLeft ? 16 : 28 + columnWidth, y: top, width: width - columnWidth - 12,
          height: height)
        top += height + 3
      }
      more.place(x: 16, y: top, width: width, height: ceil(more.font.lineHeight))
    }
  }

  final class DataTableRecord: UITableViewController {
    private let data: DataTableRows
    private let row: Int

    init(data: DataTableRows, row: Int) {
      self.data = data
      self.row = row
      super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
      super.viewDidLoad()
      title = "Row \((row + 1).formatted())"
      navigationItem.largeTitleDisplayMode = .never
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        systemItem: .done,
        primaryAction: UIAction { [weak self] _ in
          self?.dismiss(animated: true)
        })
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        primaryAction: UIAction(
          title: "Copy Row", image: UIImage(systemName: "doc.on.doc")
        ) { [weak self] _ in
          guard let self else { return }
          Pasteboard.copy(data.table.rowText(row))
        })
      tableView.register(RecordField.self, forCellReuseIdentifier: "field")
      tableView.allowsSelection = false
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      data.table.columns.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let cell = tableView.dequeueReusableCell(withIdentifier: "field", for: path)
      let field = data.table.columns[path.row]
      (cell as? RecordField)?.show(field, text: data.table.cell(row, field.id))
      return cell
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      data.menu(row: row, column: data.table.columns[path.row].id)
    }
  }

  private final class RecordField: UITableViewCell {
    private let name = WorkspaceLabel(style: .small, secondary: true)
    private let icon = UIImageView()
    private let value = UITextView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      value.font = .preferredFont(forTextStyle: .body)
      value.adjustsFontForContentSizeCategory = true
      value.textContainerInset = .zero
      value.textContainer.lineFragmentPadding = 0
      value.isEditable = false
      value.isSelectable = true
      value.isScrollEnabled = false
      value.backgroundColor = .clear
      icon.contentMode = .scaleAspectFit
      for child in [icon, name, value] as [UIView] {
        contentView.addSubview(child)
        child.translatesAutoresizingMaskIntoConstraints = false
      }
      let guide = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
        icon.topAnchor.constraint(equalTo: guide.topAnchor),
        icon.widthAnchor.constraint(equalToConstant: 20),
        icon.heightAnchor.constraint(equalToConstant: 20),
        name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
        name.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        name.topAnchor.constraint(equalTo: guide.topAnchor),
        value.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 4),
        value.leadingAnchor.constraint(equalTo: name.leadingAnchor),
        value.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
        value.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
      ])
    }
    required init?(coder: NSCoder) { nil }

    func show(_ field: DataTableColumn, text: String) {
      name.value = field.name
      icon.image = UIImage(systemName: field.type.symbol)
      value.text = displayText(text)
      value.textColor = value.text == text ? .label : .tertiaryLabel
    }
  }
#endif
