#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacPullRequestSinceList: NativeControlConfiguration {
    let state: PullRequestChangesSinceState
    let select: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.update(state, style: .init(context.environment), select: select)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: NSScrollView, context: Context)
      -> CGSize?
    {
      PullRequestSinceOptions(state).size(for: proposal, style: .init(context.environment))
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let table = MacCommitHistoryTable()
      private var options: PullRequestSinceOptions?
      private var style: PullRequestSinceOptions.Style?
      private var select: ((String?) -> Void)?
      lazy var scroll: NSScrollView = {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("option"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(click)
        table.activate = { [weak self] row, _ in self?.activate(row) }
        table.setAccessibilityLabel("Changes since")
        scroll.documentView = table
        return scroll
      }()

      func update(
        _ state: PullRequestChangesSinceState, style: PullRequestSinceOptions.Style,
        select: @escaping (String?) -> Void
      ) {
        self.select = select
        guard options?.state != state || self.style != style else { return }
        options = PullRequestSinceOptions(state)
        self.style = style
        table.rowHeight = style.rowHeight
        table.reloadData()
      }

      func numberOfRows(in tableView: NSTableView) -> Int { options?.count ?? 0 }

      private func option(at index: Int) -> PullRequestSinceOptions.Row? {
        guard let options, (0..<options.count).contains(index) else { return nil }
        return options[index]
      }

      func tableView(_ tableView: NSTableView, heightOfRow index: Int) -> CGFloat {
        guard let item = option(at: index), let style else { return tableView.rowHeight }
        return style.height(of: item, width: tableView.bounds.width)
      }

      func tableViewColumnDidResize(_ notification: Notification) {
        if let rows = options?.wrappingRows, !rows.isEmpty {
          table.noteHeightOfRows(withIndexesChanged: rows)
        }
      }

      func tableView(_ tableView: NSTableView, shouldSelectRow index: Int) -> Bool {
        option(at: index)?.isChoice == true
      }

      func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int)
        -> String?
      {
        option(at: row)?.label
      }

      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        guard let item = option(at: row), let style else { return nil }
        let id = NSUserInterfaceItemIdentifier("since-option")
        let cell =
          tableView.makeView(withIdentifier: id, owner: self) as? MacPullRequestSinceCell
          ?? MacPullRequestSinceCell()
        cell.identifier = id
        cell.show(item, selected: options?.state.selected, style: style)
        cell.choose = { [weak self, weak cell] in
          guard let self, let cell else { return }
          activate(table.row(for: cell))
        }
        return cell
      }

      @objc private func click() { activate(table.clickedRow) }

      private func activate(_ row: Int) {
        guard let select else { return }
        option(at: row)?.choose(select)
      }
    }
  }

  final class MacPullRequestSinceCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let indicator = NSImageView()
    private var spinner: NSProgressIndicator?
    private var row: PullRequestSinceOptions.Row = .base
    var choose: (() -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title.lineBreakMode = .byTruncatingTail
      title.setAccessibilityElement(false)
      indicator.setAccessibilityElement(false)
      indicator.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)
      addSubview(title)
      addSubview(indicator)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ row: PullRequestSinceOptions.Row, selected: String?, style: PullRequestSinceOptions.Style
    ) {
      self.row = row
      let current = row.isCurrent(selected)
      title.maximumNumberOfLines = row.isChoice ? 1 : 0
      title.lineBreakMode = row.isChoice ? .byTruncatingTail : .byWordWrapping
      title.attributedStringValue = style.title(for: row)
      indicator.isHidden = !current
      indicator.contentTintColor = style.text
      if row == .loading {
        if spinner == nil {
          let progress = NSProgressIndicator()
          progress.style = .spinning
          progress.controlSize = .small
          progress.isDisplayedWhenStopped = false
          addSubview(progress)
          spinner = progress
        }
        spinner?.startAnimation(nil)
      } else {
        spinner?.stopAnimation(nil)
      }
      setAccessibilityRole(row.isChoice ? .button : .staticText)
      setAccessibilityLabel(row.label)
      setAccessibilitySelected(current)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let edge = Theme.Spacing.small
      let iconWidth: CGFloat = 14
      let gap = row.isChoice || row == .loading ? iconWidth + edge : 0
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let iconX = rtl ? bounds.width - edge - iconWidth : edge
      indicator.frame = CGRect(
        x: iconX, y: floor(bounds.midY - iconWidth / 2), width: iconWidth, height: iconWidth)
      spinner?.frame = indicator.frame
      let width = max(0, bounds.width - 2 * edge - gap)
      let height =
        title.cell?.cellSize(forBounds: CGRect(x: 0, y: 0, width: width, height: bounds.height))
        .height ?? title.intrinsicContentSize.height
      title.frame = CGRect(
        x: edge + (rtl ? 0 : gap), y: floor((bounds.height - height) / 2), width: width,
        height: height)
    }

    override func accessibilityPerformPress() -> Bool {
      guard row.isChoice, let choose else { return false }
      choose()
      return true
    }
  }
#endif
