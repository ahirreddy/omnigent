#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacComposerPullRequestList: NativeControlConfiguration {
    let pullRequests: [PullRequestSummary]
    let open: (@MainActor (String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }

    func refresh(_ scroll: NSScrollView, context: Context) {
      context.coordinator.update(
        pullRequests, open: context.environment.isEnabled ? open : nil,
        style: ComposerPullRequestFace.Style(context.environment),
        locale: context.environment.locale)
    }

    func measure(_ proposal: ControlSizeLimit, control nsView: NSScrollView, context: Context)
      -> CGSize?
    {
      let body =
        context.coordinator.rowHeight
        ?? ComposerPullRequestFace.Style(context.environment).rowHeight
      let gap = Theme.Spacing.small
      let height =
        2 * Theme.Spacing.medium + CGFloat(pullRequests.count) * body
        + CGFloat(max(0, pullRequests.count - 1)) * gap
      return CGSize(width: proposal.width ?? 360, height: min(height, proposal.height ?? 320, 320))
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      private let table = LinkedRequestTable()
      private var requests: [PullRequestSummary] = []
      private var open: (@MainActor (String) -> Void)?
      private var style: ComposerPullRequestFace.Style?
      var rowHeight: CGFloat? { style?.rowHeight }
      private var locale = Locale.current
      lazy var scroll: NSScrollView = {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(
          top: Theme.Spacing.medium, left: 0,
          bottom: Theme.Spacing.medium - Theme.Spacing.small, right: 0)
        let column = NSTableColumn(identifier: .init("pull-request-preview"))
        column.minWidth = 0
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.activate = { [weak self] row in self?.choose(row) }
        table.setAccessibilityIdentifier("composer-pull-request-preview")
        scroll.documentView = table
        return scroll
      }()

      func update(
        _ next: [PullRequestSummary], open: (@MainActor (String) -> Void)?,
        style: ComposerPullRequestFace.Style, locale: Locale
      ) {
        let old = requests
        let changed = old != next
        let restyle =
          self.style != style || self.locale != locale || (self.open == nil) != (open == nil)
        self.open = open
        self.style = style
        if self.locale != locale || table.accessibilityLabel() == nil {
          self.locale = locale
          table.setAccessibilityLabel(String(localized: "Pull requests", locale: locale))
        }
        requests = next
        let height = style.rowHeight + Theme.Spacing.small
        if table.rowHeight != height { table.rowHeight = height }
        guard changed || restyle else { return }
        if old.isEmpty {
          table.reloadData()
        } else if changed && !old.elementsEqual(next, by: { $0.id == $1.id }) {
          updateOrder(from: old)
        }
        table.enumerateAvailableRowViews { row, index in
          if let cell = row.view(atColumn: 0) as? PreviewCell { self.bind(cell, at: index) }
        }
      }

      private func updateOrder(from old: [PullRequestSummary]) {
        let selected = old.indices.contains(table.selectedRow) ? old[table.selectedRow].id : nil
        let origin = table.visibleRect.minY
        let first = table.row(at: CGPoint(x: 0, y: origin))
        let anchor = first > 0 && old.indices.contains(first) ? old[first].id : nil
        let inset = anchor == nil ? 0 : origin - table.rect(ofRow: first).minY
        MacTableRowChanges(from: old.map(\.id), to: requests.map(\.id)).apply(to: table)
        if let selected {
          if let index = requests.firstIndex(where: { $0.id == selected }) {
            if table.selectedRow != index {
              table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
          } else {
            table.deselectAll(nil)
          }
        }
        if let anchor, let index = requests.firstIndex(where: { $0.id == anchor }) {
          let target = table.rect(ofRow: index).minY + inset
          if abs(target - table.visibleRect.minY) > 0.5 {
            let clip = scroll.contentView
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: target))
            scroll.reflectScrolledClipView(clip)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { requests.count }

      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        let id = NSUserInterfaceItemIdentifier("composer-pr-preview-row")
        let cell = table.makeView(withIdentifier: id, owner: self) as? PreviewCell ?? PreviewCell()
        cell.identifier = id
        cell.button.target = self
        cell.button.action = #selector(activate(_:))
        bind(cell, at: row)
        return cell
      }

      func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int)
        -> String?
      {
        requests.indices.contains(row) ? requests[row].title : nil
      }

      private func bind(_ cell: PreviewCell, at index: Int) {
        guard let style, requests.indices.contains(index) else { return }
        let request = requests[index]
        cell.face.show(request, style: style, enabled: open != nil)
        cell.button.isEnabled = open != nil
        cell.button.setAccessibilityIdentifier("composer-pr-\(request.id)")
        cell.button.setAccessibilityLabel(ComposerPullRequestFace.spoken(request))
        cell.button.setAccessibilityHelp(
          String(localized: "Shows this pull request in the Pull Requests tab", locale: locale))
      }

      @objc private func activate(_ button: NSButton) { choose(table.row(for: button)) }

      private func choose(_ index: Int) {
        guard requests.indices.contains(index) else { return }
        open?(requests[index].url)
      }
    }

    private final class PreviewCell: NSTableCellView {
      let face = ComposerPullRequestFace()
      let button = MacPressButton()

      override init(frame: NSRect) {
        super.init(frame: frame)
        button.isBordered = false
        button.title = ""
        addSubview(face)
        addSubview(button)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

      override func layout() {
        super.layout()
        let gap = Theme.Spacing.small
        let frame = CGRect(
          x: Theme.Spacing.medium, y: isFlipped ? 0 : gap,
          width: max(0, bounds.width - 2 * Theme.Spacing.medium),
          height: max(0, bounds.height - gap))
        face.frame = frame
        button.frame = frame
      }
    }
  }
#endif
