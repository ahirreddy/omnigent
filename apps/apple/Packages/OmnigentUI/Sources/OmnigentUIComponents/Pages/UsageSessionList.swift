import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
  var order: [KeyPathComparator<UsageSessionRow>] {
    var comp = (self == .cost ? UsageSessionColumn.cost : self == .title ? .title : .updatedAt)
      .comparator
    if self != .title { comp.order = .reverse }
    return [comp]
  }
  init(_ order: [KeyPathComparator<UsageSessionRow>]) {
    let col = order.first.flatMap(UsageSessionColumn.match)
    self = col == .cost ? .cost : col == .title ? .title : .recent
  }
}

enum UsageSessionColumn: String, CaseIterable {
  case title
  case model
  case harness
  case updatedAt
  case cost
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
  static func match(_ comparator: KeyPathComparator<UsageSessionRow>) -> Self? {
    allCases.first {
      var candidate = $0.comparator
      candidate.order = comparator.order
      return candidate == comparator
    }
  }
}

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
        set: { if $0.order != sortOrder.value { sortOrder.value = $0.order } }),
      options: UsageSessionSort.allCases.map { ($0, $0.title) }, identifier: "usage-sessions-sort")
  }
  private func relative(_ date: Date, in context: NativeViewContext) -> String {
    date.formatted(.relative(presentation: .named).locale(context.locale))
  }
  func row(_ session: UsageSessionRow, in context: NativeViewContext) -> NativeView {
    let info = "\(session.model) · \(session.harness) · \(relative(session.updatedAt, in: context))"
    let copy = NativeStack.column(
      spacing: Theme.Spacing.tiny,
      [
        context.text(session.title, color: context.controlAccent, lines: 2),
        context.text(info, style: .caption1, color: .secondaryText, lines: 1),
      ])
    let cost = contentLabel(
      session.costText, font: .monospacedDigit(size: context.font(.body).pointSize))
    let label = NativeStack.spread(
      copy, [cost], spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium))
    return context.pressable(
      label, label: "\(session.title), \(info), \(session.costText)",
      id: "usage-session-\(session.id)", enabled: openSession != nil
    ) { openSession?(session.id) }
  }
  func columnHeadings(in context: NativeViewContext) -> NativeView {
    let row = NativeStack.row()
    for col in UsageSessionColumn.allCases {
      var current = col.comparator
      current.order = sortOrder.value.first?.order ?? .forward
      let active = sortOrder.value.first == current
      let symbol = active ? (current.order == .forward ? "chevron.up" : "chevron.down") : nil
      row.append(
        ContentAction(
          String(localized: col.heading, locale: context.locale), symbol: symbol, in: context
        ) {
          var next = col.comparator
          if active && current.order == .forward { next.order = .reverse }
          sortOrder.value = [next]
        }, share: col.share)
    }
    return row
  }
  func tableRow(_ session: UsageSessionRow, in context: NativeViewContext) -> NativeView {
    guard !compact else { return row(session, in: context) }
    let line = NativeStack.row(insets: .init(horizontal: 0, vertical: Theme.Spacing.small))
    let cells: [NativeView] = [
      context.button(session.title, enabled: openSession != nil) { openSession?(session.id) },
      context.text(session.model, lines: 1), context.text(session.harness, lines: 1),
      context.text(relative(session.updatedAt, in: context)),
      contentLabel(session.costText, font: .monospacedDigit(size: context.font(.body).pointSize)),
    ]
    for (cell, col) in zip(cells, UsageSessionColumn.allCases) {
      line.append(cell, share: col.share)
    }
    return line
  }
}

