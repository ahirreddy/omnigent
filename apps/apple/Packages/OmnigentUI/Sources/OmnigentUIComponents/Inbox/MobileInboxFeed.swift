#if os(iOS)
  import Foundation
  import SwiftUI
  import UIKit

  extension InboxFeed: UIViewControllerRepresentable {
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

  private final class MobileInboxSource: UITableViewDiffableDataSource<
    MobileInboxSection, MobileInboxEntry
  >
  {
    var canEdit: ((IndexPath) -> Bool)?

    override func tableView(_ tableView: UITableView, canEditRowAt path: IndexPath) -> Bool {
      canEdit?(path) == true
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int)
      -> String?
    {
      guard case .date(let title) = sectionIdentifier(for: section) else { return nil }
      return title
    }
  }

  final class MobileInboxTable: UITableViewController {
    private var feed: InboxFeed?
    private var pendingFeed: (InboxFeed, EnvironmentValues)?
    private var environment = EnvironmentValues()
    private var items: [String: InboxItem] = [:]
    private var summaryStyle: InboxSummaryStyle?
    private var colors: [UIColor] = []
    private var clock: Timer?
    private var resizingReply = false
    private var reviewed: [String: String] = [:]
    private var reveal: String?
    private var pendingReplyFocus: (id: String, range: NSRange)?
    private var anchor: (entry: MobileInboxEntry, distance: CGFloat)?
    private lazy var source = makeSource()

    private func makeSource() -> MobileInboxSource {
      let data = MobileInboxSource(tableView: tableView) { [weak self] table, path, id in
        let cell = table.dequeueReusableCell(withIdentifier: id.reuseIdentifier, for: path)
        self?.configure(cell, for: id)
        return cell
      }
      data.canEdit = { [weak self] path in
        guard let self, let item = item(at: path) else { return false }
        return !options(for: item).isEmpty
      }
      return data
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.accessibilityIdentifier = "inbox"
      tableView.backgroundColor = .clear
      tableView.register(MobileInboxCell.self, forCellReuseIdentifier: "summary")
      tableView.register(MobileInboxApprovalCell.self, forCellReuseIdentifier: "approval")
      tableView.register(MobileInboxReplyCell.self, forCellReuseIdentifier: "reply")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "hosted")
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 86
      tableView.keyboardDismissMode = .interactive
    }

    func show(_ next: InboxFeed, environment: EnvironmentValues) {
      loadViewIfNeeded()
      if pendingFeed != nil {
        pendingFeed = (next, environment)
        return
      }
      guard
        tableView.visibleCells.contains(where: {
          ($0 as? MobileInboxReplyCell)?.editingRange != nil
        })
      else {
        apply(next, environment: environment)
        return
      }
      // A diff may temporarily detach the first responder. Let SwiftUI finish updating its keyboard layout.
      pendingFeed = (next, environment)
      Task { @MainActor [weak self] in
        guard let self, let (feed, environment) = pendingFeed else { return }
        pendingFeed = nil
        apply(feed, environment: environment)
      }
    }

    private func apply(_ next: InboxFeed, environment: EnvironmentValues) {
      let previous = feed
      feed = next
      self.environment = environment
      let lastItems = items
      items = Dictionary(uniqueKeysWithValues: next.groups.flatMap { $0.items.map { ($0.id, $0) } })
      if !reviewed.isEmpty {
        reviewed = reviewed.filter {
          next.expanded.contains($0.key) && items[$0.key]?.decision?.id == $0.value
        }
      }
      let snapshot = next.snapshot(reviewed: reviewed)
      let prior = source.snapshot()
      if prior.sectionIdentifiers != snapshot.sectionIdentifiers
        || snapshot.sectionIdentifiers.contains(where: {
          prior.itemIdentifiers(inSection: $0) != snapshot.itemIdentifiers(inSection: $0)
        })
      {
        let retained = next.selection == previous?.selection ? visibleAnchor(in: snapshot) : nil
        prepareVisibleDetails(in: snapshot, retainFocus: previous?.selection == next.selection)
        source.apply(snapshot, animatingDifferences: false)
        anchor = retained
        if retained != nil || pendingReplyFocus != nil { view.setNeedsLayout() }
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
      if let (id, range) = pendingReplyFocus {
        let selection = feed?.selection
        Task { @MainActor [weak self] in
          guard let self, pendingReplyFocus?.id == id else { return }
          pendingReplyFocus = nil
          guard feed?.selection == selection, let path = source.indexPath(for: .reply(id)),
            tableView.indexPathsForVisibleRows?.contains(path) == true,
            let cell = tableView.cellForRow(at: path) as? MobileInboxReplyCell
          else { return }
          cell.restoreEditing(at: range)
        }
      }
    }

    private func prepareVisibleDetails(
      in snapshot: NSDiffableDataSourceSnapshot<MobileInboxSection, MobileInboxEntry>,
      retainFocus: Bool
    ) {
      pendingReplyFocus = nil
      for cell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell),
          let entry = source.itemIdentifier(for: path)
        else { continue }
        if snapshot.indexOfItem(entry) == nil {
          (cell as? MobileInboxReplyCell)?.endDisplay()
          (cell as? MobileInboxApprovalCell)?.endDisplay()
        } else if case .reply(let id) = entry, retainFocus,
          let editor = cell as? MobileInboxReplyCell,
          let range = editor.editingRange
        {
          pendingReplyFocus = (id, range)
        }
      }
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

    override func tableView(
      _ tableView: UITableView, didEndDisplaying cell: UITableViewCell,
      forRowAt indexPath: IndexPath
    ) {
      guard tableView.indexPath(for: cell) == nil else { return }
      if let reply = cell as? MobileInboxReplyCell { reply.endDisplay() }
      if let approval = cell as? MobileInboxApprovalCell { approval.endDisplay() }
      guard cell.reuseIdentifier == "hosted" else { return }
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

  extension MobileInboxTable {
    private func configure(_ cell: UITableViewCell, for entry: MobileInboxEntry) {
      guard let feed else { return }
      switch entry {
      case .summary(let id): configureSummary(cell, id: id)
      case .reply(let id):
        guard let cell = cell as? MobileInboxReplyCell, let item = items[id] else { return }
        cell.resize = { [weak self] in self?.resizeReply() }
        cell.tintColor = accent
        cell.show(feed.row(item), commandReturnSends: feed.commandReturnSends)
        cell.presentFullReply = { [weak self] button, text in
          guard let self, presentedViewController == nil else { return }
          let content = FullInboxReply(text: text, itemID: id).environment(\.self, environment)
          let controller = UIHostingController(rootView: content)
          controller.modalPresentationStyle = .popover
          controller.preferredContentSize = CGSize(width: 560, height: 480)
          controller.popoverPresentationController?.sourceView = button
          controller.popoverPresentationController?.sourceRect = button.bounds
          present(controller, animated: true)
        }
      case .approval(let id):
        guard let cell = cell as? MobileInboxApprovalCell, let item = items[id] else { return }
        cell.show(
          item, actions: feed.actions, environment: environment, width: tableView.bounds.width)
        cell.review = { [weak self] in self?.reviewDecision(id) }
      case .detail(let id):
        guard let item = items[id] else { return }
        var row = feed.row(item)
        row.detailOnly = true
        row.reviewingDecision = reviewed[id] != nil
        host(row.id(id), in: cell)
        cell.accessibilityIdentifier = "inbox-detail-\(id)"
      case .paging:
        host(VStack(alignment: .leading, spacing: Theme.Spacing.medium) { feed.paging }, in: cell)
        cell.accessibilityIdentifier = "inbox-paging"
      }
    }

    private func reviewDecision(_ id: String) {
      guard let feed, let card = items[id]?.decision else { return }
      reviewed[id] = card.id
      show(feed, environment: environment)
    }

    private func resizeReply() {
      guard !resizingReply, tableView.window != nil else { return }
      resizingReply = true
      Task { @MainActor [weak self] in
        guard let self else { return }
        resizingReply = false
        UIView.performWithoutAnimation { tableView.performBatchUpdates(nil) }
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
  }
#endif
