#if canImport(UIKit)
  import SwiftUI
  import UIKit

  struct MobileInspectorTaskList: UIViewControllerRepresentable {
    let source: InspectorTaskList

    func makeUIViewController(context: Context) -> MobileTaskTableController {
      MobileTaskTableController(style: .plain)
    }
    static func dismantleUIViewController(_ controller: MobileTaskTableController, coordinator: ())
    {
      controller.stopClock()
    }
    func updateUIViewController(_ controller: MobileTaskTableController, context: Context) {
      controller.update(source, environment: context.environment)
    }
  }

  final class MobileTaskTableController: UITableViewController {
    private var list: InspectorTaskList?
    private var environment = EnvironmentValues()
    private var timer: Timer?
    private var interval: TimeInterval?
    private typealias DataSource = UITableViewDiffableDataSource<Int, InspectorTaskRows.ID>
    private lazy var source = DataSource(tableView: tableView) { [weak self] table, path, id in
      guard let self else { return nil }
      if case .task = id {
        let cell = table.dequeueReusableCell(withIdentifier: "task", for: path)
        if let cell = cell as? MobileInspectorTaskCell { self.show(cell, id: id) }
        return cell
      }
      let cell = table.dequeueReusableCell(withIdentifier: "slot", for: path)
      self.showSlot(cell, id: id)
      return cell
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.register(MobileInspectorTaskCell.self, forCellReuseIdentifier: "task")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "slot")
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 52
      tableView.contentInset.bottom = Theme.Spacing.medium
      tableView.accessibilityLabel = "Tasks"
    }

    func update(_ next: InspectorTaskList, environment: EnvironmentValues) {
      loadViewIfNeeded()
      let last = list?.jump
      list = next
      self.environment = environment
      if source.snapshot().itemIdentifiers != next.rows.ids {
        var snapshot = NSDiffableDataSourceSnapshot<Int, InspectorTaskRows.ID>()
        snapshot.appendSections([0])
        snapshot.appendItems(next.rows.ids)
        source.apply(snapshot, animatingDifferences: false)
      }
      for cell in tableView.visibleCells {
        guard let path = tableView.indexPath(for: cell), let id = source.itemIdentifier(for: path)
        else { continue }
        if let task = cell as? MobileInspectorTaskCell {
          show(task, id: id)
        } else {
          showSlot(cell, id: id)
        }
      }
      if let jump = next.jump, jump != last, let path = source.indexPath(for: .task(jump.id)) {
        tableView.scrollToRow(
          at: path, at: .middle, animated: !environment.accessibilityReduceMotion)
      }
      updateClock()
    }

    private func show(_ cell: MobileInspectorTaskCell, id: InspectorTaskRows.ID) {
      guard let list, case .task(let id) = id, let row = list.rows.tasks[id] else { return }
      cell.toggle = { [weak self] in self?.list?.toggle($0) }
      cell.perform = { [weak self] in self?.list?.perform($0, action: $1) }
      cell.open = { [weak self] in self?.list?.showInChat($0) }
      cell.show(
        row, expanded: list.expanded.contains(id), flashed: list.jump?.id == id, in: environment)
    }

    private func showSlot(_ cell: UITableViewCell, id: InspectorTaskRows.ID) {
      guard let list else { return }
      cell.selectionStyle = .none
      cell.backgroundColor = .clear
      let environment = environment
      cell.contentConfiguration = UIHostingConfiguration {
        list.slot(id).environment(\.self, environment)
      }.margins(.all, 0)
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      updateClock()
    }
    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      setInterval(nil)
    }
    override func tableView(
      _ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath
    ) {
      updateClock(including: cell as? MobileInspectorTaskCell)
    }
    override func tableView(
      _ tableView: UITableView, didEndDisplaying cell: UITableViewCell,
      forRowAt indexPath: IndexPath
    ) {
      updateClock()
    }

    private func updateClock(including upcoming: MobileInspectorTaskCell? = nil) {
      guard viewIfLoaded?.window != nil else {
        setInterval(nil)
        return
      }
      let visible = tableView.visibleCells.compactMap { ($0 as? MobileInspectorTaskCell)?.interval }
      let next = (visible + [upcoming?.interval].compactMap(\.self)).min()
      setInterval(next)
    }

    func stopClock() { setInterval(nil) }

    private func setInterval(_ next: TimeInterval?) {
      guard interval != next else { return }
      interval = next
      timer?.invalidate()
      timer = nil
      guard let next else { return }
      let timer = Timer(timeInterval: next, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          let now = Date.now
          for case let cell as MobileInspectorTaskCell in self.tableView.visibleCells
          where cell.interval != nil { cell.tick(now) }
        }
      }
      timer.tolerance = next * 0.1
      RunLoop.main.add(timer, forMode: .common)
      self.timer = timer
    }
  }
#endif
