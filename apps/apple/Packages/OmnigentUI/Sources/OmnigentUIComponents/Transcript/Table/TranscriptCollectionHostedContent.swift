#if os(iOS)
  import OmnigentPlatform
  import UIKit

  /// A retained UIKit disclosure body. Late changes belong to the current row only.
  @MainActor
  final class TranscriptCollectionHostedContent {
    private var view: TranscriptPieceSlot?
    private(set) var height: CGFloat = 0

    func show(
      _ content: some TranscriptTablePieceContent, in parent: UIView, resized: @escaping () -> Void
    ) {
      let slot = view ?? TranscriptPieceSlot(frame: .zero)
      if view == nil {
        view = slot
        parent.addSubview(slot)
      }
      slot.show(content)
      height = slot.size().height
      slot.sizeChanged = { [weak self, weak slot] in
        guard let self, let slot, slot === self.view else { return }
        let next = slot.size().height
        guard next != self.height else { return }
        self.height = next
        resized()
      }
    }

    func place(at origin: CGPoint, width: CGFloat) {
      view?.place(in: CGRect(origin: origin, size: CGSize(width: width, height: height)))
    }

    func close() {
      view?.sizeChanged = nil
      view?.removeFromSuperview()
      view = nil
      height = 0
    }
  }
#endif
