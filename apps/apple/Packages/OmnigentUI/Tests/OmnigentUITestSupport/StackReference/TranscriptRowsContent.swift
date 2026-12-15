#if os(macOS)
  import AppKit
  import OmnigentPlatform

  @testable import OmnigentUIComponents

  /// A flipped document with an independent stack layout. Offscreen rows retain their last
  /// height or a content estimate. Only the viewport and a jump's destination build controls.
  final class TranscriptRowsContent: NativeLayoutView {
    private final class Item {
      let row: TranscriptTableRow
      var rect: CGRect = .zero
      var view: NSView?
      var measuredWidth: CGFloat?

      init(_ row: TranscriptTableRow) { self.row = row }

      func discard() {
        view?.removeFromSuperview()
        view = nil
      }
    }
    private var items: [Item] = []
    private var context = NativeViewContext()
    var measured: ((String, CGSize, CGSize) -> Void)?

    override func arrange(in rect: CGRect) {}

    func show(_ rows: TranscriptTableRows, in context: NativeViewContext, reset: Bool) {
      self.context = context
      var previous = Dictionary(
        items.map { ($0.row.id, $0) }, uniquingKeysWith: { first, _ in first })
      for item in items where previous[item.row.id] !== item { item.discard() }
      items = rows.map { row in
        if let item = previous.removeValue(forKey: row.id) {
          if !reset, item.row == row { return item }
          item.discard()
        }
        return Item(row)
      }
      for item in previous.values { item.discard() }
    }

    func highlight(_ id: String?) {
      for item in items {
        (item.view as? TranscriptRowColumn)?.setFlash(item.row.id == id)
      }
    }

    /// Measures from the target outwards so a resize at the end skips all intervening rows.
    func display(_ viewport: CGRect, target: String?, anchor: CGFloat) -> CGFloat {
      for item in items where item.rect.width != viewport.width {
        let estimate = TranscriptRowEstimate(item.row).height(at: viewport.width)
        item.rect.size = CGSize(width: viewport.width, height: estimate)
      }
      positionRows(width: viewport.width)
      let pinned = items.first { $0.row.id == target }
      if let pinned { _ = measure(pinned, at: viewport.width) }
      let top = items.first { $0.rect.maxY > viewport.minY }
      let reading = viewport.minY - (top?.rect.minY ?? 0)
      var visible = viewport
      var changed = true
      while changed {
        positionRows(width: viewport.width)
        let end = max(0, frame.height - viewport.height)
        if target == StackReferenceView.bottomID {
          visible.origin.y = max(0, end - Theme.Spacing.extraLarge)
        } else if target == StackReferenceView.topID {
          visible.origin.y = 0
        } else if let pinned {
          visible.origin.y = pinned.rect.minY + (pinned.rect.height - viewport.height) * anchor
        } else if let top {
          visible.origin.y = top.rect.minY + reading
        }
        visible.origin.y = min(max(0, visible.origin.y), end)
        let range = drawingBounds(visible)
        changed = false
        for item in items where item.rect.intersects(range) {
          if measure(item, at: viewport.width) { changed = true }
        }
      }
      placeVisible(in: drawingBounds(visible))
      return visible.minY
    }

    private func placeVisible(in range: CGRect) {
      for item in items where item.view != nil {
        if item.rect.intersects(range) { item.view?.place(in: item.rect) } else { item.discard() }
      }
    }

    private func drawingBounds(_ viewport: CGRect) -> CGRect {
      if context.accessibilityVoiceOverEnabled || context.accessibilitySwitchControlEnabled {
        return bounds
      }
      return viewport.insetBy(dx: 0, dy: -Theme.Spacing.extraLarge)
    }

    private func positionRows(width: CGFloat) {
      var offset: CGFloat = 0
      for item in items {
        item.rect.origin.y = offset
        offset += item.rect.height
      }
      let size = CGSize(width: width, height: offset + Theme.Spacing.extraLarge)
      if frame.size != size { setFrameSize(size) }
    }

    private func measure(_ item: Item, at width: CGFloat) -> Bool {
      if item.view == nil {
        let child = TranscriptTableRowContent(row: item.row).makeView(in: context, reusing: nil)
        item.view = child.countsRenders("row")
        addSubview(child)
        (child as? NativeLayoutView)?.sizeDidChange = { [weak item, weak self] in
          item?.measuredWidth = nil
          self?.sizeDidChange?()
        }
      }
      guard let view = item.view, item.measuredWidth != width else { return false }
      let old = item.rect.size
      item.rect.size = CGSize(
        width: width, height: max(1, ceil(view.contentSizeThatFits(width: width).height)))
      item.measuredWidth = width
      measured?(item.row.id, old, item.rect.size)
      return old != item.rect.size
    }

    func visible(in viewport: CGRect, scroll: TranscriptScrollState) -> Set<String> {
      var ids = Set<String>()
      for item in items where item.rect.intersects(viewport) {
        ids.insert(item.row.id)
        let rect = viewport.offsetBy(dx: 0, dy: -item.rect.minY)
        if let sample = TranscriptReadingAnchor.sample(
          id: item.row.id, height: item.rect.height, viewport: rect)
        {
          scroll.record(sample)
        }
      }
      return ids
    }
  }
#endif
