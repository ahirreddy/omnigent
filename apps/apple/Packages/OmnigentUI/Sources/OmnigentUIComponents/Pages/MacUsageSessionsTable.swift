#if os(macOS)
  import AppKit
  import OmnigentPlatform

  /// A non-editable table field centres its single line within the standard row.
  private final class UsageValueFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds bounds: NSRect) -> NSRect {
      var rect = super.drawingRect(forBounds: bounds)
      let height = min(rect.height, cellSize.height)
      rect.origin.y += floor((rect.height - height) / 2)
      rect.size.height = height
      return rect
    }
  }

  struct MacUsageSessionsTable: NativeControlConfiguration {
    let sessions: [UsageSessionRow]
    @NativeValue var order: [KeyPathComparator<UsageSessionRow>]
    let open: (@MainActor (String) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }
    typealias Control = NSScrollView
    func makeControl(context: Context) -> NSScrollView { context.coordinator.scroll }
    func refresh(_ scroll: NSScrollView, context: Context) {
      context.coordinator.apply(self, environment: context.environment)
    }
    static func releaseControl(_ scroll: NSScrollView, coordinator: Coordinator) {
      coordinator.stopClock()
    }

    enum Column: String, CaseIterable {
      case title, model, harness, updatedAt, cost

      var heading: String.LocalizationValue {
        switch self {
        case .title: "Session"
        case .model: "Model"
        case .harness: "Harness"
        case .updatedAt: "Last active"
        case .cost: "Cost"
        }
      }

      var comparator: KeyPathComparator<UsageSessionRow> {
        switch self {
        case .title: KeyPathComparator(\UsageSessionRow.title)
        case .model: KeyPathComparator(\UsageSessionRow.model)
        case .harness: KeyPathComparator(\UsageSessionRow.harness)
        case .updatedAt: KeyPathComparator(\UsageSessionRow.updatedAt)
        case .cost: KeyPathComparator(\UsageSessionRow.costUSD)
        }
      }
    }

  }

  extension MacUsageSessionsTable {
    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
      let scroll = NSScrollView()
      private let table = NSTableView()
      private var model: MacUsageSessionsTable?
      private var rows: [UsageSessionRow] = []
      private var order: [KeyPathComparator<UsageSessionRow>] = []
      private var locale: Locale?
      private var enabled = false
      private var font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
      private var costFont = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.systemFontSize, weight: .regular)
      private var direction: NSUserInterfaceLayoutDirection = .leftToRight
      private var applyingOrder = false
      private var clock: Timer?

      override init() {
        super.init()
        table.style = .inset
        table.rowSizeStyle = .custom
        table.rowHeight = 24
        table.intercellSpacing = NSSize(width: 17, height: 0)
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityIdentifier("usage-sessions")
        for field in Column.allCases {
          let column = NSTableColumn(identifier: .init(field.rawValue))
          column.minWidth = field == .cost ? 60 : 10
          column.width = field == .cost ? 80 : 100
          column.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: true)
          table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.documentView = table
      }

      func apply(_ next: MacUsageSessionsTable, environment: NativeViewContext) {
        let newOrder = next.order
        let changed = model?.sessions != next.sessions || order != newOrder
        let canOpen = next.open != nil && environment.isEnabled
        let nextFont = environment.font(.body, weight: .regular)
        let appearanceChanged =
          locale != environment.locale || enabled != canOpen
          || font != nextFont || direction != environment.layoutDirection
        if appearanceChanged {
          font = nextFont
          costFont = .monospacedDigitSystemFont(
            ofSize: font.pointSize,
            weight: environment.legibilityWeight == .bold ? .semibold : .regular)
          direction = environment.layoutDirection
          table.userInterfaceLayoutDirection = direction
          table.rowHeight = max(24, ceil(font.ascender - font.descender + font.leading) + 8)
        }
        model = next
        enabled = canOpen
        if table.isEnabled != environment.isEnabled { table.isEnabled = environment.isEnabled }
        if locale != environment.locale {
          locale = environment.locale
          for (column, field) in zip(table.tableColumns, Column.allCases) {
            column.title = String(localized: field.heading, locale: environment.locale)
          }
        }
        if order != newOrder {
          order = newOrder
          applyingOrder = true
          table.sortDescriptors = newOrder.compactMap { sort in
            for field in Column.allCases {
              var comparator = field.comparator
              comparator.order = sort.order
              if comparator == sort {
                return NSSortDescriptor(key: field.rawValue, ascending: sort.order == .forward)
              }
            }
            return nil
          }
          applyingOrder = false
        }
        if changed { show(next.sessions.sorted(using: newOrder)) }
        if changed || appearanceChanged { refreshVisible() }
      }

      private func show(_ next: [UsageSessionRow]) {
        let reordered = rows.count != next.count || !zip(rows, next).allSatisfy { $0.id == $1.id }
        guard reordered else {
          rows = next
          return
        }
        let window = unsafe table.window
        let responder = window?.firstResponder as? MacPressButton
        let focused = responder.flatMap { button in
          let index = table.row(for: button)
          return rows.indices.contains(index) ? rows[index].id : nil
        }
        rows = next
        table.reloadData()
        guard let focused, let window else { return }
        // Revealing the title can scroll the page. Wait until the rows have their new frames.
        Task { @MainActor [weak self, weak window, weak responder] in
          guard let self, let window, unsafe table.window === window,
            window.firstResponder === responder || window.firstResponder === window
              || window.firstResponder === table
          else { return }
          restoreFocus(focused, in: window)
        }
      }

      private func restoreFocus(_ id: String, in window: NSWindow) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else {
          window.makeFirstResponder(table)
          return
        }
        table.scrollRowToVisible(index)
        scroll.scrollToVisible(scroll.convert(table.rect(ofRow: index), from: table))
        if let button = table.view(atColumn: 0, row: index, makeIfNecessary: true) {
          window.makeFirstResponder(button)
        }
      }

      func stopClock() {
        clock?.invalidate()
        clock = nil
      }

      func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

      func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        guard !applyingOrder, let model else { return }
        let descriptors = tableView.sortDescriptors
        let newOrder: [KeyPathComparator<UsageSessionRow>] = descriptors.compactMap { descriptor in
          guard let key = descriptor.key, let field = Column(rawValue: key) else { return nil }
          var comparator = field.comparator
          comparator.order = descriptor.ascending ? .forward : .reverse
          return comparator
        }
        if model.order != newOrder { model.order = newOrder }
      }

      func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

      func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView?
      {
        guard let column, let field = Column(rawValue: column.identifier.rawValue),
          rows.indices.contains(row)
        else { return nil }
        let view =
          table.makeView(withIdentifier: column.identifier, owner: self)
          ?? makeCell(field)
        view.identifier = column.identifier
        configure(view, field, row: row)
        return view
      }

      private func makeCell(_ field: Column) -> NSView {
        if field == .title {
          let button = MacPressButton(frame: .zero)
          button.alignment = .left
          button.isBordered = false
          button.font = .systemFont(ofSize: NSFont.systemFontSize)
          button.lineBreakMode = .byTruncatingTail
          button.contentTintColor = .controlAccentColor
          button.target = self
          button.action = #selector(openSession(_:))
          return button
        }
        let label = NSTextField(labelWithString: "")
        label.cell = UsageValueFieldCell(textCell: "")
        label.isEditable = false
        label.isSelectable = false
        label.isBordered = false
        label.drawsBackground = false
        label.lineBreakMode = .byTruncatingTail
        label.font =
          field == .cost
          ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
          : .systemFont(ofSize: NSFont.systemFontSize)
        return label
      }

      @objc private func openSession(_ sender: NSButton) {
        let row = table.row(for: sender)
        if enabled, rows.indices.contains(row) { model?.open?(rows[row].id) }
      }

      private func configure(_ view: NSView, _ field: Column, row index: Int) {
        let row = rows[index]
        if let button = view as? NSButton {
          button.font = font
          button.alignment = direction == .rightToLeft ? .right : .left
          show(row.title, on: button)
          return
        }
        guard let label = view as? NSTextField else { return }
        label.font = field == .cost ? costFont : font
        label.alignment = direction == .rightToLeft ? .right : .left
        let text: String
        switch field {
        case .title: return
        case .model: text = row.model
        case .harness: text = row.harness
        case .cost: text = row.costText
        case .updatedAt:
          let now = Date.now
          let style = Date.AnchoredRelativeFormatStyle(
            anchor: row.updatedAt, presentation: .named, locale: locale ?? .current)
          text = style.format(now)
          if let next = style.discreteInput(after: now) { wake(at: next) }
        }
        if label.stringValue != text { label.stringValue = text }
      }

      private func show(_ title: String, on button: NSButton) {
        if button.title != title { button.title = title }
        if button.isEnabled != enabled {
          // Disabling the responder advances the key loop; do that after the page has updated.
          if !enabled, unsafe button.window?.firstResponder === button {
            Task { @MainActor [weak self, weak button] in
              if self?.enabled == false { button?.isEnabled = false }
            }
          } else {
            button.isEnabled = enabled
          }
        }
      }

      private func wake(at date: Date) {
        if let clock, clock.fireDate <= date { return }
        stopClock()
        let next = Timer(
          fireAt: max(date, .now.addingTimeInterval(0.05)), interval: 0, target: self,
          selector: #selector(tick), userInfo: nil, repeats: false)
        clock = next
        RunLoop.main.add(next, forMode: .common)
      }

      @objc private func tick() {
        clock = nil
        refreshVisible(dateOnly: true)
      }

      private func refreshVisible(dateOnly: Bool = false) {
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0, range.location < rows.count else { return }
        for row in range.location..<min(NSMaxRange(range), rows.count) {
          for (index, field) in Column.allCases.enumerated() where !dateOnly || field == .updatedAt
          {
            if let view = table.view(atColumn: index, row: row, makeIfNecessary: false) {
              configure(view, field, row: row)
            }
          }
        }
      }
    }
  }
#endif
