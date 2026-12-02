#if os(iOS)
  import SwiftUI
  import UIKit

  struct MobileComposerSubagentList: UIViewControllerRepresentable {
    let children: [SubagentChild]
    let label: String
    let open: (@MainActor (String) -> Void)?

    func makeUIViewController(context: Context) -> Controller { Controller(style: .plain) }
    func updateUIViewController(_ controller: Controller, context: Context) {
      controller.show(self, environment: context.environment)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: Controller, context: Context)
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

    final class Controller: UITableViewController {
      fileprivate var metrics = MobileComposerSubagentCell.Metrics(traits: .current)
      private var current: MobileComposerSubagentList?
      private var colors: [ThemeColor: UIColor] = [:]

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

      func show(_ next: MobileComposerSubagentList, environment: EnvironmentValues) {
        loadViewIfNeeded()
        let old = current
        current = next
        tableView.accessibilityLabel = next.label
        let traits = UITraitCollection(
          preferredContentSizeCategory: UIContentSizeCategory(environment.dynamicTypeSize))
        let style = MobileComposerSubagentCell.Metrics(traits: traits)
        let palette = Dictionary(
          uniqueKeysWithValues: [ThemeColor.attention, .failure, .secondary].map {
            ($0, UIColor($0.resolve(in: environment)))
          })
        let newHeights = metrics != style
        let restyle = newHeights || colors != palette
        colors = palette
        metrics = style
        tableView.allowsSelection = next.open != nil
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
          tableView.reloadData()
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
#endif
