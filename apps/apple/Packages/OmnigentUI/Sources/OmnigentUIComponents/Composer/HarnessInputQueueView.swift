import SwiftUI

/// Both native tables measure only requested rows and preserve surviving receipt identities.
@MainActor final class HarnessInputQueueContent {
  private(set) var rows: HarnessInputRows?
  private(set) var style: HarnessInputStyle?
  var start: (@MainActor (String) -> Void)?
  private let measuring = HarnessInputRowView(frame: .zero)
  private(set) var heightsChanged = true
  private var heights: [Int: CGFloat] = [:]
  private var measuredWidth: CGFloat?

  func update(
    _ next: HarnessInputRows, style nextStyle: HarnessInputStyle,
    start: (@MainActor (String) -> Void)?
  ) -> CollectionDifference<String>? {
    self.start = start
    let previous = rows
    let change = previous.flatMap { style == nextStyle ? next.queueChange(from: $0) : nil } ?? .rows
    rows = next
    style = nextStyle
    heightsChanged = change == .rows
    switch change {
    case .unchanged: return nil
    case .availability: return CollectionDifference([])
    case .rows:
      heights.removeAll(keepingCapacity: true)
      return next.queue.map(\.id).difference(from: previous?.queue.map(\.id) ?? [])
    }
  }

  func configure(_ view: HarnessInputRowView, at index: Int) {
    guard let rows, let style, rows.queue.indices.contains(index) else { return }
    view.apply(rows.row(for: rows.queue[index]), style: style) { [weak self] token in
      self?.start?(token)
    }
  }

  func height(at index: Int, width: CGFloat) -> CGFloat {
    if measuredWidth != width {
      measuredWidth = width
      heights.removeAll(keepingCapacity: true)
    }
    if let height = heights[index] { return height }
    configure(measuring, at: index)
    let height = measuring.size(at: width).height + Theme.Spacing.extraSmall
    heights[index] = height
    return height
  }
}

#if os(macOS)
  import AppKit

  final class HarnessInputQueueView: InnerScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    private let content = HarnessInputQueueContent()
    private let rowID = NSUserInterfaceItemIdentifier("HarnessInput")
    private var measuredWidth: CGFloat?

    override init(frame: CGRect) {
      super.init(frame: frame)
      hasVerticalScroller = true
      scrollerStyle = .overlay
      autohidesScrollers = true
      drawsBackground = false
      borderType = .noBorder
      table.autoresizingMask = [.width]
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.selectionHighlightStyle = .none
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      let column = NSTableColumn(identifier: rowID)
      column.resizingMask = .autoresizingMask
      column.minWidth = 0
      table.addTableColumn(column)
      table.delegate = self
      table.dataSource = self
      documentView = table
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(
      _ rows: HarnessInputRows, style: HarnessInputStyle, start: (@MainActor (String) -> Void)?
    ) {
      let first = content.rows == nil
      guard let change = content.update(rows, style: style, start: start) else { return }
      if first {
        table.reloadData()
        return
      }
      if !change.isEmpty {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.beginUpdates()
          for operation in change {
            switch operation {
            case .remove(let offset, _, _):
              table.removeRows(at: IndexSet(integer: offset), withAnimation: [])
            case .insert(let offset, _, _):
              table.insertRows(at: IndexSet(integer: offset), withAnimation: [])
            }
          }
          table.endUpdates()
        }
      }
      let visible = table.rows(in: table.visibleRect)
      if let indexes = Range(visible) {
        for index in indexes {
          if let view = table.view(atColumn: 0, row: index, makeIfNecessary: false)
            as? HarnessInputRowView
          {
            content.configure(view, at: index)
          }
        }
      }
      if content.heightsChanged { remeasure() }
    }

    override func layout() {
      super.layout()
      let width = contentView.bounds.width
      guard width > 0, width != measuredWidth else { return }
      measuredWidth = width
      DispatchQueue.main.async { [weak self] in self?.remeasure() }
    }

    private func remeasure() {
      table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<table.numberOfRows))
    }

    func revealReceipt(at index: Int) -> HarnessInputRowView? {
      table.scrollRowToVisible(index)
      return table.view(atColumn: 0, row: index, makeIfNecessary: true) as? HarnessInputRowView
    }

    func numberOfRows(in tableView: NSTableView) -> Int { content.rows?.queue.count ?? 0 }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      content.height(at: row, width: contentView.bounds.width)
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
      -> NSView?
    {
      let view =
        tableView.makeView(withIdentifier: rowID, owner: self) as? HarnessInputRowView
        ?? HarnessInputRowView(frame: .zero)
      view.identifier = rowID
      content.configure(view, at: row)
      return view
    }
  }
#else
  import UIKit

  private final class HarnessInputCell: UITableViewCell {
    let line = HarnessInputRowView(frame: .zero)
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      contentView.addSubview(line)
      line.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      line.frame = contentView.bounds
      isAccessibilityElement = false
      accessibilityElements = [line]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
  }

  final class HarnessInputQueueView: UITableView, UITableViewDataSource, UITableViewDelegate {
    private let content = HarnessInputQueueContent()
    private static let rowID = "HarnessInput"
    private var layoutWidth: CGFloat?

    init(frame: CGRect) {
      super.init(frame: frame, style: .plain)
      backgroundColor = .clear
      separatorStyle = .none
      allowsSelection = false
      estimatedRowHeight = 24
      rowHeight = UITableView.automaticDimension
      contentInsetAdjustmentBehavior = .never
      delegate = self
      dataSource = self
      register(HarnessInputCell.self, forCellReuseIdentifier: Self.rowID)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(
      _ rows: HarnessInputRows, style: HarnessInputStyle, start: (@MainActor (String) -> Void)?
    ) {
      let first = content.rows == nil
      guard let change = content.update(rows, style: style, start: start) else { return }
      if first {
        reloadData()
        return
      }
      if content.heightsChanged {
        UIView.performWithoutAnimation {
          beginUpdates()
          for operation in change {
            switch operation {
            case .remove(let offset, _, _):
              deleteRows(at: [IndexPath(row: offset, section: 0)], with: .none)
            case .insert(let offset, _, _):
              insertRows(at: [IndexPath(row: offset, section: 0)], with: .none)
            }
          }
          endUpdates()
        }
      }
      for case let cell as HarnessInputCell in visibleCells {
        if let index = indexPath(for: cell) { content.configure(cell.line, at: index.row) }
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard bounds.width > 0, bounds.width != layoutWidth else { return }
      let changed = layoutWidth != nil
      layoutWidth = bounds.width
      if changed {
        DispatchQueue.main.async { [weak self] in
          guard let self else { return }
          UIView.performWithoutAnimation {
            beginUpdates()
            endUpdates()
          }
        }
      }
    }

    func revealReceipt(at index: Int) -> HarnessInputRowView? {
      let path = IndexPath(row: index, section: 0)
      scrollToRow(at: path, at: .none, animated: false)
      layoutIfNeeded()
      return (cellForRow(at: path) as? HarnessInputCell)?.line
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      content.rows?.queue.count ?? 0
    }
    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
      content.height(at: indexPath.row, width: bounds.width)
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = tableView.dequeueReusableCell(withIdentifier: Self.rowID, for: indexPath)
      if let cell = cell as? HarnessInputCell { content.configure(cell.line, at: indexPath.row) }
      return cell
    }
  }
#endif
