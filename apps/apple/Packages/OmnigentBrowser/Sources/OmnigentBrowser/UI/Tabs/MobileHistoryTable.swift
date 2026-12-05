#if os(iOS)
  import UIKit

  final class MobileHistoryTable: UITableView, UITableViewDataSource, UITableViewDelegate {
    var selectionChanged: ((Set<UUID>) -> Void)?
    var performAction: ((HistoryVisitAction, UUID) -> Bool)?
    private(set) var selection: Set<UUID> = [] {
      didSet { if oldValue != selection { selectionChanged?(selection) } }
    }
    private var visits: [BrowserHistoryVisit] = []
    private var sections: [(day: Date, visits: [BrowserHistoryVisit])] = []
    private var calendar = Calendar.current
    private var locale = Locale.current

    init() {
      super.init(frame: .zero, style: .insetGrouped)
      delegate = self
      dataSource = self
      rowHeight = UITableView.automaticDimension
      estimatedRowHeight = 66
      allowsMultipleSelection = true
      accessibilityIdentifier = "browser.history.list"
      register(MobileHistoryCell.self, forCellReuseIdentifier: MobileHistoryCell.reuseID)
      let doubleTap = UITapGestureRecognizer(target: self, action: #selector(openTapped(_:)))
      doubleTap.numberOfTapsRequired = 2
      doubleTap.cancelsTouchesInView = false
      addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ next: [BrowserHistoryVisit], calendar: Calendar, locale: Locale) {
      guard visits != next || self.calendar != calendar || self.locale != locale else { return }
      visits = next
      self.calendar = calendar
      self.locale = locale
      sections = BrowserHistoryStore.visitsByDay(next, calendar: calendar)
      reloadData()
      guard !selection.isEmpty else { return }
      var retained: Set<UUID> = []
      for (section, group) in sections.enumerated() {
        for (row, visit) in group.visits.enumerated() where selection.contains(visit.id) {
          retained.insert(visit.id)
          selectRow(
            at: IndexPath(row: row, section: section), animated: false, scrollPosition: .none)
        }
      }
      selection = retained
    }

    func clearSelection() {
      for path in indexPathsForSelectedRows ?? [] { deselectRow(at: path, animated: false) }
      selection.removeAll()
    }

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      sections[section].visits.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
      var format = Date.FormatStyle(
        date: .complete, time: .omitted, locale: locale, calendar: calendar)
      format.timeZone = calendar.timeZone
      return sections[section].day.formatted(format)
    }

    private func visit(at path: IndexPath) -> BrowserHistoryVisit {
      sections[path.section].visits[path.row]
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
      let cell = dequeueReusableCell(withIdentifier: MobileHistoryCell.reuseID, for: path)
      if let cell = cell as? MobileHistoryCell {
        let visit = visit(at: path)
        cell.configure(visit, locale: locale, timeZone: calendar.timeZone)
        cell.performVisitAction = { [weak self, id = visit.id] action in
          self?.performAction?(action, id) ?? false
        }
      }
      return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      selection.insert(visit(at: path).id)
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt path: IndexPath) {
      selection.remove(visit(at: path).id)
    }

    @objc private func openTapped(_ tap: UITapGestureRecognizer) {
      guard let path = indexPathForRow(at: tap.location(in: self)) else { return }
      _ = performAction?(.open, visit(at: path).id)
    }

    func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      let id = visit(at: path).id
      let provider: UIContextMenuActionProvider = { [weak self] _ in self?.menu(for: id) }
      return UIContextMenuConfiguration(
        identifier: id as any NSCopying, previewProvider: nil, actionProvider: provider)
    }

    func menu(for id: UUID) -> UIMenu {
      UIMenu(
        children: HistoryVisitAction.allCases.map { action in
          let handler: UIActionHandler = { [weak self] _ in _ = self?.performAction?(action, id) }
          return UIAction(
            title: action.title(locale: locale), attributes: action == .remove ? .destructive : [],
            handler: handler)
        })
    }
  }
#endif
