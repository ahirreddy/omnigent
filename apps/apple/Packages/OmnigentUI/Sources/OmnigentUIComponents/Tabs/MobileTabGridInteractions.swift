#if os(iOS)
  import CoreTransferable
  import SwiftUI
  import UIKit

  extension MobileTabGridController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
      _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession,
      at path: IndexPath
    ) -> [UIDragItem] {
      guard let id = source.itemIdentifier(for: path) else { return [] }
      return [TabReorderDrag(scope: scope, tab: id).dragItem()]
    }

    func collectionView(
      _ collectionView: UICollectionView,
      dragSessionIsRestrictedToDraggingApplication session: any UIDragSession
    ) -> Bool {
      true
    }

    func collectionView(
      _ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
      withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
      guard let move = drop(session.items, onto: destination),
        grid?.state.overviewMoveIndex(for: move.from, onto: move.to) != nil
      else {
        return UICollectionViewDropProposal(operation: .cancel)
      }
      return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
      _ collectionView: UICollectionView,
      performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
      guard let destination = coordinator.destinationIndexPath,
        let move = drop(coordinator.items.map(\.dragItem), onto: destination),
        grid?.move(move.from, move.to) == true
      else { return }
      coordinator.drop(move.item, toItemAt: destination)
    }

    private struct Move {
      let item: UIDragItem
      let from: String
      let to: String
    }

    private func drop(_ items: [UIDragItem], onto destination: IndexPath?) -> Move? {
      guard items.count == 1, let item = items.first,
        let payload = item.localObject as? TabReorderDrag,
        let from = TabReorderDrag.source(in: [payload], scope: scope),
        let destination, let to = source.itemIdentifier(for: destination)
      else { return nil }
      return Move(item: item, from: from, to: to)
    }

    func moveEntries(for id: String) -> [TabMenuEntry.Item] {
      guard let grid, let index = grid.matches.firstIndex(where: { $0.id == id }) else { return [] }
      let before = grid.matches[..<index].last {
        grid.state.overviewMoveIndex(for: id, onto: $0.id) != nil
      }
      let after = grid.matches[(index + 1)...].first {
        grid.state.overviewMoveIndex(for: id, onto: $0.id) != nil
      }
      var items: [TabMenuEntry.Item] = []
      if let before {
        items.append(
          .init(title: "Move Earlier", symbol: "arrow.backward") { [weak self] in
            _ = self?.grid?.move(id, before.id)
          })
      }
      if let after {
        items.append(
          .init(title: "Move Later", symbol: "arrow.forward") { [weak self] in
            _ = self?.grid?.move(id, after.id)
          })
      }
      return items
    }

    override func collectionView(
      _ collectionView: UICollectionView,
      contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard indexPaths.count == 1, let path = indexPaths.first,
        let id = source.itemIdentifier(for: path)
      else { return nil }
      let provider: UIContextMenuActionProvider = { [weak self] _ in self?.menu(for: id) }
      return UIContextMenuConfiguration(
        identifier: nil, previewProvider: nil, actionProvider: provider)
    }

    private func entries(for id: String) -> [TabMenuEntry] {
      guard let tab = tabs[id], let grid else { return [] }
      let tabMenu = TabContextMenu(
        tab: tab, actions: grid.actions,
        canCloseToRight: grid.state.unpinned.last?.id != id, isSplit: grid.state.split != nil,
        numberedPanes: grid.state.numberedPanes)
      return moveEntries(for: id).map(TabMenuEntry.action)
        + tabMenu.commands(copy: environment.copyWithConfirmation)
    }

    func menu(for id: String) -> UIMenu? { MobileTabMenu.menu(entries(for: id)) }

    func accessibleCommands(for id: String) -> [TabMenuEntry.Item] {
      MobileTabMenu.accessible(entries(for: id))
    }
  }
#endif
