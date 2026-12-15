#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileComposerPullRequestList: NativeControlConfiguration {
    let pullRequests: [PullRequestSummary]
    let open: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = MobileComposerPullRequestTable
    func makeControl(context: Context) -> MobileComposerPullRequestTable {
      MobileComposerPullRequestTable(frame: .zero, style: .plain)
    }

    func refresh(_ table: MobileComposerPullRequestTable, context: Context) {
      table.update(self, environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiView: MobileComposerPullRequestTable, context: Context
    ) -> CGSize? {
      CGSize(
        width: proposal.width ?? uiView.bounds.width,
        height: min(proposal.height ?? .infinity, uiView.previewHeight))
    }
  }

  final class MobileComposerPullRequestTable: UITableView, UITableViewDataSource,
    UITableViewDelegate
  {
    private var source: MobileComposerPullRequestList?
    private var faceStyle: ComposerPullRequestFace.Style?
    private var enabled = false
    private let inset = Theme.Spacing.medium

    var previewHeight: CGFloat {
      min(
        320,
        CGFloat(source?.pullRequests.count ?? 0) * rowHeight + contentInset.top
          + contentInset.bottom)
    }

    override var intrinsicContentSize: CGSize {
      CGSize(width: UIView.noIntrinsicMetric, height: previewHeight)
    }

    override init(frame: CGRect, style: UITableView.Style) {
      super.init(frame: frame, style: style)
      backgroundColor = .clear
      separatorStyle = .none
      contentInsetAdjustmentBehavior = .never
      contentInset = UIEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
      alwaysBounceVertical = false
      estimatedRowHeight = 0
      rowHeight = Theme.Control.target
      accessibilityLabel = String(localized: "Pull requests")
      register(MobileComposerPullRequestCell.self, forCellReuseIdentifier: "composer-request")
      dataSource = self
      delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ next: MobileComposerPullRequestList, environment: NativeViewContext) {
      let style = ComposerPullRequestFace.Style(environment)
      let canOpen = environment.isEnabled && next.open != nil
      let old = source
      let previousHeight = previewHeight
      let restyle = faceStyle != style || enabled != canOpen
      source = next
      let sameRows = old?.pullRequests == next.pullRequests
      guard !sameRows || restyle else { return }
      let newOrder =
        !sameRows
        && old?.pullRequests.elementsEqual(next.pullRequests, by: { $0.id == $1.id }) != true
      let height = max(Theme.Control.target, style.rowHeight + Theme.Spacing.small)
      let resized = rowHeight != height
      let anchor: (id: String, delta: CGFloat)?
      if newOrder || resized, contentOffset.y > -contentInset.top,
        let first = indexPathsForVisibleRows?.min(),
        let old, old.pullRequests.indices.contains(first.row)
      {
        anchor = (old.pullRequests[first.row].id, contentOffset.y - rectForRow(at: first).minY)
      } else {
        anchor = nil
      }
      faceStyle = style
      enabled = canOpen
      if allowsSelection != canOpen { allowsSelection = canOpen }
      if resized { rowHeight = height }
      if previewHeight != previousHeight { invalidateIntrinsicContentSize() }
      if newOrder {
        reloadData()
      } else {
        for case let cell as MobileComposerPullRequestCell in visibleCells {
          guard let row = indexPath(for: cell)?.row,
            restyle || old?.pullRequests[row] != next.pullRequests[row]
          else { continue }
          configure(cell, row: row)
        }
      }
      if let anchor, let row = next.pullRequests.firstIndex(where: { $0.id == anchor.id }) {
        layoutIfNeeded()
        let position = rectForRow(at: IndexPath(row: row, section: 0)).minY + anchor.delta
        let bottom = contentSize.height - bounds.height + contentInset.bottom
        contentOffset.y = max(-contentInset.top, min(position, bottom))
      }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      source?.pullRequests.count ?? 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
      let cell = dequeueReusableCell(withIdentifier: "composer-request", for: path)
      if let cell = cell as? MobileComposerPullRequestCell { configure(cell, row: path.row) }
      return cell
    }

    private func configure(_ cell: MobileComposerPullRequestCell, row: Int) {
      guard let source, source.pullRequests.indices.contains(row), let faceStyle else { return }
      let item = source.pullRequests[row]
      cell.face.show(item, style: faceStyle, enabled: enabled)
      cell.accessibilityIdentifier = "composer-pr-\(item.id)"
      cell.accessibilityLabel = ComposerPullRequestFace.spoken(item)
      cell.accessibilityHint = String(localized: "Shows this pull request in the Pull Requests tab")
      cell.accessibilityTraits = enabled ? .button : [.button, .notEnabled]
      cell.activate = { [weak self, weak cell] in
        guard let self, let cell, let path = indexPath(for: cell) else { return false }
        return open(at: path)
      }
    }

    private func open(at path: IndexPath) -> Bool {
      guard enabled, let source, let open = source.open,
        source.pullRequests.indices.contains(path.row)
      else { return false }
      open(source.pullRequests[path.row].url)
      return true
    }

    func tableView(_ tableView: UITableView, canFocusRowAt path: IndexPath) -> Bool { enabled }

    func tableView(_ tableView: UITableView, canPerformPrimaryActionForRowAt path: IndexPath)
      -> Bool
    {
      enabled
    }

    func tableView(_ tableView: UITableView, performPrimaryActionForRowAt path: IndexPath) {
      deselectRow(at: path, animated: false)
      _ = open(at: path)
    }
  }

  final class MobileComposerPullRequestCell: UITableViewCell {
    let face = ComposerPullRequestFace(frame: .zero)
    var activate: (() -> Bool)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundConfiguration = .clear()
      isAccessibilityElement = true
      contentView.addSubview(face)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
      super.layoutSubviews()
      face.frame = contentView.bounds.insetBy(
        dx: min(Theme.Spacing.medium, contentView.bounds.width / 2), dy: 0)
    }

    override func accessibilityActivate() -> Bool { activate?() ?? false }
  }
#endif
