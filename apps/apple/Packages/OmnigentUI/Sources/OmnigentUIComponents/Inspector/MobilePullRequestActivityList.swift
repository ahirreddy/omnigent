#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobilePullRequestActivityList: NativeControlConfiguration {
    let feed: PullRequestActivityFeed
    typealias Coordinator = Void
    typealias Control = MobilePRActivityController
    func makeControl(context: Context) -> MobilePRActivityController {
      MobilePRActivityController(style: .plain)
    }
    func refresh(_ controller: MobilePRActivityController, context: Context) {
      controller.update(feed, environment: context.environment)
    }
  }

  final class MobilePRActivityController: UITableViewController {
    private var feed: PullRequestActivityFeed?
    private var environment = NativeViewContext()
    private var style: PullRequestActivityStyle?
    private var ids: [String] = []
    private var follow = false
    private var anchor: (id: String, offset: CGFloat)?

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.backgroundColor = .clear
      tableView.separatorStyle = .none
      tableView.rowHeight = UITableView.automaticDimension
      tableView.selfSizingInvalidation = .enabledIncludingConstraints
      tableView.estimatedRowHeight = 54
      tableView.accessibilityLabel = "Pull request activity"
      tableView.register(MobilePREventCell.self, forCellReuseIdentifier: "event")
      tableView.register(MobilePRCommentCell.self, forCellReuseIdentifier: "comment")
    }

    func update(_ next: PullRequestActivityFeed, environment: NativeViewContext) {
      loadViewIfNeeded()
      let switched = feed?.pullRequestURL != next.pullRequestURL
      let atBottom =
        switched
        || tableView.contentOffset.y + tableView.bounds.height >= tableView.contentSize.height - 2
      feed = next
      self.environment = environment
      style = .init(environment)
      let nextIDs = next.rows.map(\.id)
      if switched || ids != nextIDs {
        anchor = atBottom ? nil : visibleAnchor()
        ids = nextIDs
        follow = atBottom
        tableView.reloadData()
        view.setNeedsLayout()
      } else {
        for cell in tableView.visibleCells {
          if let path = tableView.indexPath(for: cell) { show(cell, index: path.row) }
        }
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      guard tableView.bounds.height > 0, !ids.isEmpty else { return }
      let top = max(
        0,
        tableView.bounds.height - tableView.safeAreaInsets.top
          - tableView.safeAreaInsets.bottom - tableView.contentSize.height)
      if abs(tableView.contentInset.top - top) >= 0.5 { tableView.contentInset.top = top }
      if follow {
        follow = false
        tableView.scrollToRow(
          at: IndexPath(row: ids.count - 1, section: 0), at: .bottom, animated: false)
      } else if let anchor {
        self.anchor = nil
        if let index = ids.firstIndex(of: anchor.id) {
          let path = IndexPath(row: index, section: 0)
          tableView.scrollToRow(at: path, at: .top, animated: false)
          tableView.contentOffset.y = tableView.rectForRow(at: path).minY + anchor.offset
        }
      }
    }

    private func visibleAnchor() -> (String, CGFloat)? {
      guard let path = tableView.indexPathsForVisibleRows?.min(), ids.indices.contains(path.row)
      else { return nil }
      return (ids[path.row], tableView.contentOffset.y - tableView.rectForRow(at: path).minY)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      ids.count
    }
    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let row = feed?.rows[path.row]
      let cell = tableView.dequeueReusableCell(
        withIdentifier: row?.event == nil ? "comment" : "event", for: path)
      cell.selectionStyle = .none
      cell.backgroundColor = .clear
      show(cell, index: path.row)
      return cell
    }

    private func show(_ cell: UITableViewCell, index: Int) {
      guard let feed, let style, feed.rows.indices.contains(index) else { return }
      let row = feed.rows[index]
      if let cell = cell as? MobilePREventCell, let event = row.event {
        cell.face.show(.init(event: event), provider: feed.provider, style: style, open: feed.open)
        cell.measure(tableView.bounds.width)
      } else if let cell = cell as? MobilePRCommentCell {
        cell.comment.show(
          row, feed: feed, style: style, values: environment, cellWidth: tableView.bounds.width)
      }
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath)
      -> IndexPath?
    { nil }
  }

  final class MobilePRCommentCell: UITableViewCell {
    lazy var comment = PullRequestCommentView(in: contentView)

    override func layoutSubviews() {
      if bounds.width > 0 { comment.measure(bounds.width) }
      super.layoutSubviews()
    }
  }

  final class MobilePREventCell: UITableViewCell {
    let face = PullRequestActivityFace(frame: .zero)
    private lazy var faceHeight = face.heightAnchor.constraint(equalToConstant: 20)
    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      face.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(face)
      NSLayoutConstraint.activate([
        face.leadingAnchor.constraint(
          equalTo: contentView.leadingAnchor, constant: Theme.Spacing.medium + Theme.Spacing.small),
        face.trailingAnchor.constraint(
          equalTo: contentView.trailingAnchor, constant: -Theme.Spacing.medium - Theme.Spacing.small
        ),
        face.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Theme.Spacing.small),
        face.bottomAnchor.constraint(
          equalTo: contentView.bottomAnchor, constant: -Theme.Spacing.small), faceHeight,
      ])
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func measure(_ width: CGFloat) {
      let measured =
        face.layout(for: max(1, width - 2 * (Theme.Spacing.medium + Theme.Spacing.small)))?.size
        .height ?? 18
      if faceHeight.constant != measured { faceHeight.constant = measured }
    }
    override func layoutSubviews() {
      if bounds.width > 0 { measure(bounds.width) }
      super.layoutSubviews()
    }
  }
#endif
