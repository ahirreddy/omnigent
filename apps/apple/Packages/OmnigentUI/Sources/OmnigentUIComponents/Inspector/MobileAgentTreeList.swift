#if canImport(UIKit)
  import OmnigentPlatform
  import UIKit

  struct MobileAgentTreeList: NativeControlConfiguration {
    let state: AgentTreeState
    let collapsed: Set<String>
    let open: (@MainActor (String) -> Void)?
    let toggle: @MainActor (String) -> Void

    typealias Coordinator = Void
    typealias Control = MobileAgentTreeController
    func makeControl(context: Context) -> MobileAgentTreeController {
      MobileAgentTreeController(style: .plain)
    }

    func refresh(_ controller: MobileAgentTreeController, context: Context) {
      controller.update(self, style: AgentTreeCellStyle(environment: context.environment))
    }
  }

  final class MobileAgentTreeController: UITableViewController {
    private var rows: [AgentTreeListRow.ID: AgentTreeListRow] = [:]
    private var displayed: MobileAgentTreeList?
    private var style = AgentTreeCellStyle(environment: NativeViewContext())
    private lazy var source = UITableViewDiffableDataSource<Int, AgentTreeListRow.ID>(
      tableView: tableView
    ) { [weak self] table, indexPath, id in
      guard let self, let row = rows[id] else { return nil }
      switch row {
      case .agent(let node):
        guard
          let cell = table.dequeueReusableCell(withIdentifier: "agent", for: indexPath)
            as? MobileAgentTreeCell,
          let displayed
        else { return nil }
        cell.show(
          node, current: node.id == displayed.state.currentID,
          collapsed: displayed.collapsed.contains(node.id),
          canOpen: displayed.open != nil, style: style)
        cell.open = { [weak self] id in self?.open(id) }
        cell.toggle = { [weak self] id in self?.displayed?.toggle(id) }
        return cell
      case .error, .hint:
        let cell = table.dequeueReusableCell(withIdentifier: "notice", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = row.message
        content.textProperties.font = .preferredFont(forTextStyle: .caption1)
        content.textProperties.color = row == .hint ? .secondaryLabel : style.failure
        if case .error = row {
          content.image = UIImage(systemName: "exclamationmark.triangle")
          content.imageProperties.tintColor = content.textProperties.color
        }
        cell.contentConfiguration = content
        cell.backgroundConfiguration = .clear()
        cell.selectionStyle = .none
        return cell
      }
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      tableView.backgroundColor = .clear
      tableView.rowHeight = UITableView.automaticDimension
      tableView.estimatedRowHeight = 62
      tableView.accessibilityLabel = "Agents"
      tableView.register(MobileAgentTreeCell.self, forCellReuseIdentifier: "agent")
      tableView.register(UITableViewCell.self, forCellReuseIdentifier: "notice")
    }

    func update(_ next: MobileAgentTreeList, style nextStyle: AgentTreeCellStyle) {
      loadViewIfNeeded()
      let previous = displayed
      displayed = next
      let refreshAll = nextStyle != style || (previous?.open != nil) != (next.open != nil)
      style = nextStyle
      var changed = Set<AgentTreeListRow.ID>()
      var snapshot = source.snapshot()
      let projected =
        previous?.state.nodes != next.state.nodes || previous?.collapsed != next.collapsed
        || previous?.state.errorMessage != next.state.errorMessage
      if projected {
        let visible = next.state.listRows(collapsed: next.collapsed)
        let ids = visible.map(\.id)
        for row in visible where rows[row.id] != row { changed.insert(row.id) }
        let previousFolds = previous?.collapsed ?? []
        changed.formUnion(
          previousFolds.symmetricDifference(next.collapsed).map(AgentTreeListRow.ID.agent))
        rows = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        if ids != snapshot.itemIdentifiers {
          snapshot = NSDiffableDataSourceSnapshot<Int, AgentTreeListRow.ID>()
          snapshot.appendSections([0])
          snapshot.appendItems(ids)
        }
      }
      if previous?.state.currentID != next.state.currentID {
        if let previous { changed.insert(.agent(previous.state.currentID)) }
        changed.insert(.agent(next.state.currentID))
      }
      if refreshAll { changed.formUnion(rows.keys) }
      let retained = changed.filter { rows[$0] != nil && source.indexPath(for: $0) != nil }
      if !retained.isEmpty { snapshot.reconfigureItems(Array(retained)) }
      if projected || !retained.isEmpty { source.apply(snapshot, animatingDifferences: false) }
    }

    private func open(_ id: String) {
      guard let displayed, id != displayed.state.currentID else { return }
      displayed.open?(id)
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath)
      -> Bool
    {
      guard case .agent(let id) = source.itemIdentifier(for: indexPath), let displayed else {
        return false
      }
      return id != displayed.state.currentID && displayed.open != nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      tableView.deselectRow(at: indexPath, animated: false)
      if case .agent(let id) = source.itemIdentifier(for: indexPath) { open(id) }
    }
  }
#endif
