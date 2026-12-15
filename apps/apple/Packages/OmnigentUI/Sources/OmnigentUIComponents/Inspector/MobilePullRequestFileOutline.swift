#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct PullRequestFileOutline: NativeControlConfiguration {
    let files: [PullRequestTreeFile]
    let activePath: String?
    let viewedPaths: Set<String>
    @NativeValue var collapsed: Set<String>
    let jump: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobilePullRequestOutlineController
    func makeControl(context: Context) -> MobilePullRequestOutlineController {
      MobilePullRequestOutlineController(style: .plain)
    }
    func refresh(_ controller: MobilePullRequestOutlineController, context: Context) {
      controller.update(self, environment: context.environment)
    }
  }

  final class MobilePullRequestOutlineController: UITableViewController {
    private var outline = PullRequestOutlineRows()
    private var source: PullRequestFileOutline?
    private var style = MobilePullRequestOutlineCell.Style(.init())

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 30
      tableView.accessibilityLabel = "Changed files"
      tableView.register(MobilePullRequestOutlineCell.self, forCellReuseIdentifier: "path")
    }

    func update(_ next: PullRequestFileOutline, environment: NativeViewContext) {
      loadViewIfNeeded()
      source = next
      style = .init(environment)
      if outline.update(files: next.files, collapsed: next.collapsed) { tableView.reloadData() }
      refreshVisible()
    }

    private func refreshVisible() {
      for case let cell as MobilePullRequestOutlineCell in tableView.visibleCells {
        if let path = tableView.indexPath(for: cell) { show(cell, at: path.row) }
      }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      outline.rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let cell = tableView.dequeueReusableCell(withIdentifier: "path", for: path)
      if let cell = cell as? MobilePullRequestOutlineCell {
        cell.press = { [weak self, weak cell] in
          guard let self, let cell, let path = self.tableView.indexPath(for: cell) else {
            return false
          }
          return activate(row: path.row)
        }
        show(cell, at: path.row)
      }
      return cell
    }

    private func show(_ cell: MobilePullRequestOutlineCell, at index: Int) {
      guard let source, outline.rows.indices.contains(index) else { return }
      let row = outline.rows[index]
      cell.show(row, source: source, collapsed: outline.collapsed, style: style)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      _ = activate(row: indexPath.row)
    }

    private func activate(row index: Int) -> Bool {
      guard let source, outline.rows.indices.contains(index) else { return false }
      switch outline.rows[index].node {
      case .file(_, let file):
        guard let jump = source.jump else { return false }
        jump(file.path)
      case .folder:
        guard let change = outline.toggle(row: index) else { return false }
        source.collapsed = outline.collapsed
        let paths = change.changedRows.map { IndexPath(row: $0, section: 0) }
        if !paths.isEmpty {
          tableView.performBatchUpdates {
            if change.expanded {
              tableView.insertRows(at: paths, with: .none)
            } else {
              tableView.deleteRows(at: paths, with: .none)
            }
          }
        }
        let parent = IndexPath(row: index, section: 0)
        if let cell = tableView.cellForRow(at: parent) as? MobilePullRequestOutlineCell {
          show(cell, at: index)
        }
      }
      return true
    }
  }
#endif
