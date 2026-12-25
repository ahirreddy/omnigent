import AppKit

// Guards private NSTableView drag and context-menu highlight selectors against stale row indexes.
enum TableRowGuard {
  private static var isInstalled = false
  nonisolated static let flockedSelector = NSSelectorFromString(
    "_performFlockedDragOfIndexes:hitRow:event:")
  nonisolated static let classicSelector = NSSelectorFromString(
    "_performClassicDragOfIndexes:hitRow:event:")
  nonisolated static let menuHighlightSelector = NSSelectorFromString(
    "_regularContextMenuHighlightPathForRow:")

  @MainActor @discardableResult
  static func install() -> Bool {
    AppKitSwizzle.exchange(
      NSTableView.self,
      [
        (flockedSelector, #selector(NSTableView.tableRowGuardFlocked(_:hitRow:event:))),
        (classicSelector, #selector(NSTableView.tableRowGuardClassic(_:hitRow:event:))),
        (menuHighlightSelector, #selector(NSTableView.tableRowGuardMenuHighlight(forRow:))),
      ],
      installed: &isInstalled)
  }
  nonisolated static func rowsStillListed(_ rows: IndexSet, hitRow: Int, count: Int) -> IndexSet? {
    (0..<count).contains(hitRow) ? rows.filteredIndexSet { (0..<count).contains($0) } : nil
  }
}

extension NSTableView {
  nonisolated private var tableRowGuardRowCount: Int { value(forKey: "numberOfRows") as? Int ?? 0 }
  @objc nonisolated fileprivate func tableRowGuardFlocked(
    _ rows: IndexSet, hitRow: Int, event: NSEvent?
  ) -> Bool {
    guard
      let listed = TableRowGuard.rowsStillListed(rows, hitRow: hitRow, count: tableRowGuardRowCount)
    else { return false }
    return tableRowGuardFlocked(listed, hitRow: hitRow, event: event)
  }
  @objc nonisolated fileprivate func tableRowGuardClassic(
    _ rows: IndexSet, hitRow: Int, event: NSEvent?
  ) -> Bool {
    guard
      let listed = TableRowGuard.rowsStillListed(rows, hitRow: hitRow, count: tableRowGuardRowCount)
    else { return false }
    return tableRowGuardClassic(listed, hitRow: hitRow, event: event)
  }
  @objc nonisolated fileprivate func tableRowGuardMenuHighlight(forRow row: Int) -> NSBezierPath? {
    (0..<tableRowGuardRowCount).contains(row) ? tableRowGuardMenuHighlight(forRow: row) : nil
  }
}
