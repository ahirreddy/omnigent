#if os(iOS)
  import UIKit

  class MobileWorkspaceTableController: UITableViewController {
    private var viewportHeight: CGFloat = 0
    private var pendingReveal = false

    func revealSelection(at index: IndexPath) {
      if viewportHeight > 0 {
        scrollIntoView(index)
      } else {
        pendingReveal = true
        view.setNeedsLayout()
      }
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
      let previousHeight = viewportHeight
      viewportHeight = viewport.height
      guard viewport.height > 0, let index = tableView.indexPathForSelectedRow else { return }
      // A newly presented keyboard can shrink the table after selection was already revealed.
      let row = tableView.rectForRow(at: index)
      let wasVisible = row.minY < viewport.minY + previousHeight && row.maxY > viewport.minY
      if pendingReveal || (viewport.height < previousHeight && wasVisible) {
        pendingReveal = false
        scrollIntoView(index)
      }
    }

    private func scrollIntoView(_ index: IndexPath) {
      let viewport = tableView.bounds.inset(by: tableView.adjustedContentInset)
      let row = tableView.rectForRow(at: index)
      if row.minY < viewport.minY + max(0, tableView.sectionHeaderHeight) {
        tableView.scrollToRow(at: index, at: .top, animated: false)
      } else if row.maxY > viewport.maxY {
        tableView.scrollToRow(at: index, at: .bottom, animated: false)
      }
    }
  }
#endif
