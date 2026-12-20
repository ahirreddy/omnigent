#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacLinkedPullRequestList: NativeControlConfiguration {
    let source: PullRequestList
    let now: Date
    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.update(source, appearance: .init(context.environment), now: now)
    }

    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
      let table = LinkedRequestTable()
      private var source: PullRequestList?
      private var appearance: LinkedPullRequestFace.Appearance?
      private var now = Date.now
      lazy var scroll: NSScrollView = {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = true
        table.rowHeight = 52
        table.backgroundColor = .clear
        let column = NSTableColumn(identifier: .init("linked-request"))
        column.minWidth = 0
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("Linked pull requests")
        table.activate = { [weak self] index in
          guard let source = self?.source, source.pullRequests.indices.contains(index) else {
            return
          }
          source.activation(for: source.pullRequests[index])()
        }
        scroll.documentView = table
        return scroll
      }()

      func update(_ next: PullRequestList, appearance: LinkedPullRequestFace.Appearance, now: Date)
      {
        let previous = source
        source = next
        self.appearance = appearance
        self.now = now
        if let previous {
          if !previous.pullRequests.elementsEqual(next.pullRequests, by: { $0.id == $1.id }) {
            MacTableRowChanges(
              from: previous.pullRequests.map(\.id), to: next.pullRequests.map(\.id)
            ).apply(to: table)
          }
        } else {
          table.reloadData()
        }
        table.enumerateAvailableRowViews { row, index in
          if let cell = row.view(atColumn: 0) as? MacLinkedRequestCell {
            self.show(cell, index: index)
          }
        }
      }

      func numberOfRows(in tableView: NSTableView) -> Int { source?.pullRequests.count ?? 0 }
      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        guard source?.pullRequests.indices.contains(row) == true else { return nil }
        let id = NSUserInterfaceItemIdentifier("linked-request-cell")
        let cell =
          tableView.makeView(withIdentifier: id, owner: nil) as? MacLinkedRequestCell
          ?? MacLinkedRequestCell()
        cell.identifier = id
        show(cell, index: row)
        return cell
      }

      func tableView(_ tableView: NSTableView, typeSelectStringFor column: NSTableColumn?, row: Int)
        -> String?
      {
        guard let source, source.pullRequests.indices.contains(row) else { return nil }
        return source.pullRequests[row].title
      }

      func tableViewColumnDidResize(_ notification: Notification) {
        table.enumerateAvailableRowViews { row, _ in
          (row.view(atColumn: 0) as? MacLinkedRequestCell)?.measure(
            width: self.table.tableColumns.first?.width ?? 0)
        }
      }

      private func show(_ cell: MacLinkedRequestCell, index: Int) {
        guard let source, let appearance, source.pullRequests.indices.contains(index) else {
          return
        }
        cell.show(source.pullRequests[index], source: source, appearance: appearance, now: now)
        cell.measure(width: table.tableColumns.first?.width ?? 0)
      }
    }
  }

  final class LinkedRequestTable: NSTableView {
    var activate: ((Int) -> Void)?
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?)
      -> Bool
    {
      if responder is InspectorMenuButton { return true }
      return super.validateProposedFirstResponder(responder, for: event)
    }

    override func keyDown(with event: NSEvent) {
      guard selectedRow >= 0, ["\r", " ", "\u{3}"].contains(event.charactersIgnoringModifiers),
        event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
      else {
        super.keyDown(with: event)
        return
      }
      activate?(selectedRow)
    }
  }

  final class MacLinkedRequestCell: NSTableCellView {
    let face = LinkedPullRequestFace()
    let primary = InspectorMenuButton()
    let more = InspectorMenuButton()
    private var open: (() -> Void)?
    private var commands: [PullRequestList.Command] = []
    private static let menuWidth: CGFloat = 26

    override init(frame: NSRect) {
      super.init(frame: frame)
      for view in [face, primary, more] {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
      }
      for button in [primary, more] {
        button.isBordered = false
        button.target = self
        button.menuProvider = { [weak self] in self?.actionsMenu() }
      }
      primary.title = ""
      primary.action = #selector(activate)
      more.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
      more.imagePosition = .imageOnly
      more.action = #selector(showActions)
      more.toolTip = "More actions"
      let edge = Theme.Spacing.small
      NSLayoutConstraint.activate([
        face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: edge),
        face.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -edge),
        face.topAnchor.constraint(equalTo: topAnchor, constant: edge),
        face.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -edge),
        primary.leadingAnchor.constraint(equalTo: leadingAnchor),
        primary.trailingAnchor.constraint(equalTo: more.leadingAnchor),
        primary.topAnchor.constraint(equalTo: topAnchor),
        primary.bottomAnchor.constraint(equalTo: bottomAnchor),
        more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -edge),
        more.widthAnchor.constraint(equalToConstant: Self.menuWidth),
        more.topAnchor.constraint(equalTo: topAnchor, constant: edge),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func measure(width: CGFloat) {
      face.measure(width: max(1, width - 3 * Theme.Spacing.small - Self.menuWidth))
    }

    func show(
      _ item: PullRequestSummary, source: PullRequestList,
      appearance: LinkedPullRequestFace.Appearance, now: Date
    ) {
      face.show(item, extras: source.rows[item.url], appearance: appearance, now: now)
      open = source.activation(for: item)
      commands = source.commands(for: item)
      primary.toolTip = item.url
      primary.setAccessibilityIdentifier("pr-\(item.id)")
      primary.setAccessibilityLabel(face.spoken)
      primary.setAccessibilityHelp(
        ([item.url, face.hints].filter { !$0.isEmpty }).joined(separator: "\n"))
      more.setAccessibilityIdentifier("pr-actions-\(item.id)")
      more.setAccessibilityLabel("Actions for \(item.numberLabel)")
    }

    @objc private func activate() { open?() }
    @objc private func showActions() {
      actionsMenu()?.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    override func menu(for event: NSEvent) -> NSMenu? { actionsMenu() }

    private func actionsMenu() -> NSMenu? {
      guard !commands.isEmpty else { return nil }
      let menu = NSMenu()
      for command in commands {
        if command.destructive && !menu.items.isEmpty { menu.addItem(.separator()) }
        let entry = menu.addItem(
          withTitle: command.title, action: #selector(performCommand(_:)), keyEquivalent: "")
        entry.image = NSImage(systemSymbolName: command.symbol, accessibilityDescription: nil)
        entry.target = self
        entry.representedObject = command
      }
      return menu
    }

    @objc private func performCommand(_ sender: NSMenuItem) {
      (sender.representedObject as? PullRequestList.Command)?.run()
    }
  }
#endif