final class UsageSessionContent: NativeSlot {
  private let sort = NativeSlot()
  private let table = NativeSlot(frame: .zero)
  private var listView: UsageNativeSessionList?
  private var wideTable: NativeView?
  override init(frame: CGRect) {
    super.init(frame: frame)
    content = NativeStack.column([sort, table])
    identify("usage-sessions")
  }
  func show(_ input: UsageSessionList, in context: NativeViewContext) {
    if !input.compact, let wide = updateMacUsageTable(wideTable, input, in: context) {
      sort.display(nil)
      (listView, wideTable, table.content) = (nil, wide, wide)
    } else {
      sort.display(input.compact ? input.picker(in: context) : input.columnHeadings(in: context))
      wideTable = nil
      let list = listView ?? UsageNativeSessionList(scrolls: platformValue(mac: false, ios: true))
      listView = list
      list.show(input, in: context)
      table.content = list
    }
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
      style: .plain, scrolls: scrolls, rowHeight: .measured(estimated: 68) { _, _ in 68 })
    super.init(frame: .zero)
    (list.selectionMode, list.highlightStyle, list.showsSeparators) = (.none, .none, true)
    (list.allowsInnerControlFocus, list.acceptsFirstResponder) = (true, false)
    if scrolls { list.maximumHeight = 650 }
    list.rowHeight = .measured(estimated: 68) { [weak self] id, width in
      guard let self, let input, let session = sessionsByID[id] else { return 68 }
      let height = rowView(for: session, input: input).contentSizeThatFits(width: width).height
      return max(44, ceil(height))
    }
    list.makeRow = { _ in NativeSlot(frame: .zero) }
    list.configureRow = { [weak self] view, id, _ in
      guard let self, let slot = view as? NativeSlot, let input, let session = sessionsByID[id]
      else { return }
      slot.content = rowView(for: session, input: input)
    }
    list.tableView.configureAccessibility(label: "Sessions")
    addSubview(list)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: UsageSessionList, in context: NativeViewContext) {
    let layoutChanged = input?.compact != next.compact
    (input, self.context) = (next, context)
    sessionsByID = Dictionary(
      next.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    if platformValue(mac: true, ios: false) {
      if let backdrop {
        backdrop.configure(.card(), in: context)
      } else {
        let card = ThemeBackdrop(.card(), in: context, radius: Theme.Radius.medium)
        insert(card, below: list)
        backdrop = card
      }
    }
    list.apply(rows: next.sessions.map(\.id), forceReload: layoutChanged)
    if layoutChanged { list.invalidateRowHeights() }
    invalidateMeasurement()
  }
  private func rowView(for session: UsageSessionRow, input: UsageSessionList) -> NativeView {
    platformValue(mac: false, ios: !input.compact)
      ? input.tableRow(session, in: context) : input.row(session, in: context)
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = list.preferredSize(in: limit)
    return platformValue(
      mac: size, ios: CGSize(width: size.width, height: max(140, min(650, size.height))))
  }
  override func arrange(in rect: CGRect) {
    backdrop?.place(in: rect)
    list.place(in: rect)
  }
}

