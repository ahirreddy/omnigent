import Foundation
import OmnigentCoreFFI
import Testing

@testable import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

/// Sorting, filtering, copying, searching, and preview classification for CSV/TSV tables.
@MainActor
@Suite("Data table preview", .serialized)
struct DataTableTests {
  static let table = DataTablePreview(
    columns: [
      DataTableColumn(id: 0, name: "name", type: .text, ranks: [2, 1, 3, 2]),
      DataTableColumn(id: 1, name: "amount", type: .number, ranks: [2, 0, 1, 3]),
    ],
    rows: [["Lee", "10"], ["Ada", ""], ["Zoe", "2"], ["lee", "25"]],
    totalRows: 4, totalColumns: 2)

  @Test("sorting cycles ascending, descending, and file order with empty cells last")
  func sortCycle() {
    var query = DataTableQuery()
    query.cycleSort(1)
    #expect(query.rows(of: Self.table) == [2, 0, 3, 1])
    query.cycleSort(1)
    #expect(query.rows(of: Self.table) == [3, 0, 2, 1])
    query.cycleSort(1)
    #expect(query.sort == nil && query.rows(of: Self.table) == [0, 1, 2, 3])
    query.cycleSort(1)
    query.cycleSort(0)
    #expect(query.sort == .init(column: 0, ascending: true))
    #expect(query.rows(of: Self.table) == [1, 0, 3, 2])
    query.request(.init(column: 0, ascending: false))
    query.request(.init(column: 0, ascending: true))
    #expect(query.sort == nil)
  }

  @Test("column filters combine case-insensitively and cooperate with sorting")
  func filters() {
    var query = DataTableQuery()
    query.addFilter(0)
    query.addFilter(0)
    #expect(query.filters.count == 1 && !query.isFiltering)
    query.filters[0].text = "  LE "
    #expect(query.rows(of: Self.table) == [0, 3])
    query.addFilter(1)
    query.filters[1].text = "2"
    #expect(query.rows(of: Self.table) == [3])
    query.cycleSort(1)
    query.removeFilter(1)
    #expect(query.rows(of: Self.table) == [0, 3])
  }

  @Test("summary and omission note report truncated rows, columns, and encoding")
  func wording() {
    #expect(Self.table.summary == "4 rows \u{00B7} 2 columns" && Self.table.omissionNote == nil)
    var long = Self.table
    long.totalRows = 5_000
    long.totalColumns = 600
    long.encoding = "windows-1252"
    #expect(long.summary == "5,000 rows \u{00B7} 600 columns \u{00B7} windows-1252")
    #expect(long.omissionNote?.contains("first 4 of 5,000 rows") == true)
    long.truncated = true
    #expect(long.summary.hasPrefix("At least 5,000 rows"))
  }

  @Test("rowText quotes tabs, newlines, and quotes in TSV output")
  func rowText() {
    let table = DataTablePreview(
      columns: [], rows: [["a", "b\tc", "say \"hi\"", "x\ny"]], totalRows: 1, totalColumns: 4)
    #expect(table.rowText(0) == "a\t\"b\tc\"\t\"say \"\"hi\"\"\"\t\"x\ny\"")
    #expect(table.rowText(3).isEmpty && table.cell(0, 9).isEmpty)
  }

  @Test("find matches accents case-insensitively, wraps, and preserves match across re-sorts")
  func find() {
    var find = DataTableFind()
    find.text = "LE"
    find.search(Self.table, rows: [0, 1, 2, 3])
    #expect(find.matches.map(\.row) == [0, 3] && find.status == "1 of 2")
    find.step(forward: true)
    #expect(find.currentMatch == DataTableFind.Match(row: 3, column: 0))
    find.step(forward: true)
    #expect(find.status == "1 of 2")
    find.step(forward: false)
    #expect(find.status == "2 of 2")
    find.search(Self.table, rows: [3, 2, 1, 0])
    #expect(find.currentMatch == DataTableFind.Match(row: 3, column: 0) && find.status == "1 of 2")
    find.text = "zoé"
    find.search(Self.table, rows: [0, 1, 2, 3])
    #expect(find.matches == [DataTableFind.Match(row: 2, column: 0)])
    find.text = "nowhere"
    find.search(Self.table, rows: [0, 1, 2, 3])
    #expect(find.status == "Not found")
    find.close()
    #expect(find.matches.isEmpty && !find.isShown)
  }

  @Test("CSV and TSV extensions classify as data tables")
  func kind() {
    #expect(FilePreviewKind.of(path: "out/results.CSV") == .dataTable)
    #expect(FilePreviewKind.of(path: "a.tsv") == .dataTable)
    #expect(FilePreviewKind.of(path: ".csv") == nil)
    #expect(FilePreviewKind.of(path: "a.csv.md") == .markdown)
  }

  #if os(macOS)
    @Test("filtering, sorting, and removing a filter updates the table grid")
    func filterControls() throws {
      let screen = OffscreenWindow(
        DataTableView(table: Self.table).makeView(), width: 760, height: 420)
      defer { screen.close() }
      let filter = try #require(
        screen.allViews.compactMap { $0 as? WorkspaceMenuButton }.first {
          $0.accessibilityIdentifier() == "workspace.table.add-filter"
        })
      filter.commands().first?.perform()
      screen.settle()
      try screen.type("lee")
      screen.settle()
      let table = try #require(screen.allViews.compactMap { $0 as? DataGridTable }.first)
      #expect(table.numberOfRows == 2)
      let heading = try #require(table.tableColumns.last)
      table.delegate?.tableView?(table, didClick: heading)
      #expect(try screen.shows("2 matching"))
      let remove = try #require(
        screen.allViews.compactMap { $0 as? WorkspaceButton }.first {
          $0.accessibilityLabel() == "Remove the filter on name"
        })
      remove.performClick(nil)
      screen.settle()
      #expect(table.numberOfRows == 4)
    }

    @Test("workbook sheet selector switches between tables and empty-sheet Download")
    func nativeSheets() throws {
      let sheets = [
        SpreadsheetSheet(id: 0, name: "People", table: Self.table),
        SpreadsheetSheet(id: 1, name: "Empty", table: nil),
      ]
      var saved = false
      let screen = OffscreenWindow(
        SpreadsheetView(preview: .sheets(sheets)) { saved = true }.makeView(),
        width: 760, height: 420)
      defer { screen.close() }
      let selector = try #require(screen.allViews.compactMap { $0 as? WorkspaceSegments }.first)
      selector.choose?(1)
      screen.settle()
      #expect(try screen.shows("Empty Sheet"))
      let download = try #require(
        screen.allViews.compactMap { $0 as? WorkspaceButton }.first {
          $0.accessibilityIdentifier() == "workspace.spreadsheet.download"
        })
      download.performClick(nil)
      #expect(saved)
      selector.choose?(0)
      screen.settle()
      #expect(try screen.shows("Zoe"))
    }
  #endif
}
