#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacSessionOverviewTable: NativeControlConfiguration {
    let rows: [SessionOverviewRow]

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }

    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.show(rows, environment: context.environment)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: NSScrollView, context: Context)
      -> CGSize?
    {
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 300
      let preferred = context.coordinator.preferredHeight
      return CGSize(
        width: width, height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? preferred)
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let scroll = NSScrollView()
      let table = NSTableView()
      private var rows: [SessionOverviewRow] = []
      private var added = NSColor.systemGreen
      private var removed = NSColor.systemRed
      private var rtl = false

      override init() {
        super.init()
        table.style = .inset
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = 37
        table.setAccessibilityIdentifier("session-overview-table")
        table.usesAutomaticRowHeights = false
        table.floatsGroupRows = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.backgroundColor = .clear
        let column = NSTableColumn(identifier: .init("overview"))
        column.minWidth = 1
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.delegate = self
        table.dataSource = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
      }

      var preferredHeight: CGFloat {
        guard !rows.isEmpty else { return 0 }
        return min(520, table.rect(ofRow: rows.count - 1).maxY + 4)
      }

      func show(_ next: [SessionOverviewRow], environment: NativeViewContext) {
        let addColor = ThemeColor.diffAdded.resolve(in: environment)
        let removeColor = ThemeColor.diffRemoved.resolve(in: environment)
        let mirrors = environment.layoutDirection == .rightToLeft
        let restyle = mirrors != rtl || added != addColor || removed != removeColor
        guard restyle || next != rows else { return }
        let previous = rows
        rows = next
        added = addColor
        removed = removeColor
        rtl = mirrors
        if previous.isEmpty {
          table.reloadData()
          return
        }
        let sameOrder =
          previous.count == next.count && zip(previous, next).allSatisfy { $0.id == $1.id }
        if !sameOrder {
          let first = table.row(at: CGPoint(x: 0, y: table.visibleRect.minY))
          let position = previous.indices.contains(first) ? previous[first].id : nil
          let inset = position == nil ? 0 : table.visibleRect.minY - table.rect(ofRow: first).minY
          MacTableRowChanges(from: previous.map(\.id), to: next.map(\.id)).apply(to: table)
          if first > 0, let position, let index = next.firstIndex(where: { $0.id == position }) {
            let originY = table.rect(ofRow: index).minY + inset
            if abs(originY - table.visibleRect.minY) > 0.5 {
              scroll.contentView.scroll(to: CGPoint(x: scroll.contentView.bounds.minX, y: originY))
              scroll.reflectScrolledClipView(scroll.contentView)
            }
          }
        }
        if let index = rows.indices.last, rows[index].id == .failure,
          previous.last != rows[index]
        {
          table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: index))
        }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        for index in visible.location..<NSMaxRange(visible) where rows.indices.contains(index) {
          if restyle || !sameOrder || previous[index] != next[index],
            let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false)
              as? OverviewValueCell
          {
            configure(cell, row: index)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
      func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        rows[row].id == .agents
      }

      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        let id = NSUserInterfaceItemIdentifier("overview-value")
        let cell =
          tableView.makeView(withIdentifier: id, owner: nil) as? OverviewValueCell
          ?? OverviewValueCell()
        cell.identifier = id
        configure(cell, row: row)
        return cell
      }

      func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let item = rows[row]
        guard item.id == .failure else { return tableView.rowHeight }
        let width = max(1, tableView.tableColumns[0].width - 14)
        return max(
          tableView.rowHeight, OverviewValueCell.footerHeight(item.title, width: width) + 8)
      }

      func tableViewColumnDidResize(_ notification: Notification) {
        if let last = rows.indices.last, rows[last].id == .failure {
          table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: last))
        }
      }

      private func configure(_ cell: OverviewValueCell, row: Int) {
        cell.show(rows[row], added: added, removed: removed, rtl: rtl)
      }
    }
  }

  private final class OverviewValueCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let value = NSTextField(labelWithString: "")
    private var rtl = false
    private var footer = false

    static func footerHeight(_ title: String, width: CGFloat) -> CGFloat {
      let text = NSAttributedString(
        string: title, attributes: [.font: NSFont.preferredFont(forTextStyle: .caption1)])
      return ceil(
        text.boundingRect(
          with: CGSize(width: width, height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height)
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      for field in [title, value] {
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        addSubview(field)
      }
      setAccessibilityElement(true)
      setAccessibilityChildren([])
      setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ row: SessionOverviewRow, added: NSColor, removed: NSColor, rtl: Bool) {
      self.rtl = rtl
      let body = NSFont.preferredFont(forTextStyle: .body)
      footer = row.id == .failure
      title.maximumNumberOfLines = footer ? 0 : 1
      title.font = body
      title.lineBreakMode = .byTruncatingTail
      title.textColor = .labelColor
      title.stringValue = row.title
      value.font = .monospacedDigitSystemFont(ofSize: body.pointSize, weight: .regular)
      value.textColor = .secondaryLabelColor
      value.stringValue = row.value
      switch row.id {
      case .agents:
        title.font = .boldSystemFont(ofSize: body.pointSize)
      case .failure:
        title.lineBreakMode = .byWordWrapping
        title.textColor = .secondaryLabelColor
        title.font = .preferredFont(forTextStyle: .caption1)
      case .model:
        title.lineBreakMode = .byTruncatingMiddle
      case .agent:
        value.font = .monospacedDigitSystemFont(
          ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .regular)
      case .lines:
        let text = NSMutableAttributedString(
          string: row.value, attributes: [.foregroundColor: added, .font: value.font ?? body])
        if let count = row.removed {
          text.append(
            NSAttributedString(
              string: "  " + count,
              attributes: [.foregroundColor: removed, .font: value.font ?? body]))
        }
        value.attributedStringValue = text
      default: break
      }
      title.alignment = rtl ? .right : .left
      value.alignment = rtl ? .left : .right
      value.isHidden = row.value.isEmpty
      toolTip = row.help ?? (row.id == .failure ? row.title : nil)
      setAccessibilityLabel(row.title)
      setAccessibilityValue(row.spokenValue)
      setAccessibilityIdentifier(row.accessibilityID)
      setAccessibilityRole(
        row.id == .agents ? NSAccessibility.Role(rawValue: "AXHeading") : .staticText)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let pad: CGFloat = 7
      let inner = max(0, bounds.width - 2 * pad)
      let valueWidth =
        value.isHidden ? 0 : min(ceil(value.intrinsicContentSize.width), floor(inner * 0.55))
      let labelWidth = max(0, inner - valueWidth - (valueWidth == 0 ? 0 : pad))
      let labelHeight =
        footer
        ? max(0, bounds.height - 8) : min(bounds.height, ceil(title.intrinsicContentSize.height))
      let valueHeight = min(bounds.height, ceil(value.intrinsicContentSize.height))
      title.frame = NSRect(
        x: rtl ? bounds.maxX - pad - labelWidth : pad, y: floor((bounds.height - labelHeight) / 2),
        width: labelWidth, height: labelHeight)
      value.frame = NSRect(
        x: rtl ? pad : bounds.maxX - pad - valueWidth, y: floor((bounds.height - valueHeight) / 2),
        width: valueWidth, height: valueHeight)
    }
  }
#endif
