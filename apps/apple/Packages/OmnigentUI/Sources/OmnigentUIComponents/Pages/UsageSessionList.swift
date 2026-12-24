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

/// Columns shared by the wide usage table on macOS and iPadOS.
enum UsageSessionColumn: String, CaseIterable {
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

  var share: CGFloat { self == .title ? 2 : 1 }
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
        font: .monospacedDigit(size: context.font(.body).pointSize)))
    let button = PressableContent(
      label, label: "\(session.title), \(info), \(session.costText)",
      in: context
    ) { openSession?(session.id) }
    button.button.isEnabled = context.isEnabled && openSession != nil
    button.button.identify("usage-session-\(session.id)")
    return button
  }
}

final class UsageSessionContent: NativeSlot {
  private let sort = NativeSlot()
  private let table = NativeSlot(frame: .zero)
  private var listView: UsageNativeSessionList?
  #if os(macOS)
    private var macTable: MacUsageSessionsTableView?
  #endif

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
        macTable = nil
        let list = listView ?? UsageNativeSessionList(scrolls: false)
        listView = list
        list.show(input, in: context)
        table.content = list
      } else {
        sort.content = nil
        listView = nil
        let view = macTable ?? MacUsageSessionsTableView(frame: .zero)
        macTable = view
        view.apply(
          sessions: input.sessions, order: input.sortOrder, open: input.openSession,
          environment: context)
        table.content = view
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
    list.tableView.configureAccessibility(label: "Sessions")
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
    fileprivate func columnHeadings(in context: NativeViewContext) -> NativeView {
      let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
      for column in UsageSessionColumn.allCases {
        var current = column.comparator
        current.order = sortOrder.value.first?.order ?? .forward
        let active = sortOrder.value.first == current
        let symbol = active ? (current.order == .forward ? "chevron.up" : "chevron.down") : nil
        let title = ContentAction(
          String(localized: column.heading, locale: context.locale), symbol: symbol, in: context
        ) {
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
      for column in UsageSessionColumn.allCases {
        let label: NativeView
        switch column {
        case .title:
          let action = ContentAction(session.title, in: context) { openSession?(session.id) }
          action.isEnabled = context.isEnabled && openSession != nil
          label = action
        case .model: label = contentLabel(session.model, font: context.font(.body), lines: 1)
        case .harness: label = contentLabel(session.harness, font: context.font(.body), lines: 1)
        case .updatedAt:
          let date = session.updatedAt.formatted(
            .relative(presentation: .named).locale(context.locale))
          label = contentLabel(date, font: context.font(.body))
        case .cost:
          label = contentLabel(
            session.costText, font: .monospacedDigit(size: context.font(.body).pointSize))
        }
        row.append(label, share: column.share)
      }
      return row
    }
  }
#endif

// MARK: - MacUsageSessionsTableView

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

  private final class MacUsageSessionsTableView: NativeLayoutView, NSTableViewDataSource,
    NSTableViewDelegate
  {
    private let scroll = NSScrollView()
    private let table = NSTableView()
    private var sessions: [UsageSessionRow] = []
    private var rows: [UsageSessionRow] = []
    private var orderBinding: NativeValue<[KeyPathComparator<UsageSessionRow>]>?
    private var order: [KeyPathComparator<UsageSessionRow>] = []
    private var openAction: (@MainActor (String) -> Void)?
    private var locale: Locale?
    private var enabled = false
    private var font = NativeFont.systemFont(ofSize: NSFont.systemFontSize)
    private var costFont = NativeFont.monospacedDigit(size: NSFont.systemFontSize)
    private var direction: NSUserInterfaceLayoutDirection = .leftToRight
    private var applyingOrder = false
    private var clock: Timer?

    override init(frame: CGRect) {
      super.init(frame: frame)
      table.style = .inset
      table.rowSizeStyle = .custom
      table.rowHeight = 24
      table.intercellSpacing = NSSize(width: 17, height: 0)
      table.usesAlternatingRowBackgroundColors = true
      table.allowsColumnReordering = false
      table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
      table.identify("usage-sessions")
      for field in UsageSessionColumn.allCases {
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
      addSubview(scroll)
    }

    isolated deinit { stopClock() }

    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      let height = max(240, min(680, CGFloat(sessions.count) * 28 + 40))
      return CGSize(width: limit.width ?? 640, height: height)
    }

    override func arrange(in rect: CGRect) { scroll.place(in: rect) }

    func apply(
      sessions nextSessions: [UsageSessionRow],
      order nextOrderBinding: NativeValue<[KeyPathComparator<UsageSessionRow>]>,
      open: (@MainActor (String) -> Void)?, environment: NativeViewContext
    ) {
      let newOrder = nextOrderBinding.value
      let changed = sessions != nextSessions || order != newOrder
      let canOpen = open != nil && environment.isEnabled
      let nextFont = environment.font(.body, weight: .regular)
      let appearanceChanged =
        locale != environment.locale || enabled != canOpen
        || font != nextFont || direction != environment.layoutDirection
      if appearanceChanged {
        font = nextFont
        costFont = .monospacedDigit(
          size: font.pointSize,
          weight: environment.legibilityWeight == .bold ? .semibold : .regular)
        direction = environment.layoutDirection
        table.userInterfaceLayoutDirection = direction
        table.rowHeight = max(24, font.lineHeight + 8)
      }
      sessions = nextSessions
      orderBinding = nextOrderBinding
      openAction = open
      enabled = canOpen
      if table.isEnabled != environment.isEnabled { table.isEnabled = environment.isEnabled }
      if locale != environment.locale {
        locale = environment.locale
        for (column, field) in zip(table.tableColumns, UsageSessionColumn.allCases) {
          column.title = String(localized: field.heading, locale: environment.locale)
        }
      }
      if order != newOrder {
        order = newOrder
        applyingOrder = true
        table.sortDescriptors = newOrder.compactMap { sort in
          UsageSessionColumn.allCases.first { field in
            var comparator = field.comparator
            comparator.order = sort.order
            return comparator == sort
          }.map { NSSortDescriptor(key: $0.rawValue, ascending: sort.order == .forward) }
        }
        applyingOrder = false
      }
      if changed { show(nextSessions.sorted(using: newOrder)) }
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
      invalidateMeasurement()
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

    private func stopClock() {
      clock?.invalidate()
      clock = nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
      guard !applyingOrder, let orderBinding else { return }
      let newOrder: [KeyPathComparator<UsageSessionRow>] = tableView.sortDescriptors.compactMap {
        descriptor in
        guard let key = descriptor.key, let field = UsageSessionColumn(rawValue: key) else {
          return nil
        }
        var comparator = field.comparator
        comparator.order = descriptor.ascending ? .forward : .reverse
        return comparator
      }
      if orderBinding.value != newOrder { orderBinding.value = newOrder }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      guard let column, let field = UsageSessionColumn(rawValue: column.identifier.rawValue),
        rows.indices.contains(row)
      else { return nil }
      let view = table.makeView(withIdentifier: column.identifier, owner: self) ?? makeCell(field)
      view.identifier = column.identifier
      configure(view, field, row: row)
      return view
    }

    private func makeCell(_ field: UsageSessionColumn) -> NSView {
      if field == .title {
        let button = MacPressButton(frame: .zero)
        button.alignment = .left
        button.isBordered = false
        button.font = font
        button.lineBreakMode = .byTruncatingTail
        button.contentTintColor = .controlAccent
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
      label.font = field == .cost ? costFont : font
      return label
    }

    @objc private func openSession(_ sender: NSButton) {
      let row = table.row(for: sender)
      if enabled, rows.indices.contains(row) { openAction?(rows[row].id) }
    }

    private func configure(_ view: NSView, _ field: UsageSessionColumn, row index: Int) {
      let row = rows[index]
      let alignment: NSTextAlignment = direction == .rightToLeft ? .right : .left
      if let button = view as? NSButton {
        button.font = font
        button.alignment = alignment
        show(row.title, on: button)
        return
      }
      guard let label = view as? NSTextField else { return }
      label.font = field == .cost ? costFont : font
      label.alignment = alignment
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
        for (index, field) in UsageSessionColumn.allCases.enumerated()
        where !dateOnly || field == .updatedAt {
          if let view = table.view(atColumn: index, row: row, makeIfNecessary: false) {
            configure(view, field, row: row)
          }
        }
      }
    }
  }
#endif
