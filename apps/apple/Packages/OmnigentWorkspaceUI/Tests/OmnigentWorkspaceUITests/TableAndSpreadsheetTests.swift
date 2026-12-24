import Compression
import Foundation
import Testing

@testable import OmnigentWorkspaceUI

#if os(macOS)
  import AppKit
  import OmnigentPlatform
  import OmnigentViewTesting
  import OmnigentViewTextReading
#endif

nonisolated enum SpreadsheetFixtures {
  static let mainNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  static let dir = (0..<7)
    .reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
    .appending(path: "web/src/shell/__fixtures__")
  static func bytes(_ name: String) throws -> [UInt8] {
    [UInt8](try Data(contentsOf: dir.appending(path: name)))
  }
  static func table(_ rec: SpreadsheetRecords) -> DataTablePreview? {
    guard let hdr = rec.records.first else { return nil }
    let rows = Array(rec.records.dropFirst())
    let wid = min(500, rows.map(\.count).reduce(hdr.count, max))
    let cols = (0..<wid).map { idx in
      let raw = idx < hdr.count ? hdr[idx] : ""
      let name = raw.trimmingCharacters(in: .whitespaces).isEmpty ? "column \(idx + 1)" : raw
      return DataTableColumn(id: idx, name: name, type: .text, ranks: [])
    }
    let pad = rows.map {
      Array($0.prefix(wid)) + [String](repeating: "", count: max(0, wid - $0.count))
    }
    return DataTablePreview(
      columns: cols, rows: pad, totalRows: rec.totalRows, totalColumns: max(rec.totalColumns, wid),
      format: rec.description, textCut: rec.textCut)
  }
  static func workbook(
    _ name: String, maxBytes: Int = WorkbookArchive.maxWorkbookBytes,
    budget: WorkbookTableBudget = WorkbookTableBudget()
  ) throws -> [SpreadsheetSheet] {
    try WorkbookReader.read(try bytes(name), maxBytes: maxBytes, tableBudget: budget) { table($0) }
  }
  static func syntheticBook(sheet: [UInt8], styles: String? = nil) -> [UInt8] {
    let little = { (val: Int, len: Int) in
      (0..<len).map { UInt8(truncatingIfNeeded: val >> (8 * $0)) }
    }
    let zeros = { [UInt8](repeating: 0, count: $0) }
    let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    let wbXml =
      "<workbook xmlns=\"\(mainNS)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"S1\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
    let relXml =
      "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"
    var parts = [
      ("xl/workbook.xml", Array(wbXml.utf8)), ("xl/_rels/workbook.xml.rels", Array(relXml.utf8)),
      ("xl/worksheets/sheet1.xml", sheet),
    ]
    if let styles { parts.append(("xl/styles.xml", Array(styles.utf8))) }
    var locals: [UInt8] = []
    var cdir: [UInt8] = []
    for (partName, data) in parts {
      let name = Array(partName.utf8)
      let sizes = little(data.count, 4) + little(data.count, 4) + little(name.count, 2)
      cdir +=
        little(0x0201_4B50, 4) + zeros(16) + sizes + zeros(12) + little(locals.count, 4) + name
      locals += little(0x0403_4B50, 4) + zeros(14) + sizes + zeros(2) + name + data
    }
    let cnt = little(parts.count, 2)
    let end =
      little(0x0605_4B50, 4) + zeros(4) + cnt + cnt + little(cdir.count, 4)
      + little(locals.count, 4) + zeros(2)
    return locals + cdir + end
  }
}

