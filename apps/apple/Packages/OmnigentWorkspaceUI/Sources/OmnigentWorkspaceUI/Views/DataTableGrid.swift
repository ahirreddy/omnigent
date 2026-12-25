import OmnigentPlatform

#if os(macOS)
  import AppKit

  final class DataTableGrid: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = DataGridTable()
    private var data: DataTableRows?, context = NativeViewContext()
    var sort: ((Int) -> Void)?
    init() {
      super.init(frame: .zero)
      (hasVerticalScroller, hasHorizontalScroller, documentView, table.usesAlternatingRowBackgroundColors,
        table.allowsMultipleSelection, table.allowsColumnReordering, table.style, table.columnAutoresizingStyle,
        table.delegate, table.dataSource) = (true, true, table, true, true, true, .plain, .uniformColumnAutoresizingStyle, self, self)
      table.copyText = { [weak self] in
        guard let self, let data else { return nil }
        let selected = selectedIDs(data).sorted()
        return selected.isEmpty ? nil : selected.map(data.table.rowText).joined(separator: "\n")
      }
      table.commands = { [weak self] row, column in
        guard let self, let data, data.shown.indices.contains(row) else { return [] }
        return data.copyCommands(row: data.shown[row], column: column.flatMap { Int($0.identifier.rawValue) })
      }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    func focusTable() { unsafe window?.makeFirstResponder(table) }
    func show(_ rows: DataTableRows, context: NativeViewContext) {
      let previous = data, changed = previous?.table != rows.table || previous?.shown != rows.shown
      let selected = changed ? previous.map(selectedIDs) ?? [] : []
      (data, self.context, table.isEnabled) = (rows, context, context.isEnabled)
      if previous?.table.columns != rows.table.columns { installColumns(rows) }
      updateIndicators(rows.sort)
      if changed {
        table.reloadData()
        if !selected.isEmpty { table.selectRowIndexes(IndexSet(rows.shown.indices.filter { selected.contains(rows.shown[$0]) }), byExtendingSelection: false) }
      } else { updateVisibleRows() }
      if let match = rows.find.currentMatch, changed || match != previous?.find.currentMatch, let index = rows.shown.firstIndex(of: match.row) {
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let origin = table.rect(ofRow: index).midY - contentView.bounds.height / 2
        contentView.scroll(to: contentView.constrainBoundsRect(CGRect(origin: CGPoint(x: contentView.bounds.minX, y: origin), size: contentView.bounds.size)).origin)
        let column = table.column(withIdentifier: .init(String(match.column)))
        if column >= 0 { table.scrollColumnToVisible(column) }
      }
    }
    private func selectedIDs(_ rows: DataTableRows) -> Set<Int> { Set(table.selectedRowIndexes.compactMap { rows.shown.indices.contains($0) ? rows.shown[$0] : nil }) }
    private func installColumns(_ rows: DataTableRows) {
      for old in table.tableColumns { table.removeTableColumn(old) }
      for column in rows.table.columns {
        let field = NSTableColumn(identifier: .init(String(column.id)))
        (field.title, field.minWidth, field.headerToolTip, field.resizingMask) = (rows.header(column), 92, rows.header(column), [.autoresizingMask, .userResizingMask])
        field.width = max(140, min(320, field.headerCell.cellSize.width + 34))
        table.addTableColumn(field)
      }
    }
    private func updateIndicators(_ order: DataTableQuery.Sort?) {
      for column in table.tableColumns {
        let sorted = order?.column == Int(column.identifier.rawValue), symbol = order?.ascending == true ? "chevron.up" : "chevron.down"
        table.setIndicatorImage(sorted ? NSImage(systemSymbolName: symbol, accessibilityDescription: nil) : nil, in: column)
        column.headerCell.setAccessibilitySortDirection(sorted ? (order?.ascending == true ? .ascending : .descending) : .unknown)
      }
    }
    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) { if context.isEnabled, let field = Int(tableColumn.identifier.rawValue) { sort?(field) } }
    func numberOfRows(in tableView: NSTableView) -> Int { data?.shown.count ?? 0 }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
      guard let tableColumn else { return nil }
      let id = NSUserInterfaceItemIdentifier("workspace.table.cell")
      let label = tableView.makeView(withIdentifier: id, owner: self) as? WorkspaceLabel ?? WorkspaceLabel(lines: 1)
      label.identifier = id
      configure(label, column: tableColumn, row: row)
      return label
    }
    private func updateVisibleRows() {
      table.enumerateAvailableRowViews { view, index in
        for column in self.table.tableColumns.indices {
          if let label = view.view(atColumn: column) as? WorkspaceLabel { self.configure(label, column: self.table.tableColumns[column], row: index) }
        }
      }
    }
    private func configure(_ label: WorkspaceLabel, column: NSTableColumn, row: Int) {
      guard let data, data.shown.indices.contains(row), let field = Int(column.identifier.rawValue),
        let metadata = data.table.columns.first(where: { $0.id == field }) else { return }
      let source = data.shown[row], current = data.isCurrentMatch(source, field)
      (label.font, label.alignment, label.lineBreakMode, label.value, label.textColor) = (
        .monospacedDigit(size: NSFont.systemFontSize), (metadata.type == .number) != context.isRightToLeft ? .right : .left,
        .byTruncatingTail, data.table.cell(source, field), current ? .black : .primaryLabel)
      label.setToolTip(label.value)
      label.setSurface(background: data.highlightFill(source, field), cornerRadius: 3)
    }
  }
  final class DataGridTable: NSTableView {
    var copyText: (() -> String?)?, commands: ((Int, NSTableColumn?) -> [WorkspaceCommand])?
    @objc func copy(_ sender: Any?) { if let text = copyText?() { Pasteboard.copy(text) } }
    override func menu(for event: NSEvent) -> NSMenu? {
      let point = convert(event.locationInWindow, from: nil), index = column(at: point)
      let column = tableColumns.indices.contains(index) ? tableColumns[index] : nil
      guard let commands = commands?(row(at: point), column), !commands.isEmpty else { return nil }
      return NativeMenu.makeNSMenu(commands)
    }
  }
