#if os(iOS)
  import CoreTransferable
  import UIKit

  extension MobileRecentSessionCell: UIDragInteractionDelegate, UIDropInteractionDelegate {
    func dragInteraction(
      _ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession
    ) -> [UIDragItem] {
      guard let drag = source?.drag, let payload = drag.payload else { return [] }
      let provider = NSItemProvider()
      if let account = drag.gridAccount {
        provider.register(GridSessionDrag(id: drag.id, account: account))
      } else {
        provider.register(payload)
      }
      return [UIDragItem(itemProvider: provider)]
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, canHandle session: any UIDropSession
    ) -> Bool {
      source != nil && session.canLoadObjects(ofClass: String.self)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession
    ) -> UIDropProposal {
      isHighlighted = source?.drag.joinsNest == true
      return UIDropProposal(operation: .copy)
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, sessionDidExit session: any UIDropSession
    ) {
      isHighlighted = false
    }

    func dropInteraction(
      _ interaction: UIDropInteraction, performDrop session: any UIDropSession
    ) {
      isHighlighted = false
      guard let source else { return }
      let identity = source.identity
      let drag = source.drag
      let zone =
        drag.joinsNest
        ? SidebarRowDropZone.at(session.location(in: self).y, height: bounds.height) : .row
      _ = session.loadObjects(ofClass: String.self) { [weak self] objects in
        guard let source = self?.source, source.identity == identity,
          source.drag.gridAccount == drag.gridAccount, let payload = objects.first,
          let item = SidebarDragItem(payload: payload)
        else { return }
        _ = source.drop(item, zone)
      }
    }
  }
#endif
