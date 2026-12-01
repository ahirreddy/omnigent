#if os(macOS)
  import AppKit

  extension MacSidebarListView {
    func updateRows(from old: [MacSidebarTable.RowID], to new: [MacSidebarTable.RowID]) {
      guard !old.isEmpty else {
        reloadData()
        return
      }
      let changes = MacTableRowChanges(from: old, to: new)
      let anchor = scrollAnchor(in: old, changes: changes)
      guard let anchor, let index = new.firstIndex(of: anchor.id),
        let scrollView = enclosingScrollView
      else {
        changes.apply(to: self)
        return
      }
      let clip = scrollView.contentView
      func targetBounds() -> NSRect {
        var target = clip.bounds
        target.origin.y = rect(ofRow: index).minY + anchor.offset
        return target
      }
      // AppKit prepares cells at the clip's current offset when it finishes the batch.
      changes.apply(to: self) { clip.scroll(to: targetBounds().origin) }
      let origin = clip.constrainBoundsRect(targetBounds()).origin
      if origin != clip.bounds.origin {
        clip.scroll(to: origin)
      }
      scrollView.reflectScrolledClipView(clip)
    }

    private struct Anchor {
      let id: MacSidebarTable.RowID
      let offset: CGFloat
    }

    private func scrollAnchor(in old: [MacSidebarTable.RowID], changes: MacTableRowChanges)
      -> Anchor?
    {
      let visible = visibleRect
      guard visible.minY > bounds.minY, visible.height > 0 else { return nil }
      let shown = rows(in: visible)
      let first = shown.location
      guard old.indices.contains(first), shown.length > 0,
        (changes.removed.first ?? .max) <= first || (changes.inserted.first ?? .max) <= first
      else { return nil }
      let end = min(old.count, NSMaxRange(shown))
      if let kept = (first..<end).first(where: { !changes.removed.contains($0) }) {
        return Anchor(id: old[kept], offset: visible.minY - rect(ofRow: kept).minY)
      }
      // The entire viewport folded away. Put its surviving family or section head at the top.
      guard let range = changes.removed.rangeView.first(where: { $0.contains(first) }) else {
        return nil
      }
      let neighbor = range.lowerBound > 0 ? range.lowerBound - 1 : range.upperBound
      return old.indices.contains(neighbor) ? Anchor(id: old[neighbor], offset: 0) : nil
    }
  }
#endif
