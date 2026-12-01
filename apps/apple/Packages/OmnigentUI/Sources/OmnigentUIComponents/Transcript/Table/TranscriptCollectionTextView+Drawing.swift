#if os(iOS)
  import UIKit

  extension TranscriptCollectionTextView {
    // MARK: Drawings at a new width

    /// `document`'s drawing `width` wide: the one kept or shown, else, for the run this view
    /// shows at another width (`standsIn`), its drawing there while the new one is drawn off
    /// the main thread, else one drawn now.
    func drawing(
      of document: MessageTextDocument, width: CGFloat, rowID: String, standsIn: Bool
    ) -> MessageTextRaster? {
      if let kept = style.keptRaster(for: document, width: width) {
        awaitedWidth = nil
        return kept
      }
      if document === self.document, let own = standInDrawing() {
        if abs(own.width - width) < 0.5 {
          awaitedWidth = nil
          return own
        }
        if standsIn,
          style.redraw(
            document, width: width, at: redrawPosition?(rowID) ?? 0,
            landed: { [weak self, serial = document.serial] raster in
              self?.redrawLanded(raster, serial: serial)
            })
        {
          awaitedWidth = width
          return own
        }
      }
      awaitedWidth = nil
      return style.raster(for: document, width: width)
    }

    /// The drawing the run view shows, or showed before it let its bitmap go, if the rasters'
    /// cache still has it.
    private func standInDrawing() -> MessageTextRaster? {
      guard let runView, let document else { return nil }
      guard runView.isReleased else { return runView.raster }
      let key = MessageTextRasterKey(
        document: document.serial, width: runView.raster.width, scale: runView.raster.scale)
      return MessageTextRasters.shared.raster(for: key)
    }

    /// The run's drawing at the width it waited for landed: it takes the old one's place, and
    /// the row's height follows it.
    private func redrawLanded(_ raster: MessageTextRaster, serial: UInt64) {
      guard let awaitedWidth, abs(raster.width - awaitedWidth) < 0.5, let document,
        document.serial == serial, let message, let shown
      else { return }
      self.awaitedWidth = nil
      guard raster.size.height * raster.scale <= TranscriptCollectionTextStyle.tallestDrawing
      else {
        style.keepHosted(shown.id, version: shown.version)
        releaseContent()
        cannotDraw?(shown.id)
        return
      }
      let previous = frames?.height ?? 0
      adopt(document, raster: raster)
      layOut(message, document: document, raster: raster, width: shown.width)
      if window == nil { runView?.releaseBitmap() }
      if abs(previous - (frames?.height ?? 0)) >= 0.5 { drawingLanded?(self) }
    }
  }
#endif