@MainActor
@Suite("Data tables and spreadsheets", .serialized)
struct TableAndSpreadsheetTests {
  private typealias Fix = SpreadsheetFixtures
  private static let sample = DataTablePreview(
    columns: [
      DataTableColumn(id: 0, name: "name", type: .text, ranks: [2, 1, 3, 2]),
      DataTableColumn(id: 1, name: "amount", type: .number, ranks: [2, 0, 1, 3]),
    ],
    rows: [["Lee", "10"], ["Ada", ""], ["Zoe", "2"], ["lee", "25"]], totalRows: 4, totalColumns: 2)
  private static func parquet(_ name: String, max: Int = ParquetReader.maxValues) throws
    -> DataTablePreview
  {
    try #require(try ParquetReader.read(try Fix.bytes(name), maxValues: max).flatMap(Fix.table))
  }

  @Test func dataTableQueryWordingFindAndMacViews() throws {
    let tbl = Self.sample
    let all = [0, 1, 2, 3]
    var qry = DataTableQuery()
    for (col, exp) in [(1, [2, 0, 3, 1]), (1, [3, 0, 2, 1]), (1, all), (0, [1, 0, 3, 2])] {
      qry.cycleSort(col)
      #expect(qry.rows(of: tbl) == exp)
    }
    qry.request(.init(column: 0, ascending: false))
    qry.request(.init(column: 0, ascending: true))
    #expect(qry.sort == nil)
    qry.addFilter(0)
    qry.addFilter(0)
    qry.filters[0].text = "  LE "
    #expect(qry.filters.count == 1 && qry.rows(of: tbl) == [0, 3])
    qry.addFilter(1)
    qry.filters[1].text = "2"
    #expect(qry.rows(of: tbl) == [3])
    qry.cycleSort(1)
    qry.removeFilter(1)
    #expect(qry.rows(of: tbl) == [0, 3])
    var long = tbl
    (long.totalRows, long.totalColumns, long.encoding) = (5_000, 600, "windows-1252")
    let quoted = DataTablePreview(
      columns: [], rows: [["a", "b\tc", "say \"hi\"", "x\ny"]], totalRows: 1, totalColumns: 4)
    #expect(tbl.summary == "4 rows \u{00B7} 2 columns" && tbl.omissionNote == nil)
    #expect(long.summary == "5,000 rows \u{00B7} 600 columns \u{00B7} windows-1252")
    #expect(long.omissionNote?.contains("first 4 of 5,000 rows") == true)
    #expect(quoted.rowText(0) == "a\t\"b\tc\"\t\"say \"\"hi\"\"\"\t\"x\ny\"")
    #expect(quoted.rowText(3).isEmpty && quoted.cell(0, 9).isEmpty)
    long.truncated = true
    #expect(long.summary.hasPrefix("At least 5,000 rows"))
    var find = DataTableFind()
    find.text = "LE"
    find.search(tbl, rows: all)
    #expect(find.matches.map(\.row) == [0, 3] && find.status == "1 of 2")
    find.step(forward: true)
    #expect(find.currentMatch == .init(row: 3, column: 0))
    find.step(forward: true)
    find.step(forward: false)
    #expect(find.status == "2 of 2")
    find.search(tbl, rows: [3, 2, 1, 0])
    #expect(find.currentMatch == .init(row: 3, column: 0) && find.status == "1 of 2")
    find.text = "zoé"
    find.search(tbl, rows: all)
    #expect(find.matches == [.init(row: 2, column: 0)])
    find.text = "nowhere"
    find.search(tbl, rows: all)
    #expect(find.status == "Not found")
    find.close()
    #expect(find.matches.isEmpty && !find.isShown)
    #if os(macOS)
      let win = OffscreenWindow(DataTableView(table: tbl).makeView(), width: 760, height: 420)
      defer { win.close() }
      let addBtn = win.allViews.compactMap { $0 as? WorkspaceMenuButton }.first {
        $0.accessibilityIdentifier() == "workspace.table.add-filter"
      }
      try #require(addBtn).commands().first?.perform()
      win.settle()
      try win.type("lee")
      win.settle()
      let grid = try #require(win.allViews.compactMap { $0 as? DataGridTable }.first)
      #expect(grid.numberOfRows == 2)
      grid.delegate?.tableView?(grid, didClick: try #require(grid.tableColumns.last))
      #expect(try win.shows("2 matching"))
      let remBtn = win.allViews.compactMap { $0 as? WorkspaceButton }.first {
        $0.accessibilityLabel() == "Remove the filter on name"
      }
      try #require(remBtn).performClick(nil)
      win.settle()
      #expect(grid.numberOfRows == 4)
      var saved = false
      let sheets = [
        SpreadsheetSheet(id: 0, name: "People", table: tbl),
        .init(id: 1, name: "Empty", table: nil),
      ]
      let bookView = SpreadsheetView(preview: .sheets(sheets)) { saved = true }.makeView()
      let bookWin = OffscreenWindow(bookView, width: 760, height: 420)
      defer { bookWin.close() }
      let seg = try #require(bookWin.allViews.compactMap { $0 as? WorkspaceSegments }.first)
      seg.choose?(1)
      bookWin.settle()
      #expect(try bookWin.shows("Empty Sheet"))
      try bookWin.button(id: "workspace.spreadsheet.download").performClick(nil)
      seg.choose?(0)
      bookWin.settle()
      let zoeShown = try bookWin.shows("Zoe")
      #expect(saved && zoeShown)
    #endif
  }

  @Test func parquetFixturesLimitsErrorsAndCells() throws {
    let cols = ["region", "units", "revenue", "closed", "seen_at", "won", "tags"]
    let salesRows = [
      ["West", "10", "1234.5", "2026-03-01", "2026-03-01T12:00:00Z", "true", "[\"a\",\"b\"]"],
      ["East", "2", "99.95", "2026-01-15", "", "false", "[]"],
      ["North", "", "0.5", "", "2026-02-01T08:05:00Z", "true", ""],
    ]
    for name in ["sales.snappy", "sales.zstd", "sales.brotli", "sales.lz4"] {
      let tbl = try Self.parquet(name + ".parquet")
      #expect(tbl.columns.map(\.name) == cols && tbl.rows == salesRows)
      #expect(tbl.summary == "3 rows \u{00B7} 7 columns \u{00B7} Parquet")
    }
    let hadoop = try Self.parquet("hadoop-lz4.parquet")
    let legacy = try Self.parquet("legacy-levels.parquet")
    let binary = try Self.parquet("binary.parquet")
    let rows = try Self.parquet("rows2500.parquet")
    let wide = try Self.parquet("wide520.parquet")
    let rep = try Self.parquet("repeated-list.parquet")
    let cell = try #require(rep.rows.first?.first)
    let mixed = try Self.parquet("list-and-id.parquet", max: 1_000_000)
    let skip = ParquetText.skippedNested
    let legExp = ["", "[]", "[10,null,20]", "[30]", "[null]", "[]", "[40,50]", "", "[60]"]
    #expect(hadoop.columns.map(\.name) == ["c0", "c1", "v11"] && hadoop.rows.count == 4)
    #expect(hadoop.rows[0] == ["1593604800", "(3 bytes)", "42"])
    #expect(legacy.rows.map(\.first) == legExp && binary.columns.map(\.name) == ["blob", "name"])
    #expect(binary.rows == [["(3 bytes)", "café"]] && rows.rows.count == 1_000)
    #expect(rows.rows.last == ["999", "row 999"] && rows.totalRows == 2_500)
    #expect(wide.columns.count == 500 && wide.columns.last?.name == "c499")
    #expect(wide.totalColumns == 520 && wide.rows.first?.last == "499")
    #expect(rep.rows.count == 1 && rep.totalRows == 1_000 && cell.hasSuffix("\u{2026}"))
    #expect(cell.utf16.count <= DataTablePreview.maxChars + 1 && mixed.rows.count == 1_000)
    #expect(
      mixed.columns.map(\.name) == ["id", "l"]
        && Array(mixed.rows.prefix(2)) == [["0", skip], ["1", skip]])
    #expect(throws: SpreadsheetFailure.self) {
      try ParquetReader.read(try Fix.bytes("flat-one-group.parquet"), maxValues: 50_000)
    }
    var cur = ParquetCursor([0x05, 0x39, 0x77, 0xAA][...])
    let levels = try ParquetEncodings.bitPackedLevels(&cur, maximum: 7, count: 8)
    #expect(levels == Array(0...7) && Array(cur.rest) == [0xAA])
    var short = ParquetCursor([0x05, 0x39][...])
    var bad = ParquetCursor([0xC0][...])
    #expect(throws: ParquetMalformed.self) {
      try ParquetEncodings.bitPackedLevels(&short, maximum: 7, count: 6)
    }
    #expect(throws: ParquetMalformed.self) {
      try ParquetEncodings.bitPackedLevels(&bad, maximum: 2, count: 1)
    }
    #expect(throws: DecompressionFailure.self) {
      try Decompression.zstandard([0x28, 0xB5, 0x2F, 0xFD][...], size: 64)
    }
    func readParq(_ data: Data) -> SpreadsheetPreview {
      SpreadsheetReader.read(data, format: .parquet, truncated: false, makeTable: Fix.table)
    }
    let lzoMsg =
      "This file is compressed with LZO, which the preview can't read yet. Download it to open it."
    #expect(readParq(Data(try Fix.bytes("counts-raw.lzo.parquet"))) == .unreadable(lzoMsg))
    let badParq = readParq(Data("not parquet".utf8))
    #expect(badParq == .unreadable("This file isn't a readable Parquet file."))
    let rawText = Array("hello world".utf8)
    let lz4: [UInt8] = [0xB0] + rawText
    let rawHadoop = try Decompression.hadoopLZ4(lz4[...], size: 11)
    #expect(rawHadoop == rawText && ParquetReader.readableCodecs.isSuperset(of: [4, 5, 7]))
    for badSize in [12, 10] {
      #expect(throws: DecompressionFailure.self) {
        try Decompression.decode(lz4[...], size: badSize, format: .lz4)
      }
    }
    let mar = SpreadsheetText.days(year: 2026, month: 3, day: 1) * SpreadsheetText.dayMillis
    let nested = ParquetValue.object([
      .init(name: "a", value: .list([.number(1), .null, .text("x")])),
      .init(name: "b", value: .object([.init(name: "c", value: .bool(true))])),
      .init(name: "skipped", value: .missing),
    ])
    let cellCases: [(ParquetValue, Bool, String)] = [
      (.date(millis: nil), false, "(out-of-range date)"), (.date(mar), true, "2026-03-01"),
      (.date(mar + 45_000_000), false, "2026-03-01T12:30:00Z"), (.bigInt(12), false, "12"),
      (.object([.init(name: "a", value: .bigInt(1))]), false, "{\"a\":\"1\"}"),
      (nested, false, "{\"a\":[1,null,\"x\"],\"b\":{\"c\":true}}"),
      (.list([.date(mar), .bytes(3)]), false, "[\"2026-03-01T00:00:00.000Z\",\"(3 bytes)\"]"),
    ]
    for (val, isDate, exp) in cellCases { #expect(ParquetText.cell(val, isDate: isDate) == exp) }
    let listVal = ParquetValue.list([.text("abc"), .text("abc"), .text("abc")])
    #expect(ParquetText.cell(listVal, isDate: false, limit: 8) == "[\"abc\",\"\u{2026}")
  }

  @Test func workbookFixturesEncodingsAndLimits() throws {
    let sheets = try Fix.workbook("sales.xlsx")
    let sales = try #require(sheets[0].table)
    let expCols = ["region", "units", "revenue", "closed", "won", "column 6"]
    let expRows = [
      ["West", "10", "1234.5", "2026-03-01", "TRUE", "=B2*2"],
      ["East", "2", "99.95", "2026-01-15 09:30:00", "FALSE", ""],
      ["North", "", "0.5", "", "TRUE", ""],
    ]
    #expect(sheets.map(\.name) == ["Sales", "Notes", "Empty"] && sheets[2].table == nil)
    #expect(sales.columns.map(\.name) == expCols && sales.rows == expRows)
    #expect(sales.summary == "3 rows \u{00B7} 6 columns \u{00B7} Excel workbook")
    #expect(sheets[1].table?.rows == [["café, crème"], ["line one\nline two"]])
    let readBook = { try WorkbookReader.read($0) { Fix.table($0) } }
    let sheetXml: (String) -> String = {
      "<worksheet xmlns=\"\(Fix.mainNS)\"><sheetData>\($0)</sheetData></worksheet>"
    }
    let styleXml =
      "<styleSheet xmlns=\"\(Fix.mainNS)\"><cellXfs count=\"1\"><xf numFmtId=\"14\"/></cellXfs></styleSheet>"
    let sBody =
      "<row><c t=\"inlineStr\"><is><t>date</t></is></c></row><row><c><v>45658</v></c></row><row><c s=\"0\"><v>45658</v></c></row>"
    let styled = try readBook(
      Fix.syntheticBook(sheet: Array(sheetXml(sBody).utf8), styles: styleXml))
    #expect(styled.first?.table?.rows == [["2025-01-01"], ["2025-01-01"]])
    let eBody =
      "<row><c t=\"inlineStr\"><is><t>item</t></is></c></row><row><c t=\"inlineStr\"><is><t>café, crème</t></is></c></row>"
    let encXml = "<?xml version=\"1.0\" encoding=\"UTF-16\"?>" + sheetXml(eBody)
    for enc in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf8] {
      let data = try #require(encXml.data(using: enc))
      let res = try readBook(Fix.syntheticBook(sheet: [UInt8](data)))
      #expect(res.first?.message == nil && res.first?.table?.rows == [["café, crème"]])
    }
    let timeCols = ["time", "date", "short time", "total", "elapsed", "minutes"]
    let r1900 = [["00:00:00", "1899-12-31", "12:00:00", "3", "36:00:00", "2160:00"]]
    let r1904 = [["00:00:00", "1904-01-01", "12:00:00", "3", "36:00:00", "2160:00"]]
    let singles: [(String, String?, [String], [[String]])] = [
      ("prefixed.xlsx", "Report", ["item", "count"], [["pens", "12"]]),
      ("formula-results.xlsx", nil, [], [["row", "", "=B2*2"]]),
      ("times1900.xlsx", nil, timeCols, r1900), ("times1904.xlsx", nil, timeCols, r1904),
    ]
    for (file, name, cols, rows) in singles {
      let sheet = try #require(try Fix.workbook(file).first)
      #expect(sheet.message == nil && sheet.table?.rows == rows)
      if let name { #expect(sheet.name == name) }
      if !cols.isEmpty { #expect(sheet.table?.columns.map(\.name) == cols) }
    }
    for file in ["renamed-strings.xlsx", "renamed-styles.xlsx", "parent-relative-sheet.xlsx"] {
      let sheet = try #require(try Fix.workbook(file).first)
      #expect(sheet.name == "Orders" && sheet.table?.columns.map(\.name) == ["item", "when"])
      #expect(sheet.message == nil && sheet.table?.rows == [["pens", "2026-03-01"]])
    }
    let wide = try #require(try Fix.workbook("wide520.xlsx").first?.table)
    let shared = try #require(try Fix.workbook("shared-repeated.xlsx").first?.table)
    let under = try Fix.workbook("understated.xlsx")
    let tight = try Fix.workbook("budget.xlsx", maxBytes: 20_500)
    let sparse = try Fix.workbook("sparse-sheets.xlsx", budget: .init(cells: 250, chars: 1_000_000))
    let reloc = try Fix.workbook("relocated-workbook.xlsx")
    let stored = try Fix.workbook("ascii-stored.xlsx")
    func readXlsx(_ data: Data, _ cut: Bool = false) -> SpreadsheetPreview {
      SpreadsheetReader.read(data, format: .xlsx, truncated: cut, makeTable: Fix.table)
    }
    guard case .unreadable(let badZip) = readXlsx(Data("not a zip".utf8)) else {
      Issue.record("expected unreadable non-zip")
      return
    }
    #expect(wide.columns.count == 500 && wide.totalColumns == 520 && wide.totalRows == 2)
    #expect(shared.rows.count == 62 && shared.totalRows == 1_000)
    #expect(under.allSatisfy { $0.table == nil && $0.message == WorkbookReader.tooLargeSheet })
    #expect(tight.map(\.table?.rows) == [[["pens"]], nil, [["pens"]]])
    #expect(tight.map(\.message) == [nil, WorkbookReader.tooLargeSheet, nil])
    let spRows = sparse.map(\.table?.rows.count)
    #expect(spRows == [9, 9, nil, nil] && sparse[0].table?.columns.count == 10)
    let limit = WorkbookReader.pastWorkbookLimit
    #expect(sparse.map(\.message) == [nil, nil, limit, limit])
    #expect(reloc.map(\.name) == ["Orders", "Linked"] && reloc[1].table == nil)
    #expect(stored.contains { $0.table != nil })
    #expect(badZip.hasPrefix("This file isn't a readable Excel workbook."))
    let dmg = readXlsx(Data(try Fix.bytes("damaged.xlsx")))
    #expect(dmg == .unreadable("This Excel workbook is damaged."))
    let cutMsg =
      "This file is larger than the preview limit, so it can't be read here. Download it to open it."
    #expect(readXlsx(Data(), true) == .unreadable(cutMsg))
  }

  @Test func spreadsheetValuesPathsAndCodecs() throws {
    let serials: [(Double, Bool, String)] = [
      (45_658.0, false, "2025-01-01"), (45_658.5, false, "2025-01-01 12:00:00"),
      (0.25, false, "06:00:00"), (1, false, "1900-01-01"), (60, false, "1900-02-29"),
      (59.999999, false, "1900-02-29 00:00:00"), (61, false, "1900-03-01"), (0, true, "1904-01-01"),
      (0.5, true, "1904-01-01 12:00:00"), (2_958_465, false, "9999-12-31"),
      (2_958_465, true, "2958465"), (-1, false, "-1"),
      (2_958_465.99999999, false, "2958465.99999999"),
    ]
    for (val, is1904, exp) in serials {
      #expect(ExcelValues.serialText(val, date1904: is1904) == exp)
    }
    let hrs = ExcelElapsedFormat(unit: .hours, showsSeconds: true)
    let hrsMin = ExcelElapsedFormat(unit: .hours, showsSeconds: false)
    let minSec = ExcelElapsedFormat(unit: .minutes, showsSeconds: true)
    let sec = ExcelElapsedFormat(unit: .seconds, showsSeconds: true)
    let times = ["hh:mm", "h:mm AM/PM", "[h]:mm:ss", "e h:mm", "yyyy-mm-dd hh:mm"]
    let dates = ["yyyy-mm-dd", "[$-409]mmm d, yyyy", "[h]:mm", "0.00%", "\"m\"0", "General"]
    let elapsed = ["[h]:mm:ss", "[h]:mm", "[mm]:ss", "[ss]", "h:mm", "\"[h]\" mm"]
    #expect(times.map(ExcelValues.isTimeFormat) == [true, true, false, false, false])
    #expect(dates.map(ExcelValues.isDateFormat) == [true, true, true, false, false, false])
    #expect(elapsed.map(ExcelValues.elapsedFormat) == [hrs, hrsMin, minSec, sec, nil, nil])
    for (val, fmt, exp) in [
      (1.5, hrs, "36:00:00"), (1.5, hrsMin, "36:00"), (1.5, minSec, "2160:00"),
      (1.5, sec, "129600"), (-0.5, hrs, "-12:00:00"),
    ] { #expect(ExcelValues.elapsedText(val, format: fmt) == exp) }
    for (val, exp) in [
      (1.0, "1"), (-0.0, "0"), (1234.5, "1234.5"), (1e21, "1e+21"), (1e-7, "1e-7"),
      (0.000_001, "0.000001"),
    ] { #expect(SpreadsheetText.number(val) == exp) }
    #expect(SpreadsheetText.excelNumber("0.30000000000000004") == "0.3")
    #expect(SpreadsheetText.excelNumber("12abc") == "12abc")
    for (part, target, exp) in [
      ("xl/workbook.xml", "worksheets/sheet1.xml", "xl/worksheets/sheet1.xml"),
      ("xl/workbook.xml", "../xl/worksheets/./sheet1.xml", "xl/worksheets/sheet1.xml"),
      ("xl/workbook.xml", "/xl/styles.xml", "xl/styles.xml"),
      ("", "xl/workbook.xml", "xl/workbook.xml"), ("xl/workbook.xml", "../../outside.xml", nil),
    ] { #expect(PackagePaths.resolve(part, target) == exp) }
    #expect(PackagePaths.relationships(of: "xl/workbook.xml") == "xl/_rels/workbook.xml.rels")
    #expect(PackagePaths.relationships(of: "") == "_rels/.rels")
    let text = Array(String(repeating: "spreadsheet ", count: 200).utf8)
    var out = [UInt8](repeating: 0, count: text.count + 64)
    let len = out.withUnsafeMutableBufferPointer { dst in
      text.withUnsafeBufferPointer { src in
        guard let target = dst.baseAddress, let origin = src.baseAddress else { return 0 }
        return unsafe compression_encode_buffer(
          target, dst.count, origin, src.count, nil, COMPRESSION_ZLIB)
      }
    }
    let deflated = Array(out.prefix(len))
    try #require(!deflated.isEmpty)
    let hdr: [UInt8] = [0x1F, 0x8B, 8, 8, 0, 0, 0, 0, 0, 3] + Array("a.bin".utf8) + [0]
    let gzip = hdr + deflated + [UInt8](repeating: 0, count: 8)
    let inflated = try Decompression.inflate(deflated[...], limit: text.count)
    let unzipped = try Decompression.gunzip(gzip[...], limit: text.count)
    let snappy: [UInt8] = [12, 3 << 2, 0x61, 0x62, 0x63, 0x64, 0b0001_0001, 4]
    let unsnap = try Snappy.decompress(snappy[...], limit: 12)
    let hybrid: [UInt8] = [5 << 1, 3, 1 << 1 | 1, 0x88, 0xC6, 0xFA]
    let decHybrid = try ParquetEncodings.hybrid(hybrid[...], bitWidth: 3, count: 13)
    var cur = ParquetCursor([128, 1, 4, 5, 14, 4, 0, 0, 0, 0][...])
    let decDelta = try ParquetEncodings.deltaBinaryPacked(&cur)
    #expect(inflated == text && unzipped == text && unsnap == Array("abcdabcdabcd".utf8))
    #expect(decHybrid == [3, 3, 3, 3, 3, 0, 1, 2, 3, 4, 5, 6, 7])
    #expect(decDelta == [7, 9, 11, 13, 15])
    #expect(throws: DecompressionFailure.tooLarge) {
      try Decompression.inflate(deflated[...], limit: text.count - 1)
    }
    #expect(throws: DecompressionFailure.malformed) {
      try Decompression.gunzip([1, 2, 3][...], limit: 10)
    }
    #expect(throws: Snappy.Malformed.self) { try Snappy.decompress(snappy[...], limit: 11) }
  }
}
