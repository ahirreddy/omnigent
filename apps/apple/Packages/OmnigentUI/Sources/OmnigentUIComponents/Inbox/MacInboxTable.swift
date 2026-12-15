#if os(macOS)
  import AppKit
  import OmnigentPlatform

  extension InboxFeed: NativeControlConfiguration {
    typealias Coordinator = MacInboxTable
    func makeCoordinator() -> MacInboxTable { MacInboxTable() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.show(self, environment: context.environment)
    }
    func measure(_ proposal: ControlSizeLimit, control nsView: NSScrollView, context: Context)
      -> CGSize?
    {
      let size = CGSize(width: proposal.width ?? 10, height: proposal.height ?? 10)
      return size.width.isFinite && size.height.isFinite ? size : nil
    }
    static func releaseControl(_ view: NSScrollView, coordinator: MacInboxTable) {
      coordinator.stopClock()
    }
  }

  private final class InboxTableView: NSTableView {
    var navigate: ((InboxNavigationKey) -> Void)?
    private var pendingFocus = false
    override var acceptsFirstResponder: Bool { true }

    func requestListFocus() {
      guard let window = unsafe window else {
        pendingFocus = true
        return
      }
      pendingFocus = false
      window.makeFirstResponder(self)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if pendingFocus { requestListFocus() }
    }

    override func keyDown(with event: NSEvent) {
      guard unsafe window?.firstResponder === self,
        event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]),
        let navigate
      else {
        super.keyDown(with: event)
        return
      }
      switch event.keyCode {
      case 125: navigate(.next)
      case 126: navigate(.previous)
      case 36, 76: navigate(.open)
      default:
        switch event.characters {
        case "j": navigate(.next)
        case "k": navigate(.previous)
        case "/": navigate(.search)
        case "e": navigate(.primary)
        default: super.keyDown(with: event)
        }
      }
    }
  }

  final class MacInboxTable: NSObject, NSTableViewDelegate, NSTableViewDataSource {
    private enum Row: Hashable {
      case header(String)
      case summary(String)
      case reply(String)
      case approval(String)
      case text(String)
      case detail(String)
      case paging
    }
    let scroll = NSScrollView()
    private let table = InboxTableView()
    private var rows: [Row] = []
    private var items: [String: InboxItem] = [:]
    private var approvals: [String: DecisionSummary] = [:]
    private var reviewed: [String: String] = [:]
    private var feed: InboxFeed?
    private var environment = NativeViewContext()
    private var style: InboxSummaryStyle?
    private var colors: [NSColor] = []
    private var clock: Timer?

    override init() {
      super.init()
      table.headerView = nil
      table.style = .plain
      table.backgroundColor = .clear
      table.intercellSpacing = .zero
      table.selectionHighlightStyle = .none
      table.usesAutomaticRowHeights = true
      table.rowHeight = 78
      table.floatsGroupRows = true
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      let column = NSTableColumn(identifier: .init("inbox"))
      column.minWidth = 0
      table.addTableColumn(column)
      table.dataSource = self
      table.delegate = self
      table.setAccessibilityIdentifier("inbox-feed")
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.documentView = table
    }

    func show(_ next: InboxFeed, environment: NativeViewContext) {
      let prior = feed
      let priorItems = items
      feed = next
      self.environment = environment
      let nextStyle = InboxSummaryStyle(environment)
      let nextColors = [Theme.selection, Theme.warning, Theme.failure, Theme.secondary].map {
        $0.resolve(in: environment)
      }
      let redraw = nextStyle != style || nextColors != colors || prior?.now != next.now
      style = nextStyle
      colors = nextColors
      let selectionChanged = next.selection != prior?.selection
      updateRows(next, preservePosition: !selectionChanged)
      refreshVisible(next, prior: prior, priorItems: priorItems, redraw: redraw)
      if selectionChanged, let id = next.selection, let index = rows.firstIndex(of: .summary(id)) {
        table.scrollRowToVisible(index)
      }
      table.navigate = next.navigate
      if prior?.focusRequest != next.focusRequest, next.focusRequest > 0 {
        table.requestListFocus()
      }
      updateClock()
    }

    private func updateRows(_ next: InboxFeed, preservePosition: Bool) {
      let oldRows = rows
      rows = []
      items = [:]
      approvals = [:]
      for group in next.groups {
        rows.append(.header(group.title))
        for item in group.items {
          rows.append(.summary(item.id))
          items[item.id] = item
          if next.expanded.contains(item.id) {
            rows.append(detail(for: item))
          }
        }
      }
      reviewed = reviewed.filter {
        next.expanded.contains($0.key) && items[$0.key]?.decision?.id == $0.value
      }
      if !next.paging.isEmpty { rows.append(.paging) }
      if rows != oldRows {
        let previousAnchor = preservePosition ? anchor(in: oldRows) : nil
        if oldRows.isEmpty {
          table.reloadData()
        } else {
          MacTableRowChanges(from: oldRows, to: rows).apply(to: table)
        }
        if let (entry, distance) = previousAnchor, let index = rows.firstIndex(of: entry) {
          let restoredOffset = table.rect(ofRow: index).minY - distance
          scroll.contentView.scroll(
            to: CGPoint(x: scroll.contentView.bounds.minX, y: restoredOffset))
          scroll.reflectScrolledClipView(scroll.contentView)
        }
      }
    }

    private func refreshVisible(
      _ next: InboxFeed, prior: InboxFeed?, priorItems: [String: InboxItem], redraw: Bool
    ) {
      table.enumerateAvailableRowViews { row, index in
        guard self.rows.indices.contains(index), let view = row.view(atColumn: 0) as? NSView else {
          return
        }
        if case .summary(let id) = self.rows[index], let prior,
          !redraw, priorItems[id] == self.items[id],
          (prior.selection == id) == (next.selection == id),
          prior.expanded.contains(id) == next.expanded.contains(id),
          (prior.actions.open == nil) == (next.actions.open == nil),
          (prior.actions.markRead == nil) == (next.actions.markRead == nil),
          (prior.actions.respond == nil) == (next.actions.respond == nil)
        {
          return
        }
        self.configure(view, for: self.rows[index])
      }
    }

    private func anchor(in previous: [Row]) -> (Row, CGFloat)? {
      let top = table.visibleRect.minY
      guard top > 1 else { return nil }
      let range = table.rows(in: table.visibleRect)
      guard range.length > 0, range.location < previous.count else { return nil }
      for index in range.location..<min(NSMaxRange(range), previous.count) {
        let row = previous[index]
        if case .header = row { continue }
        if rows.contains(row) { return (row, table.rect(ofRow: index).minY - top) }
      }
      return nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
      if rows.indices.contains(row), case .header = rows[row] { return true }
      return false
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard rows.indices.contains(row) else { return nil }
      let entry = rows[row]
      let view: NSView
      let id: NSUserInterfaceItemIdentifier
      switch entry {
      case .header:
        id = .init("inbox-date")
        view = table.makeView(withIdentifier: id, owner: nil) ?? NSTextField(labelWithString: "")
      case .summary:
        id = .init("inbox-summary")
        view = table.makeView(withIdentifier: id, owner: nil) ?? MacInboxSummaryButton()
      case .paging:
        id = .init("inbox-paging")
        view = table.makeView(withIdentifier: id, owner: nil) ?? InboxPagingCell()
      case .reply:
        id = .init("inbox-reply")
        view = table.makeView(withIdentifier: id, owner: nil) ?? MacInboxReplyCell()
      case .approval:
        id = .init("inbox-approval")
        view = table.makeView(withIdentifier: id, owner: nil) ?? MacInboxApprovalCell()
      case .text:
        id = .init("inbox-text")
        view = table.makeView(withIdentifier: id, owner: nil) ?? MacInboxTextCell()
      case .detail:
        id = .init("inbox-content")
        view = table.makeView(withIdentifier: id, owner: nil) ?? MacInboxExpandedCell()
      }
      view.identifier = id
      configure(view, for: entry)
      return view
    }

    private func configure(_ view: NSView, for entry: Row) {
      guard let feed else { return }
      switch entry {
      case .header(let title):
        guard let label = view as? NSTextField else { return }
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabelColor
        label.stringValue = title
      case .summary(let id):
        configureSummary(view, id: id, feed: feed)
      case .reply(let id), .approval(let id), .text(let id), .detail(let id):
        configureDetail(view, id: id, feed: feed)
      case .paging:
        (view as? InboxPagingCell)?.show(feed.paging, environment: environment)
      }
    }
  }

  extension MacInboxTable {
    private func detail(for item: InboxItem) -> Row {
      if let decision = item.decision, reviewed[item.id] != decision.id,
        let summary = MacInboxApprovalCell.inlineSummary(for: item, environment: environment)
      {
        approvals[item.id] = summary
        return .approval(item.id)
      }
      if item.decision == nil, item.suggestion == nil, item.automationFailure == nil,
        item.isUnresolved || item.comment != nil
      {
        return .text(item.id)
      }
      return item.hasReplyDetail && !item.isUnresolved ? .reply(item.id) : .detail(item.id)
    }

    private func configureDetail(_ view: NSView, id: String, feed: InboxFeed) {
      guard let item = items[id] else { return }
      var row = feed.row(item)
      let width = table.tableColumns[0].width
      switch view {
      case let cell as MacInboxReplyCell:
        cell.show(row, environment: environment, commandReturnSends: feed.commandReturnSends)
      case let cell as MacInboxApprovalCell:
        guard let content = approvals[id] else { return }
        cell.show(row, content: content, environment: environment, width: width) { [weak self] in
          guard let self, let current = self.feed, let card = self.items[id]?.decision else {
            return
          }
          self.reviewed[id] = card.id
          self.show(current, environment: self.environment)
        }
      case let cell as MacInboxTextCell:
        cell.show(row, environment: environment, width: width)
      case let cell as MacInboxExpandedCell:
        row.reviewingDecision = reviewed[id] != nil
        cell.show(row, environment: environment, width: width)
      default: break
      }
    }

    private func configureSummary(_ view: NSView, id: String, feed: InboxFeed) {
      guard let item = items[id], let button = view as? MacInboxSummaryButton else { return }
      button.show(item, feed: feed, environment: environment, width: table.tableColumns[0].width)
      button.toggle = { [weak self] id in
        guard let self, let item = self.items[id] else { return }
        self.feed?.row(item).toggle()
      }
      button.perform = { [weak self] id, action in
        guard let self, let item = self.items[id], let actions = self.feed?.actions,
          InboxItemAction.options(for: item, actions: actions).contains(action),
          action != .open || item.reply != .sending
        else { return false }
        action.perform(on: item, actions: actions)
        return true
      }
    }

    func tableViewColumnDidResize(_ notification: Notification) {
      let width = table.tableColumns[0].width
      table.enumerateAvailableRowViews { row, _ in
        let view = row.view(atColumn: 0)
        (view as? MacInboxSummaryButton)?.measure(width)
        (view as? MacInboxApprovalCell)?.measure(width)
        (view as? MacInboxTextCell)?.measure(width)
        (view as? MacInboxExpandedCell)?.measure(width)
      }
    }

    func stopClock() {
      clock?.invalidate()
      clock = nil
    }
    private func updateClock() {
      guard feed?.now == nil else {
        stopClock()
        return
      }
      guard clock == nil else { return }
      let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, unsafe self.table.window?.isVisible == true else { return }
          self.table.enumerateAvailableRowViews { row, index in
            if self.rows.indices.contains(index), case .summary = self.rows[index],
              let view = row.view(atColumn: 0) as? NSView
            {
              self.configure(view, for: self.rows[index])
            }
          }
        }
      }
      clock = timer
      timer.tolerance = 6
      RunLoop.main.add(timer, forMode: .common)
    }
  }
#endif
