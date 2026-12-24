import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The sort menu's orders, as the table's sortable columns.
enum UsageSessionSort: String, CaseIterable, Identifiable {
  case recent
  case cost
  case title

  var id: Self { self }

  var title: String {
    switch self {
    case .recent: "Last active"
    case .cost: "Cost"
    case .title: "Session"
    }
  }

  /// The table order: newest, costliest, or A to Z first.
  var order: [KeyPathComparator<UsageSessionRow>] {
    switch self {
    case .recent: [KeyPathComparator(\UsageSessionRow.updatedAt, order: .reverse)]
    case .cost: [KeyPathComparator(\UsageSessionRow.costUSD, order: .reverse)]
    case .title: [KeyPathComparator(\UsageSessionRow.title)]
    }
  }

  /// The choice a table order starts with; another column reads as Last active.
  init(_ order: [KeyPathComparator<UsageSessionRow>]) {
    guard let first = order.first else {
      self = .recent
      return
    }
    // The same column in either direction (the wide table can flip it).
    self =
      Self.allCases.first { sort in
        sort.order.contains { column in
          var flipped = column
          flipped.order = first.order
          return flipped == first
        }
      } ?? .recent
  }
}

/// An adaptive session list. Compact rows show the model, harness and date under the title.
struct UsageSessionList {
  let sessions: [UsageSessionRow]
  let sortOrder: NativeValue<[KeyPathComparator<UsageSessionRow>]>
  let openSession: (@MainActor (String) -> Void)?
  var compact = true

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    let view = UsageSessionContent(frame: .zero)
    view.show(self, in: context)
    return view
  }

  func picker(in context: NativeViewContext) -> NativeView {
    context.formChoice(
      "Sort by",
      selection: NativeValue(
        get: { UsageSessionSort(sortOrder.value) },
        set: { order in
          if order.order != sortOrder.value { sortOrder.value = order.order }
        }), options: UsageSessionSort.allCases.map { ($0, $0.title) },
      identifier: "usage-sessions-sort")
  }

  func row(_ session: UsageSessionRow, in context: NativeViewContext) -> NativeView {
    let title = contentLabel(
      session.title, font: context.font(.body), color: context.controlAccent, lines: 2)
    let relative = session.updatedAt.formatted(
      .relative(presentation: .named).locale(context.locale))
    let info = "\(session.model) · \(session.harness) · \(relative)"
    let detail = contentLabel(info, font: context.font(.caption1), color: .secondaryText, lines: 1)
    let label = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium),
      alignment: .center)
    label.append(NativeStack(spacing: Theme.Spacing.tiny, views: [title, detail]), share: 1)
    label.append(
      contentLabel(
        session.costText,
        font: .monospacedDigitSystemFont(ofSize: context.font(.body).pointSize, weight: .regular)))
    let button = PressableContent(
      label, label: "\(session.title), \(info), \(session.costText)",
      in: context
    ) { openSession?(session.id) }
    button.button.isEnabled = context.isEnabled && openSession != nil
    button.button.identify("usage-session-\(session.id)")
    return button
  }
}

private final class UsageTableSlot: NativeSlot {
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    #if os(macOS)
      if let table = content as? BoundControl<MacUsageSessionsTable> {
        let height = max(240, min(680, CGFloat(table.configuration.sessions.count) * 28 + 40))
        return CGSize(width: limit.width ?? 640, height: height)
      }
    #endif
    return super.preferredSize(in: limit)
  }
}

final class UsageSessionContent: NativeSlot {
  private let sort = NativeSlot()
  private let table = UsageTableSlot(frame: .zero)
  private var listView: UsageNativeSessionList?

  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack(spacing: Theme.Spacing.small, views: [sort, table])
    identify("usage-sessions")
  }

  func show(_ input: UsageSessionList, in context: NativeViewContext) {
    #if os(macOS)
      sort.isHidden = !input.compact
      if input.compact {
        sort.content = input.picker(in: context)
        let list = listView ?? UsageNativeSessionList(scrolls: false)
        listView = list
        list.show(input, in: context)
        table.content = list
      } else {
        sort.content = nil
        listView = nil
        let model = MacUsageSessionsTable(
          sessions: input.sessions, order: input.sortOrder, open: input.openSession)
        table.mount(model, in: context)
      }
    #else
      sort.content = input.compact ? input.picker(in: context) : input.columnHeadings(in: context)
      let list = listView ?? UsageNativeSessionList(scrolls: true)
      listView = list
      list.show(input, in: context)
      table.content = list
    #endif
    invalidateMeasurement()
  }
}

private final class UsageNativeSessionList: NativeLayoutView {
  private let list: NativeListView<Int, String>
  private var input: UsageSessionList?
  private var sessionsByID: [String: UsageSessionRow] = [:]
  private var context = NativeViewContext()
  private var backdrop: ThemeBackdrop?