#else
  import UIKit

  final class DataTableGrid: UICollectionView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let geometry = MobileDataTableLayout()
    private var data: DataTableRows?, selected = Set<Int>(), pendingMatch: DataTableFind.Match?, leading = false
    var sort: ((Int) -> Void)?
    init() {
      super.init(frame: .zero, collectionViewLayout: geometry)
      (dataSource, delegate, backgroundColor, contentInsetAdjustmentBehavior) = (self, self, .systemBackground, .never)
      register(MobileDataCell.self, forCellWithReuseIdentifier: "field")
      register(DataTableSummary.self, forCellWithReuseIdentifier: "summary")
    }
    required init?(coder: NSCoder) { nil }
    func focusTable() {}
    func show(_ rows: DataTableRows, context: NativeViewContext) {
      let previous = data, changeLayout = previous?.compact != rows.compact || previous?.table.columns != rows.table.columns
      let changed = changeLayout || previous?.shown != rows.shown || previous?.table != rows.table
      leading = leading || changeLayout || geometry.rightToLeft != context.isRightToLeft
      (data, isUserInteractionEnabled, geometry.rightToLeft, geometry.compact, geometry.columnCount, geometry.recordCount) = (
        rows, context.isEnabled, context.isRightToLeft, rows.compact, rows.table.columns.count, rows.shown.count)
      geometry.headerHeight = max(44, ceil(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection).lineHeight) + 16)
      geometry.recordHeight = rows.compact ? DataTableSummary.height(columns: geometry.columnCount, traits: traitCollection) : geometry.headerHeight
      geometry.invalidateLayout()
      if changed {
        selected.formIntersection(rows.shown)
        reloadData()
      } else { refreshVisibleRows() }
      if let match = rows.find.currentMatch, changed || match != previous?.find.currentMatch {
        (selected, pendingMatch) = ([match.row], match)
        setNeedsLayout()
      }
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      guard bounds.width > 0, bounds.height > 0, let data else { return }
      if leading {
        leading = false
        setContentOffset(CGPoint(x: geometry.rightToLeft ? max(0, contentSize.width - bounds.width) : 0, y: bounds.minY), animated: false)
      }
      guard let match = pendingMatch else { return }
      pendingMatch = nil
      guard let row = data.shown.firstIndex(of: match.row), let column = data.table.columns.firstIndex(where: { $0.id == match.column }) else { return }
      scrollToItem(at: geometry.index(record: row, column: column), at: [.centeredHorizontally, .centeredVertically], animated: false)
      refreshVisibleRows()
    }
    func numberOfSections(in collectionView: UICollectionView) -> Int { 2 }
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
      guard let data else { return 0 }
      return section == 0 ? (data.compact ? 0 : data.table.columns.count) : data.shown.count * (data.compact ? 1 : data.table.columns.count)
    }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt index: IndexPath) -> UICollectionViewCell {
      let cell = dequeueReusableCell(withReuseIdentifier: data?.compact == true ? "summary" : "field", for: index)
      configure(cell, index: index)
      return cell
    }
    private func refreshVisibleRows() {
      for index in indexPathsForVisibleItems { if let cell = cellForItem(at: index) { configure(cell, index: index) } }
    }
    private func configure(_ cell: UICollectionViewCell, index: IndexPath) {
      guard let data else { return }
      let (record, field) = geometry.address(index)
      if let card = cell as? DataTableSummary, data.shown.indices.contains(record) {
        card.show(data, row: data.shown[record], rtl: geometry.rightToLeft)
      } else if let cell = cell as? MobileDataCell, data.table.columns.indices.contains(field) {
        let column = data.table.columns[field]
        if record < 0 { cell.showHeader(data, column: column, rtl: geometry.rightToLeft) }
        else if data.shown.indices.contains(record) {
          let row = data.shown[record]
          cell.show(data, row: row, column: column, selected: selected.contains(row), rtl: geometry.rightToLeft)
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
      if data.compact { containingController?.present(UINavigationController(rootViewController: DataTableRecord(data: data, row: row)), animated: true) }
      else {
        if !selected.insert(row).inserted { selected.remove(row) }
        refreshVisibleRows()
      }
    }
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
      guard let data, let index = paths.first, index.section != 0 else { return nil }
      let (record, field) = geometry.address(index)
      guard data.shown.indices.contains(record) else { return nil }
      return data.menu(row: data.shown[record], column: data.compact ? nil : data.table.columns[field].id)
    }
  }
  extension DataTableRows {
    func menu(row: Int, column: Int?) -> UIContextMenuConfiguration {
      let commands = copyCommands(row: row, column: column)
      return UIContextMenuConfiguration(actionProvider: { _ in NativeMenu.makeUIMenu(commands) })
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
      let (sorted, ascending) = (column.id == data.sort?.column, data.sort?.ascending == true)
      (label.value, label.font, label.textColor, label.backgroundColor, label.textAlignment, accessibilityLabel, accessibilityValue, accessibilityTraits, contentView.backgroundColor) = (
        data.header(column) + (sorted ? (ascending ? " ↑" : " ↓") : ""), .preferredFont(forTextStyle: .headline), .label, .clear, rtl ? .right : .left,
        data.header(column), sorted ? (ascending ? "Ascending" : "Descending") : nil, [.header, .button], .secondarySystemBackground)
    }
    func show(_ data: DataTableRows, row: Int, column: DataTableColumn, selected: Bool, rtl: Bool) {
      let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      (label.value, label.textColor, label.backgroundColor, label.textAlignment, label.font, contentView.backgroundColor, accessibilityLabel, accessibilityValue, accessibilityTraits) = (
        data.table.cell(row, column.id), data.isCurrentMatch(row, column.id) ? .black : .label, data.highlightFill(row, column.id),
        (column.type == .number) != rtl ? .right : .left, .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular),
        selected ? tintColor.withAlphaComponent(0.15) : .clear, column.name, data.table.cell(row, column.id), selected ? [.staticText, .selected] : .staticText)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      label.frame = contentView.bounds.insetBy(dx: 8, dy: 4)
    }
  }
  private final class MobileDataTableLayout: UICollectionViewLayout {
    var compact = false, columnCount = 1, recordHeight: CGFloat = 44, headerHeight: CGFloat = 44, rightToLeft = false, recordCount = 0
    private var columns: Int { compact ? 1 : max(1, columnCount) }
    private var heading: CGFloat { compact ? 0 : headerHeight }
    private var rowHeight: CGFloat { max(1, recordHeight) }
    private var rows: Int { recordCount + 1 }
    private var fieldWidth: CGFloat {
      let width = collectionView?.bounds.width ?? 0
      return compact ? width : max(160, floor(width / CGFloat(columns)))
    }
    func address(_ path: IndexPath) -> (record: Int, column: Int) { (path.section == 0 ? -1 : path.item / columns, path.item % columns) }
    func index(record: Int, column: Int) -> IndexPath { IndexPath(item: record * columns + (compact ? 0 : column), section: 1) }
    override var collectionViewContentSize: CGSize {
      CGSize(width: max(collectionView?.bounds.width ?? 0, fieldWidth * CGFloat(columns)), height: heading + CGFloat(max(0, rows - 1)) * rowHeight)
    }
    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes] {
      guard !rect.isNull, !rect.isEmpty, fieldWidth > 0, rows > 0 else { return [] }
      let start = max(0, Int(floor((rect.minY - heading) / rowHeight))) + 1, end = min(rows, max(start, Int(ceil((rect.maxY - heading) / rowHeight)) + 1))
      let first = max(0, Int(floor(rect.minX / fieldWidth))), limit = min(columns, Int(ceil(rect.maxX / fieldWidth)))
      guard first < limit else { return [] }
      var items: [UICollectionViewLayoutAttributes] = []
      for position in first..<limit {
        let column = rightToLeft ? columns - 1 - position : position
        if !compact, let header = layoutAttributesForItem(at: IndexPath(item: column, section: 0)) { items.append(header) }
        for row in min(start, end)..<end { if let item = layoutAttributesForItem(at: index(record: row - 1, column: column)) { items.append(item) } }
      }
      return items
    }
    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
      let (position, header) = (address(path), path.section == 0)
      if header && compact { return nil }
      let index = rightToLeft ? columns - 1 - position.column : position.column
      let origin = header ? max(0, collectionView?.bounds.minY ?? 0) : heading + CGFloat(position.record) * rowHeight
      let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
      (attributes.frame, attributes.zIndex) = (CGRect(x: CGFloat(index) * fieldWidth, y: origin, width: fieldWidth, height: header ? heading : rowHeight), header ? 1 : 0)
      return attributes
    }
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
      guard let collectionView else { return true }
      return newBounds.size != collectionView.bounds.size || (!compact && newBounds.minY != collectionView.bounds.minY)
    }
  }
  private func displayText(_ cell: String) -> String { cell.trimmed.isEmpty ? "\u{2014}" : cell }
  private final class DataTableSummary: UICollectionViewCell {
    private static let fieldLimit = 3
    private let title = WorkspaceLabel(style: .heading, lines: 2), more = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
    private var labels: [(name: WorkspaceLabel, value: WorkspaceLabel)] = [], rightToLeft = false
    override init(frame: CGRect) {
      super.init(frame: frame)
      contentView.addSubviews([title, more])
      (isAccessibilityElement, accessibilityTraits) = (true, .button)
    }
    required init?(coder: NSCoder) { nil }
    static func height(columns: Int, traits: UITraitCollection) -> CGFloat {
      let line = { (style: UIFont.TextStyle) in ceil(UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).lineHeight) }
      let count = min(fieldLimit, max(0, columns - 1))
      return 20 + line(.headline) * 2 + CGFloat(count) * (line(.subheadline) + 3) + (columns > count + 1 ? line(.caption1) + 3 : 0)
    }
    func show(_ data: DataTableRows, row: Int, rtl: Bool) {
      rightToLeft = rtl
      (title.value, title.textAlignment) = (displayText(data.table.cell(row, 0)), rtl ? .right : .left)
      let columns = data.table.columns.dropFirst().prefix(Self.fieldLimit)
      while labels.count < columns.count {
        let (name, value) = (WorkspaceLabel(secondary: true, lines: 1), WorkspaceLabel(lines: 1))
        (name.font, value.font) = (.preferredFont(forTextStyle: .subheadline), .preferredFont(forTextStyle: .subheadline))
        labels.append((name, value))
        contentView.addSubviews([name, value])
      }
      var text = [title.value]
      for (index, pair) in labels.enumerated() {
        let hidden = index >= columns.count
        (pair.name.isHidden, pair.value.isHidden) = (hidden, hidden)
        guard !hidden else { continue }
        let column = data.table.columns[index + 1], cell = data.table.cell(row, column.id)
        (pair.name.value, pair.value.value) = (column.name, displayText(cell))
        (pair.value.textColor, pair.name.textAlignment, pair.value.textAlignment) = (cell == pair.value.value ? .label : .tertiaryLabel, rtl ? .right : .left, rtl ? .left : .right)
        text.append("\(column.name), \(pair.value.value)")
      }
      let extra = data.table.columns.count - columns.count - 1
      more.value = extra > 0 ? "\(extra.formatted()) more \(extra == 1 ? "field" : "fields")" : ""
      if extra > 0 { text.append(more.value) }
      contentView.backgroundColor = data.find.currentMatch?.row == row ? tintColor.withAlphaComponent(0.15) : .clear
      accessibilityLabel = text.joined(separator: ", ")
      setNeedsLayout()
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      let width = max(1, contentView.bounds.width - 32), heading = min(2 * ceil(title.font.lineHeight), title.height(for: width))
      title.place(x: 16, y: 10, width: width, height: heading)
      var top = 13 + heading
      for (name, value) in labels where !name.isHidden {
        let (columnWidth, height) = (min(width * 0.5, name.intrinsicContentSize.width), ceil(name.font.lineHeight))
        name.place(x: rightToLeft ? 16 + width - columnWidth : 16, y: top, width: columnWidth, height: height)
        value.place(x: rightToLeft ? 16 : 28 + columnWidth, y: top, width: width - columnWidth - 12, height: height)
        top += height + 3
      }
      more.place(x: 16, y: top, width: width, height: ceil(more.font.lineHeight))
    }
  }
  private final class DataTableRecord: UITableViewController {
    private let data: DataTableRows, row: Int
    init(data: DataTableRows, row: Int) {
      (self.data, self.row) = (data, row)
      super.init(style: .insetGrouped)
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidLoad() {
      super.viewDidLoad()
      (title, navigationItem.largeTitleDisplayMode, tableView.allowsSelection) = ("Row \((row + 1).formatted())", .never, false)
      navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
      navigationItem.leftBarButtonItem = UIBarButtonItem(primaryAction: UIAction(title: "Copy Row", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
        if let self { Pasteboard.copy(data.table.rowText(row)) }
      })
      tableView.register(RecordField.self, forCellReuseIdentifier: "field")
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { data.table.columns.count }
    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: "field", for: path), field = data.table.columns[path.row]
      (cell as? RecordField)?.show(field, text: data.table.cell(row, field.id))
      return cell
    }
    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
      data.menu(row: row, column: data.table.columns[path.row].id)
    }
  }
  private final class RecordField: UITableViewCell {
    private let name = WorkspaceLabel(style: .small, secondary: true), icon = NativeIcon(), value = NativeSelectableText()
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      let children: [NativeView] = [icon, name, value]
      contentView.addSubviews(children)
      for child in children { child.translatesAutoresizingMaskIntoConstraints = false }
      let guide = contentView.layoutMarginsGuide
      NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: guide.leadingAnchor), icon.topAnchor.constraint(equalTo: guide.topAnchor),
        icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
        name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
        name.trailingAnchor.constraint(equalTo: guide.trailingAnchor), name.topAnchor.constraint(equalTo: guide.topAnchor),
        value.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 4),
        value.leadingAnchor.constraint(equalTo: name.leadingAnchor),
        value.trailingAnchor.constraint(equalTo: guide.trailingAnchor), value.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
      ])
    }
    required init?(coder: NSCoder) { nil }
    func show(_ field: DataTableColumn, text: String) {
      name.value = field.name
      icon.show(symbol: field.type.symbol)
      value.text = displayText(text)
      value.textColor = value.text == text ? .primaryLabel : .tertiaryLabel
    }
  }
#endif
