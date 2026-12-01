#if os(iOS)
  import UIKit

  extension MobileTabStripList: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(
      _ collectionView: UICollectionView, itemsForBeginning session: any UIDragSession,
      at path: IndexPath
    ) -> [UIDragItem] {
      guard let tab = tabID(at: path), let group,
        let cell = cellForItem(at: path) as? MobileTabStripCell,
        !cell.isAccessory(at: session.location(in: cell))
      else { return [] }
      return [TabReorderDrag(scope: group.scope, tab: tab).dragItem()]
    }

    func collectionView(
      _ collectionView: UICollectionView,
      dragSessionIsRestrictedToDraggingApplication session: any UIDragSession
    ) -> Bool { true }

    func collectionView(
      _ collectionView: UICollectionView, dropSessionDidUpdate session: any UIDropSession,
      withDestinationIndexPath destination: IndexPath?
    ) -> UICollectionViewDropProposal {
      guard acceptedDrop(session.items, at: destination) != nil else {
        return UICollectionViewDropProposal(operation: .cancel)
      }
      return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(
      _ collectionView: UICollectionView,
      performDropWith coordinator: any UICollectionViewDropCoordinator
    ) {
      guard let path = coordinator.destinationIndexPath, let group,
        let drag = coordinator.items.first?.dragItem,
        let pair = acceptedDrop(coordinator.items.map(\.dragItem), at: path),
        group.section.moveDroppedTab(pair.source, pair.target)
      else { return }
      coordinator.drop(drag, toItemAt: path)
    }

    func acceptedDrop(_ items: [UIDragItem], at destination: IndexPath?) -> (
      source: String, target: String
    )? {
      guard items.count == 1, let payload = items.first?.localObject as? TabReorderDrag, let group,
        let source = TabReorderDrag.source(in: [payload], scope: group.scope),
        let destination, let target = tabID(at: destination),
        TabsState(tabs: group.section.tabs).overviewMoveIndex(for: source, onto: target) != nil
      else { return nil }
      return (source, target)
    }

    func collectionView(
      _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt paths: [IndexPath],
      point: CGPoint
    ) -> UIContextMenuConfiguration? {
      guard paths.count == 1, let path = paths.first, let id = tabID(at: path) else { return nil }
      return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
        MobileTabMenu.menu(self?.entries(for: id) ?? [])
      }
    }
  }
#endif
