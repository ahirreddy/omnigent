#if os(macOS)
  import AppKit

  final class SessionlessTabList: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let table = SessionlessTabTable()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private var options: [SessionlessTabOption] = []
    private var filtered: [SessionlessTabOption] = []
    private var query = ""
    private var active = true
    private var locale: Locale?
    private var choose: ((String) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("session"))
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      table.headerView = nil
      table.style = .plain
      table.rowHeight = 42
      table.intercellSpacing = NSSize(width: 0, height: 2)
      table.backgroundColor = .clear
      table.dataSource = self
      table.delegate = self
      table.activate = { [weak self] in self?.activateSelection() }
      let scroll = NSScrollView()
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.drawsBackground = false
      scroll.documentView = table
      scroll.frame = bounds
      scroll.autoresizingMask = [.width, .height]
      addSubview(scroll)
      empty.alignment = .center
      empty.textColor = .secondaryLabelColor
      empty.translatesAutoresizingMaskIntoConstraints = false
      addSubview(empty)
      NSLayoutConstraint.activate([
        empty.centerYAnchor.constraint(equalTo: centerYAnchor),
        empty.leadingAnchor.constraint(equalTo: leadingAnchor),
        empty.trailingAnchor.constraint(equalTo: trailingAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ options: [SessionlessTabOption], enabled: Bool, locale: Locale,
      choose: @escaping (String) -> Void
    ) {
      self.choose = choose
      guard self.options != options || active != enabled || self.locale != locale else { return }
      self.options = options
      active = enabled
      self.locale = locale
      table.setAccessibilityLabel(String(localized: "Sessions", locale: locale))
      refresh()
    }

    func filter(_ value: String) {
      guard query != value else { return }
      query = value
      refresh()
    }

    private func refresh() {
      let selected =
        filtered.indices.contains(table.selectedRow) ? filtered[table.selectedRow].id : nil
      filtered = query.isEmpty ? options : options.filter { $0.matches(query) }
      table.reloadData()
      if let selected, let row = filtered.firstIndex(where: { $0.id == selected }) {
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      } else {
        table.deselectAll(nil)
        if !filtered.isEmpty { table.scrollRowToVisible(0) }
      }
      empty.isHidden = !filtered.isEmpty
      empty.stringValue =
        query.isEmpty
        ? String(
          localized: "Open or create a session to use its remote browser.",
          locale: locale ?? .current)
        : String(localized: "No matching sessions.", locale: locale ?? .current)
    }

    func move(_ delta: Int) {
      guard active, !filtered.isEmpty else { return }
      let current = table.selectedRow
      let row = current < 0 ? 0 : min(filtered.count - 1, max(0, current + delta))
      table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      table.scrollRowToVisible(row)
    }

    func activateSelection() {
      let index = max(table.selectedRow, 0)
      guard filtered.indices.contains(index) else { return }
      activate(filtered[index].id)
    }

    private func activate(_ id: String) {
      guard active, filtered.contains(where: { $0.id == id }) else { return }
      choose?(id)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { active }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard filtered.indices.contains(row) else { return nil }
      let reuse = NSUserInterfaceItemIdentifier("newtab-session-row")
      let button =
        tableView.makeView(withIdentifier: reuse, owner: self) as? SessionlessTabButton
        ?? SessionlessTabButton()
      button.identifier = reuse
      button.show(filtered[row], enabled: active, locale: locale ?? .current)
      button.choose = { [weak self] id in self?.activate(id) }
      return button
    }
  }

  final class SessionlessTabTable: NSTableView {
    var activate: (() -> Void)?

    override func keyDown(with event: NSEvent) {
      if event.keyCode == 36 || event.keyCode == 76 {
        activate?()
      } else {
        super.keyDown(with: event)
      }
    }
  }

  private final class SessionlessTabButton: MacActionButton {
    private let name = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")
    private var sessionID = ""
    var choose: ((String) -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      title = ""
      isBordered = false
      target = self
      action = #selector(openSession)
      name.font = .preferredFont(forTextStyle: .body)
      path.font = .preferredFont(forTextStyle: .caption1)
      for label in [name, path] {
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        addSubview(label)
      }
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let width = max(0, bounds.width - 12)
      let titleHeight = name.intrinsicContentSize.height
      name.frame = CGRect(x: 6, y: 4, width: width, height: titleHeight)
      path.frame = CGRect(
        x: 6, y: 6 + titleHeight, width: width, height: path.intrinsicContentSize.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    func show(_ option: SessionlessTabOption, enabled: Bool, locale: Locale) {
      sessionID = option.id
      isEnabled = enabled
      name.stringValue =
        option.title.isEmpty ? String(localized: "Untitled session", locale: locale) : option.title
      path.stringValue = option.workspace.isEmpty ? option.id : option.workspace
      name.textColor = enabled ? .labelColor : .disabledControlTextColor
      path.textColor = enabled ? .secondaryLabelColor : .disabledControlTextColor
      let id = "newtab-remote-session/" + option.id
      let label = name.stringValue + ", " + path.stringValue
      setAccessibilityIdentifier(id)
      cell?.setAccessibilityIdentifier(id)
      setAccessibilityLabel(label)
      cell?.setAccessibilityLabel(label)
    }

    @objc private func openSession() { if isEnabled { choose?(sessionID) } }
  }
#endif
