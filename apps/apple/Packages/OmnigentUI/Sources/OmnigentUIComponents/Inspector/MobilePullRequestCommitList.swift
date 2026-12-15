#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobilePullRequestCommitList: NativeControlConfiguration {
    let history: PullRequestCommitHistory

    typealias Coordinator = Void
    typealias Control = MobileCommitHistoryController
    func makeControl(context: Context) -> MobileCommitHistoryController {
      MobileCommitHistoryController(style: .plain)
    }
    func refresh(_ controller: MobileCommitHistoryController, context: Context) {
      controller.update(history, environment: context.environment)
    }
  }

  final class MobileCommitHistoryController: UITableViewController {
    private var history: PullRequestCommitHistory?
    private var style: PullRequestCommitCard.Style?

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.accessibilityLabel = "Commit history"
      tableView.register(MobileCommitHistoryCell.self, forCellReuseIdentifier: "commit")
    }

    func update(_ next: PullRequestCommitHistory, environment: NativeViewContext) {
      loadViewIfNeeded()
      let previous = history
      history = next
      let style = PullRequestCommitCard.Style(environment)
      self.style = style
      if tableView.rowHeight != style.rowHeight { tableView.rowHeight = style.rowHeight }
      if previous?.rows.elementsEqual(next.rows, by: { $0.sha == $1.sha }) != true {
        tableView.reloadData()
      } else {
        for cell in tableView.visibleCells {
          if let cell = cell as? MobileCommitHistoryCell, let index = tableView.indexPath(for: cell)
          {
            show(cell, at: index)
          }
        }
      }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      history?.rows.count ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let cell = tableView.dequeueReusableCell(withIdentifier: "commit", for: path)
      if let cell = cell as? MobileCommitHistoryCell { show(cell, at: path) }
      return cell
    }

    private func show(_ cell: MobileCommitHistoryCell, at path: IndexPath) {
      guard let history, let style, history.rows.indices.contains(path.row) else { return }
      cell.show(history.rows[path.row], style: style, history: history, now: .now)
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt path: IndexPath) -> IndexPath?
    {
      history?.open == nil ? nil : path
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      guard let history, history.rows.indices.contains(path.row) else { return }
      history.activate(history.rows[path.row].sha, newTab: false)
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath,
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let history, history.rows.indices.contains(path.row), history.openInTab != nil else {
        return nil
      }
      let sha = history.rows[path.row].sha
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        UIMenu(children: [
          UIAction(title: PullRequestCommitHistory.openInTabTitle) { [weak self] _ in
            self?.history?.openInTab?(sha)
          }
        ])
      }
    }
  }

  final class MobileCommitHistoryCell: UITableViewCell {
    let card = PullRequestCommitCard(frame: .zero)
    private var sha = ""
    private var open: (@MainActor (String) -> Void)?
    private var openInTab: (@MainActor (String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      isAccessibilityElement = true
      backgroundColor = .clear
      card.isOpaque = false
      card.backgroundColor = .clear
      card.contentMode = .redraw
      card.isUserInteractionEnabled = false
      card.isAccessibilityElement = false
      card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      card.frame = contentView.bounds
      contentView.addSubview(card)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(
      _ commit: PullRequestCommitRow, style: PullRequestCommitCard.Style,
      history: PullRequestCommitHistory, now: Date
    ) {
      let hadTabAction = openInTab != nil
      sha = commit.sha
      open = history.open
      openInTab = history.openInTab
      guard
        card.show(commit, style: style, enabled: open != nil, now: now)
          || hadTabAction != (openInTab != nil)
      else { return }
      accessibilityIdentifier = "pr-commit-\(commit.shortSha)"
      accessibilityLabel = commit.historyLabel(now: now)
      accessibilityTraits = open == nil ? [.button, .notEnabled] : .button
      let tabTitle = PullRequestCommitHistory.openInTabTitle
      accessibilityCustomActions =
        openInTab == nil
        ? nil
        : [
          UIAccessibilityCustomAction(name: tabTitle) { [weak self] _ in
            guard let self, let openInTab else { return false }
            openInTab(sha)
            return true
          }
        ]
    }

    override func accessibilityActivate() -> Bool {
      guard let open else { return false }
      open(sha)
      return true
    }
  }
#endif
