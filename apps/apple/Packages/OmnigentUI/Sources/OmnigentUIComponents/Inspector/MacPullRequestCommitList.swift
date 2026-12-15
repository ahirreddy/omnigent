#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacPullRequestCommitList: NativeControlConfiguration {
    let history: PullRequestCommitHistory

    typealias Coordinator = MacCommitHistoryController
    func makeCoordinator() -> MacCommitHistoryController { MacCommitHistoryController() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scrollView }
    func refresh(_ scrollView: NSScrollView, context: Context) {
      context.coordinator.update(history, environment: context.environment)
    }
  }

  final class MacCommitHistoryController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let table = MacCommitHistoryTable()
    private var history: PullRequestCommitHistory?
    private var style: PullRequestCommitCard.Style?
    lazy var scrollView: NSScrollView = {
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      table.headerView = nil
      table.style = .plain
      table.intercellSpacing = .zero
      table.backgroundColor = .clear
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      let column = NSTableColumn(identifier: .init("commit"))
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
      table.dataSource = self
      table.delegate = self
      table.target = self
      table.action = #selector(openClickedRow)
      table.activate = { [weak self] row, newTab in self?.activate(row: row, newTab: newTab) }
      table.setAccessibilityLabel("Commit history")
      scroll.documentView = table
      return scroll
    }()

    func update(_ next: PullRequestCommitHistory, environment: NativeViewContext) {
      let previous = history
      history = next
      let style = PullRequestCommitCard.Style(environment)
      self.style = style
      if table.rowHeight != style.rowHeight { table.rowHeight = style.rowHeight }
      if let previous {
        if !previous.rows.elementsEqual(next.rows, by: { $0.sha == $1.sha }) {
          MacTableRowChanges(from: previous.rows.map(\.sha), to: next.rows.map(\.sha)).apply(
            to: table)
        }
      } else {
        table.reloadData()
      }
      table.enumerateAvailableRowViews { row, index in
        if let cell = row.view(atColumn: 0) as? MacCommitHistoryCell { self.show(cell, at: index) }
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { history?.rows.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      let id = NSUserInterfaceItemIdentifier("commit-row")
      let cell =
        tableView.makeView(withIdentifier: id, owner: nil) as? MacCommitHistoryCell
        ?? MacCommitHistoryCell()
      cell.identifier = id
      show(cell, at: row)
      return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
      history?.open != nil
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int)
      -> String?
    {
      history?.rows[row].historyTitle
    }

    @objc private func openClickedRow() {
      activate(
        row: table.clickedRow, newTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
    }

    private func activate(row: Int, newTab: Bool) {
      guard let history, history.rows.indices.contains(row) else { return }
      history.activate(history.rows[row].sha, newTab: newTab)
    }

    private func show(_ cell: MacCommitHistoryCell, at row: Int) {
      guard let history, let style, history.rows.indices.contains(row) else { return }
      cell.show(history.rows[row], style: style, history: history, now: .now)
    }
  }

  final class MacCommitHistoryTable: NSTableView {
    var activate: ((Int, Bool) -> Void)?

    override func keyDown(with event: NSEvent) {
      guard selectedRow >= 0, ["\r", " ", "\u{3}"].contains(event.charactersIgnoringModifiers),
        event.modifierFlags.isDisjoint(with: [.control, .option, .shift])
      else {
        super.keyDown(with: event)
        return
      }
      activate?(selectedRow, event.modifierFlags.contains(.command))
    }
  }

  final class MacCommitHistoryCell: NSTableCellView {
    let card = PullRequestCommitCard(frame: .zero)
    private var sha = ""
    private var open: (@MainActor (String) -> Void)?
    private var openInTab: (@MainActor (String) -> Void)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      card.autoresizingMask = [.width, .height]
      card.frame = bounds
      card.setAccessibilityElement(false)
      addSubview(card)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ commit: PullRequestCommitRow, style: PullRequestCommitCard.Style,
      history: PullRequestCommitHistory, now: Date
    ) {
      let hadTabAction = openInTab != nil
      sha = commit.sha
      open = history.open
      openInTab = history.openInTab
      guard
        card.show(commit, style: style, enabled: open != nil, now: now)
          || hadTabAction != (openInTab != nil)
      else { return }
      setAccessibilityIdentifier("pr-commit-\(commit.shortSha)")
      setAccessibilityLabel(commit.historyLabel(now: now))
      setAccessibilityEnabled(open != nil)
      toolTip = commit.date?.formatted(date: .abbreviated, time: .shortened)
      let tabTitle = PullRequestCommitHistory.openInTabTitle
      setAccessibilityCustomActions(
        openInTab == nil
          ? []
          : [
            NSAccessibilityCustomAction(name: tabTitle) { [weak self] in
              self?.openTab() ?? false
            }
          ])
    }

    override func accessibilityPerformPress() -> Bool {
      guard let open else { return false }
      open(sha)
      return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      guard openInTab != nil else { return super.menu(for: event) }
      let menu = NSMenu()
      let item = menu.addItem(
        withTitle: PullRequestCommitHistory.openInTabTitle, action: #selector(openMenuCommit(_:)),
        keyEquivalent: "")
      item.target = self
      item.representedObject = sha
      return menu
    }

    @objc private func openMenuCommit(_ sender: NSMenuItem) {
      if let id = sender.representedObject as? String { openInTab?(id) }
    }

    private func openTab() -> Bool {
      guard let openInTab else { return false }
      openInTab(sha)
      return true
    }
  }
#endif
