#if os(macOS)
  import AppKit
  import SwiftUI

  struct MacBrowserHistoryList: NSViewRepresentable {
    let visits: [BrowserHistoryVisit]
    @Binding var selection: Set<UUID>
    let open: (URL, Bool) -> Void
    let remove: (UUID) -> Void

    func makeNSView(context: Context) -> HistoryScrollView { HistoryScrollView() }

    func updateNSView(_ view: HistoryScrollView, context: Context) {
      view.update(self, environment: context.environment)
    }
  }

  final class HistoryScrollView: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row {
      case day(Date)
      case visit(BrowserHistoryVisit)
    }

    private let table = HistoryTable()
    private var rows: [Row] = []
    private var indexByVisit: [UUID: Int] = [:]
    private var list: MacBrowserHistoryList?
    private var calendar: Calendar?
    private var locale = Locale.current
    private var timeZone = TimeZone.current
    private var timeFormat = Date.FormatStyle(date: .omitted, time: .shortened)
    private var dayFormat = Date.FormatStyle(date: .complete, time: .omitted)
    private var changingSelection = false

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      table.style = .inset
      table.headerView = nil
      table.allowsMultipleSelection = true
      table.allowsEmptySelection = true
      table.delegate = self
      table.dataSource = self
      table.target = self
      table.doubleAction = #selector(openClicked)
      table.makeMenu = { [weak self] index in self?.menu(forRow: index) }
      table.setAccessibilityIdentifier("browser.history.list")
      let column = NSTableColumn(identifier: .init("visits"))
      column.resizingMask = .autoresizingMask
      table.addTableColumn(column)
      table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
      hasVerticalScroller = true
      autohidesScrollers = true
      documentView = table
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ next: MacBrowserHistoryList, environment: EnvironmentValues) {
      let previous = list
      list = next
      let changed =
        previous?.visits != next.visits || calendar != environment.calendar
        || locale != environment.locale || timeZone != environment.timeZone
      changingSelection = true
      defer { changingSelection = false }
      if changed {
        var groupingCalendar = environment.calendar
        groupingCalendar.timeZone = environment.timeZone
        calendar = environment.calendar
        locale = environment.locale
        timeZone = environment.timeZone
        dayFormat = Date.FormatStyle(
          date: .complete, time: .omitted, locale: locale, calendar: groupingCalendar,
          timeZone: timeZone)
        timeFormat = Date.FormatStyle(
          date: .omitted, time: .shortened, locale: locale, calendar: groupingCalendar,
          timeZone: timeZone)
        let days = BrowserHistoryStore.visitsByDay(next.visits, calendar: groupingCalendar)
        rows.removeAll(keepingCapacity: true)
        indexByVisit.removeAll(keepingCapacity: true)
        for group in days {
          rows.append(.day(group.day))
          for visit in group.visits {
            indexByVisit[visit.id] = rows.count
            rows.append(.visit(visit))
          }
        }
        table.reloadData()
      }
      let indexes = IndexSet(next.selection.compactMap { indexByVisit[$0] })
      if indexes != table.selectedRowIndexes {
        table.selectRowIndexes(indexes, byExtendingSelection: false)
      }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
      if case .day = rows[row] { return true }
      return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
      visit(at: row) != nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
      guard !changingSelection, let list else { return }
      let picked = Set(table.selectedRowIndexes.compactMap { visit(at: $0)?.id })
      if picked != list.selection { list.selection = picked }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      switch rows[row] {
      case .day: return 28
      case .visit: return 38
      }
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      switch rows[row] {
      case .day(let day):
        let id = NSUserInterfaceItemIdentifier("day")
        let label =
          table.makeView(withIdentifier: id, owner: self) as? NSTextField
          ?? NSTextField(labelWithString: "")
        label.identifier = id
        label.font = .preferredFont(forTextStyle: .headline)
        label.stringValue = day.formatted(dayFormat)
        return label
      case .visit(let visit):
        let id = NSUserInterfaceItemIdentifier("visit")
        let cell =
          table.makeView(withIdentifier: id, owner: self) as? HistoryVisitCell
          ?? HistoryVisitCell()
        cell.identifier = id
        cell.show(visit, timeFormat: timeFormat)
        return cell
      }
    }

    private func visit(at index: Int) -> BrowserHistoryVisit? {
      guard rows.indices.contains(index), case .visit(let visit) = rows[index] else { return nil }
      return visit
    }

    @objc private func openClicked() {
      if let visit = visit(at: table.clickedRow) { list?.open(visit.url, false) }
    }

    private func menu(forRow row: Int) -> NSMenu? {
      guard let visit = visit(at: row) else { return nil }
      let menu = NSMenu()
      for (title, action) in [
        (String(localized: "Open", locale: locale), #selector(openHere(_:))),
        (String(localized: "Open in New Tab", locale: locale), #selector(openInNewTab(_:))),
        (String(localized: "Remove from History", locale: locale), #selector(removeVisit(_:))),
      ] {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.representedObject = visit.id
      }
      return menu
    }

    private func visit(for item: NSMenuItem) -> BrowserHistoryVisit? {
      guard let id = item.representedObject as? UUID, let index = indexByVisit[id] else {
        return nil
      }
      return visit(at: index)
    }

    @objc private func openHere(_ item: NSMenuItem) {
      if let visit = visit(for: item) { list?.open(visit.url, false) }
    }
    @objc private func openInNewTab(_ item: NSMenuItem) {
      if let visit = visit(for: item) { list?.open(visit.url, true) }
    }
    @objc private func removeVisit(_ item: NSMenuItem) {
      if let visit = visit(for: item) { list?.remove(visit.id) }
    }
  }

  private final class HistoryTable: NSTableView {
    var makeMenu: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
      makeMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
  }

  private final class HistoryVisitCell: NSTableCellView {
    private let time = NSTextField(labelWithString: "")
    private let name = NSTextField(labelWithString: "")
    private let address = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      let caption = NSFont.preferredFont(forTextStyle: .caption1)
      time.font = .monospacedDigitSystemFont(ofSize: caption.pointSize, weight: .regular)
      name.font = .preferredFont(forTextStyle: .body)
      address.font = caption
      for field in [time, name, address] {
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        addSubview(field)
      }
      time.textColor = .secondaryLabelColor
      address.textColor = .secondaryLabelColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ visit: BrowserHistoryVisit, timeFormat: Date.FormatStyle) {
      time.stringValue = visit.date.formatted(timeFormat)
      let url = BrowserHistoryStore.displayAddress(visit.url)
      name.stringValue = visit.title.isEmpty ? url : visit.title
      address.stringValue = url
    }

    override var isFlipped: Bool { false }

    override func layout() {
      super.layout()
      let timeWidth = min(64, bounds.width)
      let gap = min(bounds.width - timeWidth, 8)
      let remaining = bounds.width - timeWidth - gap
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let nameHeight = name.intrinsicContentSize.height
      let urlHeight = address.intrinsicContentSize.height
      let bottom = floor((bounds.height - nameHeight - urlHeight - 1) / 2)
      let addressX = rtl ? 0 : timeWidth + gap
      address.frame = NSRect(x: addressX, y: bottom, width: remaining, height: urlHeight)
      name.frame = NSRect(
        x: addressX, y: bottom + urlHeight + 1, width: remaining, height: nameHeight)
      let timeHeight = time.intrinsicContentSize.height
      time.frame = NSRect(
        x: rtl ? remaining + gap : 0, y: floor((bounds.height - timeHeight) / 2), width: timeWidth,
        height: timeHeight
      )
    }
  }
#endif
