#if os(macOS)
  import AppKit
  import OmnigentPlatform

  struct MacRewindList: NativeControlConfiguration {
    let prompts: [RewindPickerState.Prompt]
    @NativeValue var query: String
    let older: RewindPickerState.Older
    let olderTitle: String?
    let actions: RewindPickerActions
    var rowHeight: CGFloat {
      max(25, ceil(NSFont.preferredFont(forTextStyle: .body).pointSize + 12))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }

    func refresh(_ view: NSScrollView, context: Context) {
      context.coordinator.show(self, environment: context.environment)
    }

    final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
      private let table = RewindTable()
      private var source: MacRewindList?
      private var matches: [RewindPickerState.Prompt] = []
      private var locale = Locale.current
      private var lastQuery: String?
      private var mirrored = false
      private var enabled = true
      lazy var scroll: NSScrollView = {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: .init("prompt"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(chooseClicked)
        table.choose = { [weak self] in _ = self?.choose($0) }
        table.setAccessibilityIdentifier("rewind-prompts")
        scroll.documentView = table
        return scroll
      }()

      func show(_ next: MacRewindList, environment: NativeViewContext) {
        let previous = source
        source = next
        let query = next.query
        let edited = lastQuery != query
        lastQuery = query
        let changed = edited || previous?.prompts != next.prompts
        let heightChanged = table.rowHeight != next.rowHeight
        if heightChanged { table.rowHeight = next.rowHeight }
        let styleChanged =
          heightChanged || locale != environment.locale || enabled != environment.isEnabled
          || mirrored != (environment.layoutDirection == .rightToLeft)
        enabled = environment.isEnabled
        locale = environment.locale
        mirrored = environment.layoutDirection == .rightToLeft
        guard changed || styleChanged || previous?.older != next.older else { return }
        let old = matches
        let selected = prompt(at: table.selectedRow)?.id
        if changed { matches = RewindPickerState.matching(next.prompts, query: query) }
        if previous != nil, !styleChanged, previous?.older == next.older, matches == old { return }
        let keepsRows = !changed || (!old.isEmpty && matches.starts(with: old))
        guard previous != nil, !edited, keepsRows else {
          reload(selecting: selected, scrollToStart: edited)
          return
        }
        let hasFooter = next.olderTitle != nil
        appendRows(after: old.count, hadFooter: previous?.olderTitle != nil, hasFooter: hasFooter)
        if styleChanged {
          table.enumerateAvailableRowViews { view, row in
            if let cell = view.view(atColumn: 0) as? RewindCell { self.configure(cell, at: row) }
          }
        } else if previous?.older != next.older, hasFooter {
          let row = table.numberOfRows - 1
          if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? RewindCell {
            configure(cell, at: row)
          }
        }
      }

      private func reload(selecting id: String?, scrollToStart: Bool) {
        table.reloadData()
        if let id, let index = matches.firstIndex(where: { $0.id == id }) {
          table.selectRowIndexes(IndexSet(integer: index + 1), byExtendingSelection: false)
        } else {
          table.deselectAll(nil)
        }
        if scrollToStart { table.scrollRowToVisible(0) }
      }

      private func appendRows(after previousCount: Int, hadFooter: Bool, hasFooter: Bool) {
        guard previousCount != matches.count || hadFooter != hasFooter else { return }
        let from = previousCount + 1
        let to = matches.count + 1
        table.beginUpdates()
        if hadFooter && !hasFooter { table.removeRows(at: [from], withAnimation: []) }
        if from < to { table.insertRows(at: IndexSet(integersIn: from..<to), withAnimation: []) }
        if !hadFooter && hasFooter { table.insertRows(at: [to], withAnimation: []) }
        table.endUpdates()
      }

      private func prompt(at row: Int) -> RewindPickerState.Prompt? {
        row > 0 && row <= matches.count ? matches[row - 1] : nil
      }

      private func isOlder(_ row: Int) -> Bool {
        source?.olderTitle != nil && row == matches.count + 1
      }

      func numberOfRows(in tableView: NSTableView) -> Int {
        1 + matches.count + (source?.olderTitle == nil ? 0 : 1)
      }

      func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        row == 0 && !matches.isEmpty
      }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        enabled && (prompt(at: row) != nil || (isOlder(row) && source?.older != .loading))
      }

      func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        tableView.rowHeight + (row == 0 && !matches.isEmpty ? 3 : 0)
      }

      @objc private func chooseClicked() { choose(table.clickedRow) }

      @discardableResult private func choose(_ row: Int) -> Bool {
        guard enabled, let source else { return false }
        if let prompt = prompt(at: row) {
          source.actions.choose(prompt.id)
        } else if isOlder(row), source.older != .loading {
          source.actions.loadOlder()
        } else {
          return false
        }
        return true
      }

      func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
        -> NSView?
      {
        let identifier = NSUserInterfaceItemIdentifier("rewind-row")
        let cell =
          tableView.makeView(withIdentifier: identifier, owner: nil) as? RewindCell ?? RewindCell()
        cell.identifier = identifier
        configure(cell, at: row)
        cell.activate = { [weak self, weak cell] in
          guard let self, let cell else { return false }
          return choose(table.row(for: cell))
        }
        return cell
      }

      private func configure(_ cell: RewindCell, at row: Int) {
        cell.userInterfaceLayoutDirection = mirrored ? .rightToLeft : .leftToRight
        if let prompt = prompt(at: row) {
          cell.show(
            RewindPickerSheet.label(prompt),
            symbol: RewindPickerSheet.isAttachmentOnly(prompt) ? "paperclip" : "text.bubble",
            id: "rewind-prompt-\(prompt.id)",
            color: enabled ? .labelColor : .disabledControlTextColor, enabled: enabled)
        } else if isOlder(row), let source, let title = source.olderTitle {
          let available = enabled && source.older != .loading
          cell.show(
            title, symbol: "clock.arrow.circlepath", id: "rewind-load-older",
            color: available ? .controlAccentColor : .disabledControlTextColor, enabled: available)
        } else {
          let text =
            matches.isEmpty
            ? String(localized: "No prompts to rewind to", locale: locale)
            : String(localized: "Continue from just before", locale: locale)
          cell.show(
            text, symbol: nil, id: nil, color: .secondaryLabelColor, enabled: false)
        }
      }
    }
  }

  private final class RewindTable: NSTableView {
    var choose: ((Int) -> Void)?
    override func keyDown(with event: NSEvent) {
      if selectedRow >= 0, [36, 49, 76].contains(event.keyCode),
        event.modifierFlags.isDisjoint(with: [.command, .control, .shift, .option])
      {
        choose?(selectedRow)
      } else {
        super.keyDown(with: event)
      }
    }
  }

  private final class RewindCell: NSTableCellView {
    private let title = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var mirrored: Bool { userInterfaceLayoutDirection == .rightToLeft }
    var activate: (() -> Bool)?

    override init(frame: NSRect) {
      super.init(frame: frame)
      title.lineBreakMode = .byTruncatingTail
      addSubview(title)
      addSubview(icon)
      setAccessibilityElement(true)
      setAccessibilityChildren([])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ text: String, symbol: String?, id: String?, color: NSColor, enabled: Bool
    ) {
      title.stringValue = text
      title.textColor = color
      title.font =
        id == nil ? .preferredFont(forTextStyle: .subheadline) : .preferredFont(forTextStyle: .body)
      title.alignment = mirrored ? .right : .left
      icon.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
      icon.contentTintColor = id == "rewind-load-older" ? color : .secondaryLabelColor
      setAccessibilityRole(id == nil ? .staticText : .button)
      setAccessibilityLabel(text)
      setAccessibilityIdentifier(id)
      setAccessibilityEnabled(enabled || id == nil)
      needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool { activate?() ?? false }

    override func layout() {
      super.layout()
      let inset = Theme.Spacing.small
      let symbolWidth: CGFloat = 16
      let leading = inset + (icon.image == nil ? 0 : symbolWidth + Theme.Spacing.small)
      let width = max(0, bounds.width - leading - inset)
      let height = ceil(title.intrinsicContentSize.height)
      title.frame = NSRect(
        x: mirrored ? inset : leading, y: floor((bounds.height - height) / 2), width: width,
        height: height)
      icon.frame = NSRect(
        x: mirrored ? bounds.width - inset - symbolWidth : inset,
        y: floor((bounds.height - symbolWidth) / 2), width: symbolWidth, height: symbolWidth)
    }
  }
#endif
