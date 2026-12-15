#if os(iOS)
  import OmnigentPlatform
  import UIKit

  struct MobileComposerSubagentList: NativeControlConfiguration {
    let children: [SubagentChild]
    let label: String
    let open: (@MainActor (String) -> Void)?

    typealias Coordinator = Void
    typealias Control = Controller
    func makeControl(context: Context) -> Controller { Controller(style: .plain) }
    func refresh(_ controller: Controller, context: Context) {
      controller.show(self, environment: context.environment)
    }
    func measure(
      _ proposal: ControlSizeLimit, control uiViewController: Controller, context: Context
    )
      -> CGSize?
    {
      let available = min(proposal.height ?? 380, 380)
      var height = 2 * Theme.Spacing.small
      for child in children {
        if height >= available { break }
        height += uiViewController.metrics.height(for: child)
      }
      return CGSize(width: proposal.width ?? 360, height: min(available, height))
    }

    private final class SubagentTable: UITableView {
      var usesAssistiveNavigation = false

      override func focusItems(in rect: CGRect) -> [any UIFocusItem] {
        // Before keyboard focus enters the chooser, search only the rows the user can see.
        // UIKit otherwise builds offscreen cells to resolve its focus map during touch scrolling.
        let focusedItem = UIFocusSystem.focusSystem(for: self)?.focusedItem
        if usesAssistiveNavigation || isFocused || focusedItem.map(contains) == true {
          return super.focusItems(in: rect)
        }
        let visible = bounds.intersection(rect)
        return visible.isEmpty ? [] : super.focusItems(in: visible)
      }
    }

    final class Controller: UITableViewController {
      fileprivate var metrics = MobileComposerSubagentCell.Metrics(traits: .current)
      private var current: MobileComposerSubagentList?
      private var colors: [ThemeColor: UIColor] = [:]

      private lazy var navigationKeys = [
        (UIKeyCommand.inputUpArrow, #selector(previousChild)),
        (UIKeyCommand.inputDownArrow, #selector(nextChild)),
        ("\r", #selector(openSelectedChild)), (" ", #selector(openSelectedChild)),
      ].map { input, action in
        let key = UIKeyCommand(input: input, modifierFlags: [], action: action)
        key.wantsPriorityOverSystemBehavior = true
        return key
      }

      override func loadView() {
        tableView = SubagentTable(frame: .zero, style: .plain)
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(MobileComposerSubagentCell.self, forCellReuseIdentifier: "subagent")
        tableView.backgroundColor = .clear
        tableView.separatorStyle = .none
        tableView.contentInsetAdjustmentBehavior = .never
        let padding = CGRect(x: 0, y: 0, width: 1, height: Theme.Spacing.small)
        tableView.tableHeaderView = UIView(frame: padding)
        tableView.tableFooterView = UIView(frame: padding)
        // Rows are local and cheap to configure when revealed during a page jump.
        tableView.isPrefetchingEnabled = false
        tableView.estimatedRowHeight = 0
        tableView.allowsFocus = true
        tableView.selectionFollowsFocus = false
      }

      func show(_ next: MobileComposerSubagentList, environment: NativeViewContext) {
        loadViewIfNeeded()
        (tableView as? SubagentTable)?.usesAssistiveNavigation =
          environment.accessibilityVoiceOverEnabled || environment.accessibilitySwitchControlEnabled
        let old = current
        current = next
        tableView.accessibilityLabel = next.label
        let traits = UITraitCollection(
          preferredContentSizeCategory: environment.dynamicTypeSize.category)
        let style = MobileComposerSubagentCell.Metrics(traits: traits)
        let palette = Dictionary(
          uniqueKeysWithValues: [ThemeColor.attention, .failure, .secondary].map {
            ($0, $0.resolve(in: environment))
          })
        let newHeights = metrics != style
        let restyle = newHeights || colors != palette
        colors = palette
        metrics = style
        updateSelectionAvailability(next.open != nil)
        guard let old else {
          tableView.reloadData()
          return
        }
        let sameIDs = old.children.elementsEqual(next.children) { $0.id == $1.id }
        let sameHeights =
          !newHeights && sameIDs
          && old.children.elementsEqual(next.children) {
            $0.composerShowsProgress == $1.composerShowsProgress
              && ($0.composerSubtitle == nil) == ($1.composerSubtitle == nil)
          }
        let anchor = sameHeights ? nil : scrollAnchor(in: old.children)
        if sameIDs {
          refreshVisibleRows(from: old, to: next, restyle: restyle)
          if !sameHeights {
            UIView.performWithoutAnimation {
              tableView.beginUpdates()
              tableView.endUpdates()
            }
          }
        } else {
          reloadRows(from: old, to: next)
        }
        if let anchor, let row = next.children.firstIndex(where: { $0.id == anchor.id }) {
          tableView.layoutIfNeeded()
          let offset = tableView.rectForRow(at: IndexPath(row: row, section: 0)).minY + anchor.delta
          let bottom =
            tableView.contentSize.height - tableView.bounds.height
            + tableView.adjustedContentInset.bottom
          tableView.contentOffset.y = max(-tableView.adjustedContentInset.top, min(bottom, offset))
        }
      }

      private func updateSelectionAvailability(_ enabled: Bool) {
        tableView.allowsSelection = enabled
        if !enabled, let selected = tableView.indexPathForSelectedRow {
          tableView.deselectRow(at: selected, animated: false)
        }
      }

      private func reloadRows(
        from old: MobileComposerSubagentList, to next: MobileComposerSubagentList
      ) {
        let selectedID = tableView.indexPathForSelectedRow.flatMap {
          old.children.indices.contains($0.row) ? old.children[$0.row].id : nil
        }
        tableView.reloadData()
        if next.open != nil, let selectedID,
          let row = next.children.firstIndex(where: { $0.id == selectedID })
        {
          tableView.selectRow(
            at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
        }
      }

      private func refreshVisibleRows(
        from old: MobileComposerSubagentList, to next: MobileComposerSubagentList, restyle: Bool
      ) {
        for case let cell as MobileComposerSubagentCell in tableView.visibleCells {
          guard let row = tableView.indexPath(for: cell)?.row else { continue }
          if restyle || old.children[row] != next.children[row]
            || (old.open == nil) != (next.open == nil)
          {
            configure(cell, row: row)
          }
        }
      }

      private func scrollAnchor(in children: [SubagentChild]) -> (id: String, delta: CGFloat)? {
        guard let path = tableView.indexPathsForVisibleRows?.min(),
          children.indices.contains(path.row)
        else {
          return nil
        }
        return (
          children[path.row].id, tableView.contentOffset.y - tableView.rectForRow(at: path).minY
        )
      }

      private func configure(_ cell: MobileComposerSubagentCell, row: Int) {
        guard let current else { return }
        let child = current.children[row]
        cell.show(
          child, metrics: metrics, tint: colors[child.composerStatusTint] ?? .secondaryLabel,
          enabled: current.open != nil)
        cell.activate = { [weak self] id in self?.current?.open?(id) }
      }

      override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        current?.children.count ?? 0
      }

      override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath)
        -> CGFloat
      {
        guard let current else { return 0 }
        return metrics.height(for: current.children[indexPath.row])
      }

      override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath)
        -> UITableViewCell
      {
        let cell = tableView.dequeueReusableCell(withIdentifier: "subagent", for: indexPath)
        if let row = cell as? MobileComposerSubagentCell { configure(row, row: indexPath.row) }
        return cell
      }

      override func tableView(
        _ tableView: UITableView, performPrimaryActionForRowAt path: IndexPath
      ) {
        tableView.deselectRow(at: path, animated: false)
        guard let current, current.children.indices.contains(path.row) else { return }
        current.open?(current.children[path.row].id)
      }

      override func tableView(_ tableView: UITableView, canFocusRowAt indexPath: IndexPath) -> Bool
      {
        current?.open != nil
      }

      override func tableView(
        _ tableView: UITableView, canPerformPrimaryActionForRowAt indexPath: IndexPath
      ) -> Bool {
        current?.open != nil
      }

      override func indexPathForPreferredFocusedView(in tableView: UITableView) -> IndexPath? {
        tableView.indexPathForSelectedRow ?? tableView.indexPathsForVisibleRows?.first
      }
    }
  }

  extension MobileComposerSubagentList.Controller {
    override var keyCommands: [UIKeyCommand] {
      guard current?.open != nil else { return [] }
      return navigationKeys
    }

    @objc private func previousChild() { moveSelection(by: -1) }
    @objc private func nextChild() { moveSelection(by: 1) }
    @objc private func openSelectedChild() {
      guard let path = tableView.indexPathForSelectedRow else { return }
      tableView(tableView, performPrimaryActionForRowAt: path)
    }

    private func moveSelection(by step: Int) {
      guard let current, current.open != nil, !current.children.isEmpty else { return }
      let row: Int
      if let selected = tableView.indexPathForSelectedRow {
        row = max(0, min(current.children.count - 1, selected.row + step))
      } else {
        row = tableView.indexPathsForVisibleRows?.min()?.row ?? 0
      }
      let path = IndexPath(row: row, section: 0)
      let rect = tableView.rectForRow(at: path)
      let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
      let position: UITableView.ScrollPosition
      if rect.minY < viewport.minY {
        position = .top
      } else if rect.maxY > viewport.maxY {
        position = .bottom
      } else {
        position = .none
      }
      tableView.selectRow(at: path, animated: false, scrollPosition: position)
    }
  }
#endif
