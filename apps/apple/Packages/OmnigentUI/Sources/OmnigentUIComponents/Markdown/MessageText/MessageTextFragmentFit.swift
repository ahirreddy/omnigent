#if os(macOS)
  import AppKit

  /// The measurements and drawing geometry through a closed paragraph of a streaming run.
  struct MessageTextFragmentFit {
    struct Geometry {
      var collector: MessageTextLayerCollector
      var height: CGFloat = 0
      var usedWidth: CGFloat = 0

      mutating func add(_ fragment: NSTextLayoutFragment) {
        let frame = fragment.layoutFragmentFrame
        height = max(height, frame.maxY)
        for line in fragment.textLineFragments {
          usedWidth = max(usedWidth, frame.minX + line.typographicBounds.maxX)
        }
        collector.add(fragment)
      }
    }

    // Settled text views keep no collector. A stream owns one up to its last closed paragraph.
    private final class ClosedParagraphs {
      let end: Int
      let geometry: Geometry

      init(end: Int, geometry: Geometry) {
        self.end = end
        self.geometry = geometry
      }
    }

    private var closed: ClosedParagraphs?
    private(set) var measuredFrom = 0

    mutating func keep(through unchanged: Int) {
      if let closed, closed.end > unchanged { self.closed = nil }
    }

    mutating func measure(_ manager: NSTextLayoutManager, width: CGFloat, closedThrough end: Int)
      -> Geometry
    {
      let start = manager.documentRange.location
      var from = start
      var geometry = Geometry(collector: MessageTextLayerCollector(width: width))
      measuredFrom = 0
      if let closed, closed.geometry.collector.width == width, closed.end <= end,
        let location = manager.textContentManager?.location(start, offsetBy: closed.end)
      {
        from = location
        measuredFrom = closed.end
        geometry = closed.geometry
      } else {
        closed = nil
      }
      var boundary =
        end > measuredFrom ? manager.textContentManager?.location(start, offsetBy: end) : nil
      _ = manager.enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { fragment in
        geometry.add(fragment)
        if let edge = boundary, fragment.rangeInElement.endLocation.compare(edge) == .orderedSame {
          closed = ClosedParagraphs(end: end, geometry: geometry)
          boundary = nil
        }
        return true
      }
      return geometry
    }
  }
#endif
