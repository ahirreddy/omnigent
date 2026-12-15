#if os(iOS)
  import OmnigentPlatform
  import UIKit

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
          WorkspacePlatform.copy(data.table.rowText(row))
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
