#if os(iOS)
  import OmnigentPlatform
  import UIKit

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
#endif
