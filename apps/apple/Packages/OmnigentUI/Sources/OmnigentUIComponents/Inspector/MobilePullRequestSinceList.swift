#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobilePullRequestSinceList: NativeControlConfiguration {
    let state: PullRequestChangesSinceState
    let select: (String?) -> Void

    typealias Coordinator = Void
    typealias Control = Controller
    func makeControl(context: Context) -> Controller { Controller(style: .plain) }

    func refresh(_ controller: Controller, context: Context) {
      controller.update(state, style: .init(context.environment), select: select)
    }

    func measure(
      _ proposal: ControlSizeLimit, control uiViewController: Controller, context: Context
    )
      -> CGSize?
    {
      PullRequestSinceOptions(state).size(for: proposal, style: .init(context.environment))
    }

    final class Controller: UITableViewController {
      private var options: PullRequestSinceOptions?
      private var style: PullRequestSinceOptions.Style?
      private var select: ((String?) -> Void)?

      override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityLabel = "Changes since"
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "option")
      }

      func update(
        _ state: PullRequestChangesSinceState, style: PullRequestSinceOptions.Style,
        select: @escaping (String?) -> Void
      ) {
        loadViewIfNeeded()
        self.select = select
        guard options?.state != state || self.style != style else { return }
        options = PullRequestSinceOptions(state)
        self.style = style
        tableView.rowHeight = style.rowHeight
        tableView.reloadData()
      }

      override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        options?.count ?? 0
      }

      override func tableView(_ tableView: UITableView, heightForRowAt path: IndexPath) -> CGFloat {
        guard let options, let style else { return tableView.rowHeight }
        return style.height(of: options[path.row], width: tableView.bounds.width)
      }

      override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath)
        -> UITableViewCell
      {
        let cell = tableView.dequeueReusableCell(withIdentifier: "option", for: path)
        guard let options, let style else { return cell }
        let row = options[path.row]
        let current = row.isCurrent(options.state.selected)
        var content = UIListContentConfiguration.cell()
        content.attributedText = style.title(for: row)
        content.textProperties.numberOfLines = row.isChoice ? 1 : 0
        content.directionalLayoutMargins = .init(
          top: 0, leading: Theme.Spacing.small, bottom: 0, trailing: Theme.Spacing.small)
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        cell.accessoryType = current ? .checkmark : .none
        if row == .loading {
          let spinner = UIActivityIndicatorView(style: .medium)
          spinner.startAnimating()
          cell.accessoryView = spinner
        } else {
          cell.accessoryView = nil
        }
        cell.accessibilityLabel = row.label
        cell.accessibilityTraits = row.isChoice ? .button : .staticText
        if current { cell.accessibilityTraits.insert(.selected) }
        return cell
      }

      override func tableView(_ tableView: UITableView, canFocusRowAt path: IndexPath) -> Bool {
        options?[path.row].isChoice == true
      }

      override func tableView(_ tableView: UITableView, shouldHighlightRowAt path: IndexPath)
        -> Bool
      {
        options?[path.row].isChoice == true
      }

      override func tableView(
        _ tableView: UITableView, canPerformPrimaryActionForRowAt path: IndexPath
      ) -> Bool {
        options?[path.row].isChoice == true
      }

      override func tableView(
        _ tableView: UITableView, performPrimaryActionForRowAt path: IndexPath
      ) {
        tableView.deselectRow(at: path, animated: false)
        guard let options, let select else { return }
        options[path.row].choose(select)
      }
    }
  }
#endif
