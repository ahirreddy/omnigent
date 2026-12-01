#if os(iOS)
  import Foundation
  import SwiftUI
  import UIKit

  struct MobileInboxFeed: UIViewControllerRepresentable {
    let groups: [InboxTriage.Group]
    let selection: String?
    let expanded: Set<String>
    let now: Date?
    let actions: InboxActions
    let offersPaging: Bool
    let row: (InboxItem) -> InboxRow
    let paging: AnyView

    var snapshot: NSDiffableDataSourceSnapshot<MobileInboxSection, MobileInboxEntry> {
      var snapshot = NSDiffableDataSourceSnapshot<MobileInboxSection, MobileInboxEntry>()
      for group in groups {
        let section = MobileInboxSection.date(group.title)
        snapshot.appendSections([section])
        let rows = group.items.flatMap { item -> [MobileInboxEntry] in
          expanded.contains(item.id)
            ? [.summary(item.id), .detail(item.id)] : [.summary(item.id)]
        }
        snapshot.appendItems(rows, toSection: section)
      }
      if offersPaging {
        snapshot.appendSections([.paging])
        snapshot.appendItems([.paging], toSection: .paging)
      }
      return snapshot
    }

    func makeUIViewController(context: Context) -> MobileInboxTable {
      MobileInboxTable(style: .plain)
    }

    func updateUIViewController(_ controller: MobileInboxTable, context: Context) {
      controller.show(self, environment: context.environment)
    }

    static func dismantleUIViewController(_ controller: MobileInboxTable, coordinator: ()) {
      controller.stopClock()
    }
  }

  nonisolated enum MobileInboxSection: Hashable, Sendable {
    case date(String)
    case paging
  }
  nonisolated enum MobileInboxEntry: Hashable, Sendable {
    case summary(String)
    case detail(String)
    case paging
  }

  private final class MobileInboxSource: UITableViewDiffableDataSource<
    MobileInboxSection, MobileInboxEntry
  >
  {
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      guard case .date(let title) = sectionIdentifier(for: section) else { return nil }
      return title
    }
  }

  final class MobileInboxTable: UITableViewController {
    private var feed: MobileInboxFeed?
    private var environment = EnvironmentValues()
    private var items: [String: InboxItem] = [:]
    private var summaryStyle: InboxSummaryStyle?
    private var colors: [UIColor] = []
    private var clock: Timer?
    private var reveal: String?
    private var anchor: (entry: MobileInboxEntry, distance: CGFloat)?
    private lazy var source = makeSource()

    private func makeSource() -> MobileInboxSource {
      MobileInboxSource(tableView: tableView) { [weak self] table, path, id in
        let cell = table.dequeueReusableCell(withIdentifier: id.reuseIdentifier, for: path)
        self?.configure(cell, for: id)
        return cell
      }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.accessibilityIdentifier = "inbox"
      tableView.backgroundColor = .clear
      tableView.register(MobileInboxCell.self, forCellReuseIdentifier: "summary")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "hosted")
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 86
      tableView.keyboardDismissMode = .interactive
    }

    func show(_ next: MobileInboxFeed, environment: EnvironmentValues) {
      loadViewIfNeeded()
      let previous = feed
      feed = next
      self.environment = environment
      let lastItems = items
      items = Dictionary(uniqueKeysWithValues: next.groups.flatMap { $0.items.map { ($0.id, $0) } })
      let snapshot = next.snapshot
      let prior = source.snapshot()
      if prior.sectionIdentifiers != snapshot.sectionIdentifiers
        || snapshot.sectionIdentifiers.contains(where: {
          prior.itemIdentifiers(inSection: $0) != snapshot.itemIdentifiers(inSection: $0)
        })
      {
        let retained = next.selection == previous?.selection ? visibleAnchor(in: snapshot) : nil
        source.apply(snapshot, animatingDifferences: false)
        anchor = retained
        if retained != nil { view.setNeedsLayout() }
      }
      let style = InboxSummaryStyle(environment)
      let colors = [Theme.selection, Theme.warning, Theme.failure, Theme.secondary].map {
        UIColor($0.resolve(in: environment))
      }
      let styleChanged = summaryStyle != style || self.colors != colors
      summaryStyle = style
      self.colors = colors
      for cell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell),
          let entry = source.itemIdentifier(for: path)
        else { continue }
        if case .summary(let id) = entry, let previous, !styleChanged, lastItems[id] == items[id],
          (previous.selection == id) == (next.selection == id),
          previous.expanded.contains(id) == next.expanded.contains(id), previous.now == next.now,
          (previous.actions.open == nil) == (next.actions.open == nil),
          (previous.actions.markRead == nil) == (next.actions.markRead == nil),
          (previous.actions.respond == nil) == (next.actions.respond == nil)
        {
          continue
        }
        configure(cell, for: entry)
      }
      if next.selection != previous?.selection { reveal = next.selection }
      revealSelection()
      updateClock()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      if let anchor, let path = source.indexPath(for: anchor.entry) {
        self.anchor = nil
        let top = -tableView.adjustedContentInset.top
        let bottom = max(
          top,
          tableView.contentSize.height + tableView.adjustedContentInset.bottom
            - tableView.bounds.height)
        let offset = min(bottom, max(top, tableView.rectForRow(at: path).minY - anchor.distance))
        if abs(tableView.contentOffset.y - offset) > 0.5 { tableView.contentOffset.y = offset }
      }
      revealSelection()
    }

    private func visibleAnchor(
      in snapshot: NSDiffableDataSourceSnapshot<MobileInboxSection, MobileInboxEntry>
    )
      -> (entry: MobileInboxEntry, distance: CGFloat)?
    {
      guard tableView.contentOffset.y > -tableView.adjustedContentInset.top + 1 else { return nil }
      for path in (tableView.indexPathsForVisibleRows ?? []).sorted() {
        if let entry = source.itemIdentifier(for: path), snapshot.indexOfItem(entry) != nil {
          return (entry, tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
        }
      }
      return nil
    }

    private func revealSelection() {
      guard let id = reveal, tableView.window != nil, tableView.bounds.height > 0,
        let path = source.indexPath(for: .summary(id))
      else { return }
      reveal = nil
      if !(tableView.indexPathsForVisibleRows ?? []).contains(path) {
        tableView.scrollToRow(at: path, at: .none, animated: false)
      }
    }

    private func configure(_ cell: UITableViewCell, for entry: MobileInboxEntry) {
      guard let feed else { return }
      switch entry {
      case .summary(let id): configureSummary(cell, id: id)
      case .detail(let id):
        guard let item = items[id] else { return }
        var row = feed.row(item)
        row.detailOnly = true
        host(row.id(id), in: cell)
        cell.accessibilityIdentifier = "inbox-detail-\(id)"
      case .paging:
        host(VStack(alignment: .leading, spacing: Theme.Spacing.medium) { feed.paging }, in: cell)
        cell.accessibilityIdentifier = "inbox-paging"
      }
    }

    private func host(_ view: some View, in cell: UITableViewCell) {
      let environment = environment
      cell.backgroundColor = .clear
      cell.selectionStyle = .none
      cell.contentConfiguration = UIHostingConfiguration {
        view.environment(\.self, environment)
      }.margins(.vertical, Theme.Spacing.small)
    }

    func item(_ id: String) -> InboxItem? { items[id] }
    func item(at path: IndexPath) -> InboxItem? {
      guard let id = source.itemIdentifier(for: path)?.itemID else { return nil }
      return items[id]
    }

    var actions: InboxActions? { feed?.actions }
    var accent: UIColor { UIColor(Theme.accent.resolve(in: environment)) }

    private func configureSummary(_ cell: UITableViewCell, id: String) {
      guard let cell = cell as? MobileInboxCell, let item = items[id], let feed else { return }
      cell.show(item, feed: feed, environment: environment, width: tableView.bounds.width)
      cell.toggle = { [weak self] in
        guard let self, let current = items[id] else { return }
        self.feed?.row(current).toggle()
      }
      let options = options(for: item)
      cell.setActions(
        options.map { option in
          UIAccessibilityCustomAction(name: option.title(for: item)) { [weak self] _ in
            self?.perform(option, id: id) == true
          }
        })
    }

    override func tableView(
      _ tableView: UITableView, didEndDisplaying cell: UITableViewCell,
      forRowAt indexPath: IndexPath
    ) {
      guard cell.reuseIdentifier == "hosted", tableView.indexPath(for: cell) == nil else { return }
      cell.contentConfiguration = nil
      cell.accessibilityIdentifier = nil
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? { menu(at: path) }
    override func tableView(
      _ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt path: IndexPath
    ) -> UISwipeActionsConfiguration? {
      swipe(at: path, leading: true)
    }
    override func tableView(
      _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt path: IndexPath
    ) -> UISwipeActionsConfiguration? {
      swipe(at: path, leading: false)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      updateClock()
    }
    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      stopClock()
    }

    private func updateClock() {
      guard feed?.now == nil, viewIfLoaded?.window != nil else {
        stopClock()
        return
      }
      guard clock == nil else { return }
      let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          for cell in self.tableView.visibleCells {
            guard let path = self.tableView.indexPath(for: cell),
              case .summary(let id) = self.source.itemIdentifier(for: path)
            else { continue }
            self.configureSummary(cell, id: id)
          }
        }
      }
      clock = timer
      timer.tolerance = 6
      RunLoop.main.add(timer, forMode: .common)
    }

    func stopClock() {
      clock?.invalidate()
      clock = nil
    }
  }

  extension MobileInboxEntry {
    fileprivate var reuseIdentifier: String {
      switch self {
      case .summary: "summary"
      case .detail, .paging: "hosted"
      }
    }
    fileprivate var itemID: String? {
      switch self {
      case .summary(let id), .detail(let id): id
      case .paging: nil
      }
    }
  }

#endif