  init(scrolls: Bool) {
    list = NativeListView(
      style: .plain, scrolls: scrolls,
      rowHeight: .measured(estimated: 68) { _, _ in 68 })
    super.init(frame: .zero)
    list.selectionMode = .none
    list.highlightStyle = .none
    list.showsSeparators = true
    list.allowsInnerControlFocus = true
    list.acceptsFirstResponder = false
    if scrolls { list.maximumHeight = 650 }
    list.rowHeight = .measured(estimated: 68) { [weak self] id, width in
      guard let self, let input = self.input, let session = self.sessionsByID[id] else {
        return 68
      }
      return max(44, ceil(self.rowView(for: session, input: input).contentSizeThatFits(width: width).height))
    }
    list.makeRow = { _ in NativeSlot(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let slot = view as? NativeSlot, let input = self.input,
        let session = self.sessionsByID[id]
      else { return }
      slot.content = self.rowView(for: session, input: input)
    }
    #if os(iOS)
      list.tableView.accessibilityLabel = "Sessions"
    #else
      list.tableView.setAccessibilityLabel("Sessions")
    #endif
    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: UsageSessionList, in context: NativeViewContext) {
    let layoutChanged = input?.compact != next.compact
    input = next
    self.context = context
    sessionsByID = Dictionary(
      next.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    #if os(macOS)
      if backdrop == nil {
        let card = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
        addSubview(card, positioned: .below, relativeTo: list)
        backdrop = card
      } else {
        backdrop?.configure(.card(), in: context)
      }
    #endif
    list.apply(rows: next.sessions.map(\.id), forceReload: layoutChanged)
    if layoutChanged { list.invalidateRowHeights() }
    invalidateMeasurement()
  }

  private func rowView(for session: UsageSessionRow, input: UsageSessionList) -> NativeView {
    #if os(iOS)
      return input.tableRow(session, in: context)
    #else
      return input.row(session, in: context)
    #endif
  }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = list.preferredSize(in: limit)
    #if os(iOS)
      return CGSize(width: size.width, height: max(140, min(650, size.height)))
    #else
      return size
    #endif
  }

  override func arrange(in rect: CGRect) {
    backdrop?.place(in: rect)
    list.place(in: rect)
  }
}

#if os(iOS)
  extension UsageSessionList {
    private enum Column: String, CaseIterable {
      case title = "Session"
      case model = "Model"
      case harness = "Harness"
      case last = "Last active"
      case cost = "Cost"

      var comparator: KeyPathComparator<UsageSessionRow> {
        switch self {
        case .title: KeyPathComparator(\UsageSessionRow.title)
        case .model: KeyPathComparator(\UsageSessionRow.model)
        case .harness: KeyPathComparator(\UsageSessionRow.harness)
        case .last: KeyPathComparator(\UsageSessionRow.updatedAt)
        case .cost: KeyPathComparator(\UsageSessionRow.costUSD)
        }
      }

      var share: CGFloat { self == .title ? 2 : 1 }
    }

    fileprivate func columnHeadings(in context: NativeViewContext) -> NativeView {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      for column in Column.allCases {
        var current = column.comparator
        current.order = sortOrder.value.first?.order ?? .forward
        let active = sortOrder.value.first == current
        let symbol = active ? (current.order == .forward ? "chevron.up" : "chevron.down") : nil
        let title = ContentAction(column.rawValue, symbol: symbol, in: context) {
          var next = column.comparator
          if active && current.order == .forward { next.order = .reverse }
          sortOrder.value = [next]
        }
        row.append(title, share: column.share)
      }
      return row
    }

    fileprivate func tableRow(_ session: UsageSessionRow, in context: NativeViewContext)
      -> NativeView
    {
      if compact { return row(session, in: context) }
      let row = NativeStack(
        .horizontal, spacing: Theme.Spacing.small,
        insets: .init(horizontal: 0, vertical: Theme.Spacing.small), alignment: .center)
      for column in Column.allCases {
        let label: NativeView
        switch column {
        case .title:
          let action = ContentAction(session.title, in: context) { openSession?(session.id) }
          action.isEnabled = context.isEnabled && openSession != nil
          label = action
        case .model: label = contentLabel(session.model, font: context.font(.body), lines: 1)
        case .harness: label = contentLabel(session.harness, font: context.font(.body), lines: 1)
        case .last:
          let date = session.updatedAt.formatted(
            .relative(presentation: .named).locale(context.locale))
          label = contentLabel(date, font: context.font(.body))
        case .cost:
          label = contentLabel(
            session.costText,
            font: .monospacedDigitSystemFont(
              ofSize: context.font(.body).pointSize, weight: .regular))
        }
        row.append(label, share: column.share)
      }
      return row
    }
  }
#endif

// MARK: - MacUsageSessionsTable

#if os(macOS)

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
