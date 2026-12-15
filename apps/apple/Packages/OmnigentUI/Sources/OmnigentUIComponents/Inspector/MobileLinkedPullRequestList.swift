#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileLinkedPullRequestList: NativeControlConfiguration {
    let source: PullRequestList
    let now: Date
    typealias Coordinator = Void
    typealias Control = MobileLinkedRequestController
    func makeControl(context: Context) -> MobileLinkedRequestController {
      MobileLinkedRequestController(style: .plain)
    }
    func refresh(_ controller: MobileLinkedRequestController, context: Context) {
      controller.update(source, appearance: .init(context.environment), now: now)
    }
  }

  final class MobileLinkedRequestController: UITableViewController {
    private var source: PullRequestList?
    private var appearance: LinkedPullRequestFace.Appearance?
    private var now = Date.now

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.backgroundColor = .clear
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 64
      tableView.accessibilityLabel = "Linked pull requests"
      tableView.register(
        MobileLinkedRequestCell.self, forCellReuseIdentifier: "linked-request-cell")
    }

    func update(_ next: PullRequestList, appearance: LinkedPullRequestFace.Appearance, now: Date) {
      loadViewIfNeeded()
      let previous = source
      source = next
      self.appearance = appearance
      self.now = now
      if previous?.pullRequests.elementsEqual(next.pullRequests, by: { $0.id == $1.id }) != true {
        tableView.reloadData()
      } else {
        for case let cell as MobileLinkedRequestCell in tableView.visibleCells {
          if let path = tableView.indexPath(for: cell) { show(cell, row: path.row) }
        }
      }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      source?.pullRequests.count ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
      -> UITableViewCell
    {
      let cell = tableView.dequeueReusableCell(withIdentifier: "linked-request-cell", for: path)
      if let cell = cell as? MobileLinkedRequestCell { show(cell, row: path.row) }
      return cell
    }

    private func show(_ cell: MobileLinkedRequestCell, row: Int) {
      guard let source, let appearance, source.pullRequests.indices.contains(row) else { return }
      cell.show(source.pullRequests[row], source: source, appearance: appearance, now: now)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
      tableView.deselectRow(at: path, animated: false)
      guard let source, source.pullRequests.indices.contains(path.row) else { return }
      source.activation(for: source.pullRequests[path.row])()
    }

    override func tableView(
      _ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath, point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard let source, source.pullRequests.indices.contains(path.row) else { return nil }
      let commands = source.commands(for: source.pullRequests[path.row])
      guard !commands.isEmpty else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
        MobileLinkedRequestCell.menu(commands)
      }
    }
  }

  final class MobileLinkedRequestCell: UITableViewCell {
    let face = LinkedPullRequestFace(frame: .zero)
    let primary = UIButton(type: .custom)
    let more = UIButton(type: .system)
    private var open: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
      super.init(style: style, reuseIdentifier: reuseIdentifier)
      backgroundColor = .clear
      isAccessibilityElement = false
      for view in [face, primary, more] {
        view.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(view)
      }
      primary.addTarget(self, action: #selector(activate), for: .touchUpInside)
      more.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      more.showsMenuAsPrimaryAction = true
      accessibilityElements = [primary, more]
      let edge = Theme.Spacing.small
      NSLayoutConstraint.activate([
        face.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: edge),
        face.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -edge),
        face.topAnchor.constraint(equalTo: contentView.topAnchor, constant: edge),
        face.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -edge),
        primary.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        primary.trailingAnchor.constraint(equalTo: more.leadingAnchor),
        primary.topAnchor.constraint(equalTo: contentView.topAnchor),
        primary.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        more.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        more.widthAnchor.constraint(equalToConstant: 44),
        more.heightAnchor.constraint(equalToConstant: 44),
        more.topAnchor.constraint(equalTo: contentView.topAnchor),
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      _ item: PullRequestSummary, source: PullRequestList,
      appearance: LinkedPullRequestFace.Appearance, now: Date
    ) {
      face.show(item, extras: source.rows[item.url], appearance: appearance, now: now)
      open = source.activation(for: item)
      primary.accessibilityIdentifier = "pr-\(item.id)"
      primary.accessibilityLabel = face.spoken
      primary.accessibilityHint = ([item.url, face.hints].filter { !$0.isEmpty }).joined(
        separator: "\n")
      more.accessibilityIdentifier = "pr-actions-\(item.id)"
      more.accessibilityLabel = "Actions for \(item.numberLabel)"
      more.menu = Self.menu(source.commands(for: item))
    }

    @objc private func activate() { open?() }

    static func menu(_ commands: [PullRequestList.Command]) -> UIMenu {
      UIMenu(
        children: commands.map { command in
          UIAction(
            title: command.title, image: UIImage(systemName: command.symbol),
            attributes: command.destructive ? [.destructive] : []
          ) { _ in command.run() }
        })
    }
  }
#endif