#if os(macOS)
  private func updateMacUsageTable(
    _ existing: NativeView?, _ input: UsageSessionList, in context: NativeViewContext
  ) -> NativeView? {
    let table = (existing as? MacUsageSessionsTableView) ?? MacUsageSessionsTableView(frame: .zero)
    table.apply(input, in: context)
    return table
  }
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
    private var input: UsageSessionList?
    private var context = NativeViewContext()
    private var rows: [UsageSessionRow] = []
    private var order: [KeyPathComparator<UsageSessionRow>] = []
    private var locale: Locale?
    private var font = NativeFont.systemFont(ofSize: NSFont.systemFontSize)
    private var costFont = NativeFont.monospacedDigit(size: NSFont.systemFontSize)
    private var applyingOrder = false
    private var clock: Timer?
    private var canOpen: Bool { input?.openSession != nil && context.isEnabled }

    override init(frame: CGRect) {
      super.init(frame: frame)
      (table.style, table.rowSizeStyle, table.rowHeight) = (.inset, .custom, 24)
      (table.intercellSpacing, table.usesAlternatingRowBackgroundColors) = (
        NSSize(width: 17, height: 0), true
      )
      (table.allowsColumnReordering, table.columnAutoresizingStyle) = (
        false, .uniformColumnAutoresizingStyle
      )
      table.identify("usage-sessions")
      for field in UsageSessionColumn.allCases {
        let col = NSTableColumn(identifier: .init(field.rawValue))
        (col.minWidth, col.width) = field == .cost ? (60, 80) : (10, 100)
        col.sortDescriptorPrototype = NSSortDescriptor(key: field.rawValue, ascending: true)
        table.addTableColumn(col)
      }
      (table.delegate, table.dataSource) = (self, self)
      (scroll.autohidesScrollers, scroll.hasVerticalScroller, scroll.hasHorizontalScroller) = (
        true, true, true
      )
      scroll.documentView = table
      addSubview(scroll)
    }
    isolated deinit { clock?.invalidate() }
    override func arrange(in rect: CGRect) { scroll.place(in: rect) }
    override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
      CGSize(
        width: limit.width ?? 640,
        height: max(240, min(680, CGFloat(input?.sessions.count ?? 0) * 28 + 40)))
    }

    func apply(_ next: UsageSessionList, in environment: NativeViewContext) {
      let newOrder = next.sortOrder.value
      let changed = input?.sessions != next.sessions || order != newOrder
      let nextFont = environment.font(.body, weight: .regular)
      let appearanceChanged =
        locale != environment.locale
        || canOpen != (next.openSession != nil && environment.isEnabled)
        || font != nextFont || context.layoutDirection != environment.layoutDirection
      (input, context) = (next, environment)
      if appearanceChanged {
        font = nextFont
        costFont = .monospacedDigit(
          size: font.pointSize,
          weight: environment.legibilityWeight == .bold ? .semibold : .regular)
        (table.userInterfaceLayoutDirection, table.rowHeight) = (
          environment.layoutDirection, max(24, font.lineHeight + 8)
        )
      }
      if table.isEnabled != environment.isEnabled { table.isEnabled = environment.isEnabled }
      if locale != environment.locale {
        locale = environment.locale
        for (col, field) in zip(table.tableColumns, UsageSessionColumn.allCases) {
          col.title = String(localized: field.heading, locale: environment.locale)
        }
      }
      if order != newOrder {
        (order, applyingOrder) = (newOrder, true)
        table.sortDescriptors = newOrder.compactMap { sort in
          UsageSessionColumn.match(sort).map {
            NSSortDescriptor(key: $0.rawValue, ascending: sort.order == .forward)
          }
        }
        applyingOrder = false
      }
      if changed { reload(next.sessions.sorted(using: newOrder)) }
      if changed || appearanceChanged { refreshVisible() }
    }

    private func reload(_ next: [UsageSessionRow]) {
      guard rows.count != next.count || !zip(rows, next).allSatisfy({ $0.id == $1.id }) else {
        rows = next
        return
      }
      let window = unsafe table.window
      let responder = window?.firstResponder as? MacPressButton
      let focused = responder.flatMap {
        let index = table.row(for: $0)
        return rows.indices.contains(index) ? rows[index].id : nil
      }
      rows = next
      table.reloadData()
      invalidateMeasurement()
      guard let focused, let window else { return }
      Task { @MainActor [weak self, weak window, weak responder] in
        guard let self, let window, unsafe table.window === window,
          window.firstResponder === responder || window.firstResponder === window
            || window.firstResponder === table
        else { return }
        guard let index = rows.firstIndex(where: { $0.id == focused }) else {
          window.makeFirstResponder(table)
          return
        }
        table.scrollRowToVisible(index)
        scroll.scrollToVisible(scroll.convert(table.rect(ofRow: index), from: table))
        if let btn = table.view(atColumn: 0, row: index, makeIfNecessary: true) {
          window.makeFirstResponder(btn)
        }
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
      guard !applyingOrder, let binding = input?.sortOrder else { return }
      let newOrder: [KeyPathComparator<UsageSessionRow>] = tableView.sortDescriptors.compactMap {
        guard let key = $0.key, let field = UsageSessionColumn(rawValue: key) else { return nil }
        var comparator = field.comparator
        comparator.order = $0.ascending ? .forward : .reverse
        return comparator
      }
      if binding.value != newOrder { binding.value = newOrder }
    }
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
        let btn = MacPressButton(frame: .zero)
        btn.configurePlainPress(target: self, action: #selector(openSession(_:)))
        btn.setLeadingAlignment()
        (btn.font, btn.lineBreakMode) = (font, .byTruncatingTail)
        btn.setButtonTint(.controlAccent)
        return btn
      }
      let label = NSTextField(labelWithString: "")
      label.cell = UsageValueFieldCell(textCell: "")
      (label.isEditable, label.isSelectable, label.isBordered, label.drawsBackground) = (
        false, false, false, false
      )
      (label.lineBreakMode, label.font) = (.byTruncatingTail, field == .cost ? costFont : font)
      return label
    }
    @objc private func openSession(_ sender: NSButton) {
      let row = table.row(for: sender)
      if canOpen, rows.indices.contains(row) { input?.openSession?(rows[row].id) }
    }
    private func configure(_ view: NSView, _ field: UsageSessionColumn, row index: Int) {
      let row = rows[index]
      let alignment: NSTextAlignment = context.layoutDirection == .rightToLeft ? .right : .left
      if let btn = view as? NSButton {
        (btn.font, btn.alignment) = (font, alignment)
        if btn.title != row.title { btn.title = row.title }
        if btn.isEnabled != canOpen {
          if !canOpen, unsafe btn.window?.firstResponder === btn {
            Task { @MainActor [weak self, weak btn] in
              if self?.canOpen == false { btn?.isEnabled = false }
            }
          } else {
            btn.isEnabled = canOpen
          }
        }
        return
      }
      guard let label = view as? NSTextField else { return }
      (label.font, label.alignment) = (field == .cost ? costFont : font, alignment)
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
    private func wake(at date: Date) {
      if let clock, clock.fireDate <= date { return }
      clock?.invalidate()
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
#else
  private func updateMacUsageTable(
    _ existing: NativeView?, _ input: UsageSessionList, in context: NativeViewContext
  ) -> NativeView? { nil }
#endif
