#if os(macOS)
  import AppKit

  extension NSTableView {
    func visibleSettingsRow<ID: Hashable>(
      from before: [ID], to after: [ID], include: (ID) -> Bool = { _ in true }
    ) -> (Int, CGFloat)? {
      let viewport = visibleRect
      guard viewport.minY > 0 else { return nil }
      let range = rows(in: viewport)
      guard range.length > 0, range.location < before.count else { return nil }
      for index in range.location..<min(NSMaxRange(range), before.count) {
        if include(before[index]), let row = after.firstIndex(of: before[index]) {
          return (row, viewport.minY - rect(ofRow: index).minY)
        }
      }
      return nil
    }

    func refreshSettingsRowHeights() {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        context.allowsImplicitAnimation = false
        noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<numberOfRows))
      }
      resolveSettingsRowPositions()
    }

    // AppKit estimates unvisited variable-height rows until their geometry is queried.
    func resolveSettingsRowPositions() {
      for row in 0..<numberOfRows { _ = rect(ofRow: row) }
    }
  }
#endif
