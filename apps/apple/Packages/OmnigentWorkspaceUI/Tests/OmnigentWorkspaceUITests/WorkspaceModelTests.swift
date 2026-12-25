import Compression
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

nonisolated enum SpreadsheetFixtures {
  static let mainNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  static let dir = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in
    url.deletingLastPathComponent()
  }.appending(path: "web/src/shell/__fixtures__")
  static func bytes(_ name: String) throws -> [UInt8] {
    [UInt8](try Data(contentsOf: dir.appending(path: name)))
  }
  static func table(_ rec: SpreadsheetRecords) -> DataTablePreview? {
    guard let hdr = rec.records.first else { return nil }
    let rows = Array(rec.records.dropFirst())
    let wid = min(500, rows.map(\.count).reduce(hdr.count, max))
    let cols = (0..<wid).map { idx in
      let raw = idx < hdr.count ? hdr[idx] : ""
      return DataTableColumn(
        id: idx, name: raw.trimmingCharacters(in: .whitespaces).isEmpty ? "column \(idx + 1)" : raw,
        type: .text, ranks: [])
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
    budget: WorkbookTableBudget = .init()
  ) throws -> [SpreadsheetSheet] {
    try WorkbookReader.read(try bytes(name + ".xlsx"), maxBytes: maxBytes, tableBudget: budget) {
      table($0)
    }
  }
  static func syntheticBook(sheet: [UInt8], styles: String? = nil) -> [UInt8] {
    let lit = { (val: Int, len: Int) in (0..<len).map { UInt8(truncatingIfNeeded: val >> (8 * $0)) }
    }
    let zrs = { [UInt8](repeating: 0, count: $0) }
    let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    var parts = [
      (
        "xl/workbook.xml",
        Array(
          "<workbook xmlns=\"\(mainNS)\" xmlns:r=\"\(rel)\"><sheets><sheet name=\"S1\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
            .utf8)
      ),
      (
        "xl/_rels/workbook.xml.rels",
        Array(
          "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>"
            .utf8)
      ), ("xl/worksheets/sheet1.xml", sheet),
    ]
    if let styles { parts.append(("xl/styles.xml", Array(styles.utf8))) }
    var (locals, cdir): ([UInt8], [UInt8]) = ([], [])
    for (partName, data) in parts {
      let name = Array(partName.utf8)
      let sizes = lit(data.count, 4) + lit(data.count, 4) + lit(name.count, 2)
      cdir += lit(0x0201_4B50, 4) + zrs(16) + sizes + zrs(12) + lit(locals.count, 4) + name
      locals += lit(0x0403_4B50, 4) + zrs(14) + sizes + zrs(2) + name + data
    }
    let cnt = lit(parts.count, 2)
    return locals + cdir + lit(0x0605_4B50, 4) + zrs(4) + cnt + cnt + lit(cdir.count, 4)
      + lit(locals.count, 4) + zrs(2)
  }
}

@Suite("Data tables and spreadsheets", .serialized) struct TableAndSpreadsheetTests {
  private typealias Fix = SpreadsheetFixtures
  private static let sample = DataTablePreview(
    columns: [
      .init(id: 0, name: "name", type: .text, ranks: [2, 1, 3, 2]),
      .init(id: 1, name: "amount", type: .number, ranks: [2, 0, 1, 3]),
    ], rows: [["Lee", "10"], ["Ada", ""], ["Zoe", "2"], ["lee", "25"]], totalRows: 4,
    totalColumns: 2)
  private static func parq(_ name: String, max: Int = ParquetReader.maxValues) throws
    -> DataTablePreview
  {
    try #require(
      try ParquetReader.read(try Fix.bytes(name + ".parquet"), maxValues: max).flatMap(Fix.table))
  }
  @Test func dataTableQueryWordingFindAndMacViews() throws {
    let (tbl, all) = (Self.sample, [0, 1, 2, 3])
    var (qry, find) = (DataTableQuery(), DataTableFind())
    for (col, exp) in [(1, [2, 0, 3, 1]), (1, [3, 0, 2, 1]), (1, all), (0, [1, 0, 3, 2])] {
      qry.cycleSort(col)
      #expect(qry.rows(of: tbl) == exp)
    }
    for asc in [false, true] { qry.request(.init(column: 0, ascending: asc)) }
    let clearedSort = qry.sort == nil
    for _ in 0..<2 { qry.addFilter(0) }
    qry.filters[0].text = "  LE "
    let flt1 = (qry.filters.count, qry.rows(of: tbl))
    qry.addFilter(1)
    qry.filters[1].text = "2"
    let flt2 = qry.rows(of: tbl)
    _ = (qry.cycleSort(1), qry.removeFilter(1))
    var long = mod(tbl) {
      ($0.totalRows, $0.totalColumns, $0.encoding) = (5_000, 600, "windows-1252")
    }
    let qTbl = DataTablePreview(
      columns: [], rows: [["a", "b\tc", "say \"hi\"", "x\ny"]], totalRows: 1, totalColumns: 4)
    let longSummary = (long.summary, long.omissionNote)
    long.truncated = true
    func runFind(_ txt: String, _ rows: [Int] = all) -> String? {
      find.text = txt
      find.search(tbl, rows: rows)
      return find.status
    }
    let fStat1 = (runFind("LE"), find.matches.map(\.row))
    find.step(forward: true)
    let fMatch2 = find.currentMatch
    for fwd in [true, false] { find.step(forward: fwd) }
    let fStat3 = (
      find.status, runFind("LE", [3, 2, 1, 0]), find.currentMatch, runFind("zoé"), find.matches,
      runFind("nowhere")
    )
    find.close()
    chk(
      clearedSort, flt1.0 == 1, flt1.1 == [0, 3], flt2 == [3], qry.rows(of: tbl) == [0, 3],
      tbl.summary == "4 rows \u{00B7} 2 columns", tbl.omissionNote == nil,
      longSummary.0 == "5,000 rows \u{00B7} 600 columns \u{00B7} windows-1252",
      longSummary.1?.contains("first 4 of 5,000 rows") == true,
      long.summary.hasPrefix("At least 5,000 rows"),
      qTbl.rowText(0) == "a\t\"b\tc\"\t\"say \"\"hi\"\"\"\t\"x\ny\"", qTbl.rowText(3).isEmpty,
      qTbl.cell(0, 9).isEmpty, fStat1.0 == "1 of 2", fStat1.1 == [0, 3],
      fMatch2 == .init(row: 3, column: 0), fStat3.0 == "2 of 2", fStat3.1 == "1 of 2",
      fStat3.2 == .init(row: 3, column: 0), fStat3.3 == "1 of 1",
      fStat3.4 == [.init(row: 2, column: 0)], fStat3.5 == "Not found", find.matches.isEmpty,
      !find.isShown)
    #if os(macOS)
      let win = Win(DataTableView(table: tbl).makeView(), width: 760, height: 420)
      defer { win.close() }
      try win.view(WorkspaceMenuButton.self, id: "workspace.table.add-filter").commands().first?
        .perform()
      _ = (win.settle(), try win.type("lee"), win.settle())
      let grid = try win.view(DataGridTable.self)
      let filtered = grid.numberOfRows == 2
      grid.delegate?.tableView?(grid, didClick: try #require(grid.tableColumns.last))
      let matchingShown = try win.shows("2 matching")
      try #require(
        win.allViews.compactMap { $0 as? WorkspaceButton }.first {
          $0.accessibilityLabel() == "Remove the filter on name"
        }
      ).performClick(nil)
      win.settle()
      var saved = false
      let sheets = [
        SpreadsheetSheet(id: 0, name: "People", table: tbl),
        .init(id: 1, name: "Empty", table: nil),
      ]
      let bookWin = Win(
        SpreadsheetView(preview: .sheets(sheets)) { saved = true }.makeView(), width: 760,
        height: 420)
      defer { bookWin.close() }
      let seg = try bookWin.view(WorkspaceSegments.self)
      _ = (seg.choose?(1), bookWin.settle())
      let emptyShown = try bookWin.shows("Empty Sheet")
      try bookWin.button(id: "workspace.spreadsheet.download").performClick(nil)
      _ = (seg.choose?(0), bookWin.settle())
      chk(
        filtered, matchingShown, grid.numberOfRows == 4, emptyShown, saved, try bookWin.shows("Zoe")
      )
    #endif
  }
  @Test func parquetFixturesLimitsErrorsAndCells() throws {
    let cols = ["region", "units", "revenue", "closed", "seen_at", "won", "tags"]
    let salesRows = [
      ["West", "10", "1234.5", "2026-03-01", "2026-03-01T12:00:00Z", "true", "[\"a\",\"b\"]"],
      ["East", "2", "99.95", "2026-01-15", "", "false", "[]"],
      ["North", "", "0.5", "", "2026-02-01T08:05:00Z", "true", ""],
    ]
    for name in ["snappy", "zstd", "brotli", "lz4"] {
      let tbl = try Self.parq("sales." + name)
      chk(
        tbl.columns.map(\.name) == cols, tbl.rows == salesRows,
        tbl.summary == "3 rows \u{00B7} 7 columns \u{00B7} Parquet")
    }
    let (had, leg, bin) = try (
      Self.parq("hadoop-lz4"), Self.parq("legacy-levels"), Self.parq("binary")
    )
    let (rows, wide, rep) = try (
      Self.parq("rows2500"), Self.parq("wide520"), Self.parq("repeated-list")
    )
    let (cell, skip) = (try #require(rep.rows.first?.first), ParquetText.skippedNested)
    let mixed = try Self.parq("list-and-id", max: 1_000_000)
    var cur = ParquetCursor([0x05, 0x39, 0x77, 0xAA][...])
    let levels = try ParquetEncodings.bitPackedLevels(&cur, maximum: 7, count: 8)
    let readParq = {
      SpreadsheetReader.read($0, format: .parquet, truncated: false, makeTable: Fix.table)
    }
    let rawText = Array("hello world".utf8)
    let mar = SpreadsheetText.days(year: 2026, month: 3, day: 1) * SpreadsheetText.dayMillis
    let lz4: [UInt8] = [0xB0] + rawText
    let nested = ParquetValue.object([
      .init(name: "a", value: .list([.number(1), .null, .text("x")])),
      .init(name: "b", value: .object([.init(name: "c", value: .bool(true))])),
      .init(name: "skipped", value: .missing),
    ])
    chk(
      had.columns.map(\.name) == ["c0", "c1", "v11"], had.rows.count == 4,
      had.rows[0] == ["1593604800", "(3 bytes)", "42"],
      leg.rows.map(\.first) == [
        "", "[]", "[10,null,20]", "[30]", "[null]", "[]", "[40,50]", "", "[60]",
      ], bin.columns.map(\.name) == ["blob", "name"], bin.rows == [["(3 bytes)", "café"]],
      rows.rows.count == 1_000, rows.rows.last == ["999", "row 999"], rows.totalRows == 2_500,
      wide.columns.count == 500, wide.columns.last?.name == "c499", wide.totalColumns == 520,
      wide.rows.first?.last == "499", rep.rows.count == 1, rep.totalRows == 1_000,
      cell.hasSuffix("\u{2026}"), cell.utf16.count <= DataTablePreview.maxChars + 1,
      mixed.rows.count == 1_000, mixed.columns.map(\.name) == ["id", "l"],
      Array(mixed.rows.prefix(2)) == [["0", skip], ["1", skip]], levels == Array(0...7),
      Array(cur.rest) == [0xAA],
      readParq(Data(try Fix.bytes("counts-raw.lzo.parquet")))
        == .unreadable(
          "This file is compressed with LZO, which the preview can't read yet. Download it to open it."
        ),
      readParq(Data("not parquet".utf8)) == .unreadable("This file isn't a readable Parquet file."),
      try Decompression.hadoopLZ4(lz4[...], size: 11) == rawText,
      ParquetReader.readableCodecs.isSuperset(of: [4, 5, 7]),
      [
        (ParquetValue.date(millis: nil), false, "(out-of-range date)"),
        (.date(mar), true, "2026-03-01"), (.date(mar + 45_000_000), false, "2026-03-01T12:30:00Z"),
        (.bigInt(12), false, "12"),
        (.object([.init(name: "a", value: .bigInt(1))]), false, "{\"a\":\"1\"}"),
        (nested, false, "{\"a\":[1,null,\"x\"],\"b\":{\"c\":true}}"),
        (.list([.date(mar), .bytes(3)]), false, "[\"2026-03-01T00:00:00.000Z\",\"(3 bytes)\"]"),
      ].allSatisfy { ParquetText.cell($0.0, isDate: $0.1) == $0.2 },
      ParquetText.cell(.list([.text("abc"), .text("abc"), .text("abc")]), isDate: false, limit: 8)
        == "[\"abc\",\"\u{2026}")
    #expect(throws: SpreadsheetFailure.self) {
      try ParquetReader.read(try Fix.bytes("flat-one-group.parquet"), maxValues: 50_000)
    }
    for (raw, maxLvl, cnt) in [([0x05, 0x39] as [UInt8], 7, 6), ([0xC0], 2, 1)] {
      var bad = ParquetCursor(raw[...])
      #expect(throws: ParquetMalformed.self) {
        try ParquetEncodings.bitPackedLevels(&bad, maximum: maxLvl, count: cnt)
      }
    }
    #expect(throws: DecompressionFailure.self) {
      try Decompression.zstandard([0x28, 0xB5, 0x2F, 0xFD][...], size: 64)
    }
    for badSize in [12, 10] {
      #expect(throws: DecompressionFailure.self) {
        try Decompression.decode(lz4[...], size: badSize, format: .lz4)
      }
    }
  }
  @Test func workbookFixturesEncodingsAndLimits() throws {
    let sheets = try Fix.workbook("sales")
    let sales = try #require(sheets[0].table)
    let expRows = [
      ["West", "10", "1234.5", "2026-03-01", "TRUE", "=B2*2"],
      ["East", "2", "99.95", "2026-01-15 09:30:00", "FALSE", ""],
      ["North", "", "0.5", "", "TRUE", ""],
    ]
    let readBook = { try WorkbookReader.read($0) { Fix.table($0) } }
    let sheetXml = { (body: String) in
      "<worksheet xmlns=\"\(Fix.mainNS)\"><sheetData>\(body)</sheetData></worksheet>"
    }
    let styleXml =
      "<styleSheet xmlns=\"\(Fix.mainNS)\"><cellXfs count=\"1\"><xf numFmtId=\"14\"/></cellXfs></styleSheet>"
    let sBody =
      "<row><c t=\"inlineStr\"><is><t>date</t></is></c></row><row><c><v>45658</v></c></row><row><c s=\"0\"><v>45658</v></c></row>"
    let styled = try readBook(
      Fix.syntheticBook(sheet: Array(sheetXml(sBody).utf8), styles: styleXml))
    let encXml =
      "<?xml version=\"1.0\" encoding=\"UTF-16\"?>"
      + sheetXml(
        "<row><c t=\"inlineStr\"><is><t>item</t></is></c></row><row><c t=\"inlineStr\"><is><t>café, crème</t></is></c></row>"
      )
    for enc in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf8] {
      let res = try readBook(
        Fix.syntheticBook(sheet: [UInt8](try #require(encXml.data(using: enc)))))
      chk(res.first?.message == nil, res.first?.table?.rows == [["café, crème"]])
    }
    let timeCols = ["time", "date", "short time", "total", "elapsed", "minutes"]
    for (file, name, cols, rows) in [
      ("prefixed", "Report" as String?, ["item", "count"], [["pens", "12"]]),
      ("formula-results", nil, [], [["row", "", "=B2*2"]]),
      (
        "times1900", nil, timeCols,
        [["00:00:00", "1899-12-31", "12:00:00", "3", "36:00:00", "2160:00"]]
      ),
      (
        "times1904", nil, timeCols,
        [["00:00:00", "1904-01-01", "12:00:00", "3", "36:00:00", "2160:00"]]
      ),
    ] {
      let sheet = try #require(try Fix.workbook(file).first)
      chk(
        sheet.message == nil, sheet.table?.rows == rows, name == nil || sheet.name == name,
        cols.isEmpty || sheet.table?.columns.map(\.name) == cols)
    }
    for file in ["renamed-strings", "renamed-styles", "parent-relative-sheet"] {
      let sheet = try #require(try Fix.workbook(file).first)
      chk(
        sheet.name == "Orders", sheet.table?.columns.map(\.name) == ["item", "when"],
        sheet.message == nil, sheet.table?.rows == [["pens", "2026-03-01"]])
    }
    let wide = try #require(try Fix.workbook("wide520").first?.table)
    let shared = try #require(try Fix.workbook("shared-repeated").first?.table)
    let (under, tight) = try (Fix.workbook("understated"), Fix.workbook("budget", maxBytes: 20_500))
    let sparse = try Fix.workbook("sparse-sheets", budget: .init(cells: 250, chars: 1_000_000))
    let (reloc, stored) = try (Fix.workbook("relocated-workbook"), Fix.workbook("ascii-stored"))
    let readXlsx = {
      SpreadsheetReader.read($0, format: .xlsx, truncated: $1, makeTable: Fix.table)
    }
    let limit = WorkbookReader.pastWorkbookLimit
    let damaged = readXlsx(Data(try Fix.bytes("damaged.xlsx")), false)
    let badZipOK =
      if case .unreadable(let msg) = readXlsx(Data("not a zip".utf8), false) {
        msg.hasPrefix("This file isn't a readable Excel workbook.")
      } else { false }
    chk(
      sheets.map(\.name) == ["Sales", "Notes", "Empty"], sheets[2].table == nil,
      sales.columns.map(\.name) == ["region", "units", "revenue", "closed", "won", "column 6"],
      sales.rows == expRows, sales.summary == "3 rows \u{00B7} 6 columns \u{00B7} Excel workbook",
      sheets[1].table?.rows == [["café, crème"], ["line one\nline two"]],
      styled.first?.table?.rows == [["2025-01-01"], ["2025-01-01"]], wide.columns.count == 500,
      wide.totalColumns == 520, wide.totalRows == 2, shared.rows.count == 62,
      shared.totalRows == 1_000,
      under.allSatisfy { $0.table == nil && $0.message == WorkbookReader.tooLargeSheet },
      tight.map(\.table?.rows) == [[["pens"]], nil, [["pens"]]],
      tight.map(\.message) == [nil, WorkbookReader.tooLargeSheet, nil],
      sparse.map(\.table?.rows.count) == [9, 9, nil, nil], sparse[0].table?.columns.count == 10,
      sparse.map(\.message) == [nil, nil, limit, limit], reloc.map(\.name) == ["Orders", "Linked"],
      reloc[1].table == nil, stored.contains { $0.table != nil }, badZipOK,
      damaged == .unreadable("This Excel workbook is damaged."),
      readXlsx(Data(), true)
        == .unreadable(
          "This file is larger than the preview limit, so it can't be read here. Download it to open it."
        ))
  }
  @Test func spreadsheetValuesPathsAndCodecs() throws {
    let eFmt: (ExcelElapsedFormat.Unit, Bool) -> ExcelElapsedFormat = {
      .init(unit: $0, showsSeconds: $1)
    }
    let (hrs, hrsMin) = (eFmt(.hours, true), eFmt(.hours, false))
    let (minSec, sec) = (eFmt(.minutes, true), eFmt(.seconds, true))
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
    let gzip: [UInt8] =
      [0x1F, 0x8B, 8, 8, 0, 0, 0, 0, 0, 3] + Array("a.bin".utf8) + [0] + deflated
      + [UInt8](repeating: 0, count: 8)
    let snappy: [UInt8] = [12, 3 << 2, 0x61, 0x62, 0x63, 0x64, 0b0001_0001, 4]
    let hybrid: [UInt8] = [5 << 1, 3, 1 << 1 | 1, 0x88, 0xC6, 0xFA]
    var cur = ParquetCursor([128, 1, 4, 5, 14, 4, 0, 0, 0, 0][...])
    chk(
      [
        (45_658.0, false, "2025-01-01"), (45_658.5, false, "2025-01-01 12:00:00"),
        (0.25, false, "06:00:00"), (1, false, "1900-01-01"), (60, false, "1900-02-29"),
        (59.999999, false, "1900-02-29 00:00:00"), (61, false, "1900-03-01"),
        (0, true, "1904-01-01"), (0.5, true, "1904-01-01 12:00:00"),
        (2_958_465, false, "9999-12-31"), (2_958_465, true, "2958465"), (-1, false, "-1"),
        (2_958_465.99999999, false, "2958465.99999999"),
      ].allSatisfy { ExcelValues.serialText($0.0, date1904: $0.1) == $0.2 },
      ["hh:mm", "h:mm AM/PM", "[h]:mm:ss", "e h:mm", "yyyy-mm-dd hh:mm"].map(
        ExcelValues.isTimeFormat) == [true, true, false, false, false],
      ["yyyy-mm-dd", "[$-409]mmm d, yyyy", "[h]:mm", "0.00%", "\"m\"0", "General"].map(
        ExcelValues.isDateFormat) == [true, true, true, false, false, false],
      ["[h]:mm:ss", "[h]:mm", "[mm]:ss", "[ss]", "h:mm", "\"[h]\" mm"].map(
        ExcelValues.elapsedFormat) == [hrs, hrsMin, minSec, sec, nil, nil],
      [
        (1.5, hrs, "36:00:00"), (1.5, hrsMin, "36:00"), (1.5, minSec, "2160:00"),
        (1.5, sec, "129600"), (-0.5, hrs, "-12:00:00"),
      ].allSatisfy { ExcelValues.elapsedText($0.0, format: $0.1) == $0.2 },
      [
        (1.0, "1"), (-0.0, "0"), (1234.5, "1234.5"), (1e21, "1e+21"), (1e-7, "1e-7"),
        (0.000_001, "0.000001"),
      ].allSatisfy { SpreadsheetText.number($0.0) == $0.1 },
      SpreadsheetText.excelNumber("0.30000000000000004") == "0.3",
      SpreadsheetText.excelNumber("12abc") == "12abc",
      [
        ("xl/workbook.xml", "worksheets/sheet1.xml", "xl/worksheets/sheet1.xml" as String?),
        ("xl/workbook.xml", "../xl/worksheets/./sheet1.xml", "xl/worksheets/sheet1.xml"),
        ("xl/workbook.xml", "/xl/styles.xml", "xl/styles.xml"),
        ("", "xl/workbook.xml", "xl/workbook.xml"), ("xl/workbook.xml", "../../outside.xml", nil),
      ].allSatisfy { PackagePaths.resolve($0.0, $0.1) == $0.2 },
      PackagePaths.relationships(of: "xl/workbook.xml") == "xl/_rels/workbook.xml.rels",
      PackagePaths.relationships(of: "") == "_rels/.rels",
      try Decompression.inflate(deflated[...], limit: text.count) == text,
      try Decompression.gunzip(gzip[...], limit: text.count) == text,
      try Snappy.decompress(snappy[...], limit: 12) == Array("abcdabcdabcd".utf8),
      try ParquetEncodings.hybrid(hybrid[...], bitWidth: 3, count: 13) == [
        3, 3, 3, 3, 3, 0, 1, 2, 3, 4, 5, 6, 7,
      ], try ParquetEncodings.deltaBinaryPacked(&cur) == [7, 9, 11, 13, 15])
    #expect(throws: DecompressionFailure.tooLarge) {
      try Decompression.inflate(deflated[...], limit: text.count - 1)
    }
    #expect(throws: DecompressionFailure.malformed) {
      try Decompression.gunzip([1, 2, 3][...], limit: 10)
    }
    #expect(throws: Snappy.Malformed.self) { try Snappy.decompress(snappy[...], limit: 11) }
  }
}

@Suite("File tree model") struct FileTreeModelTests {
  private static let entries: [String: [WorkspaceEntry]] = [
    "": [ent("src", .directory), ent("dots", .directory), ent("z.txt", .file, 3)],
    "src": [
      ent("src/.hidden", .file, 1), ent("src/zeta.rs", .file, 1), ent("src/alpha.rs", .file, 9),
    ], "dots": [ent("dots/.a")],
  ]
  private func find(_ tree: FileTreeModel, _ qry: String) async -> FileTreeModel {
    await arun(tree) {
      $0.filter = qry
      await $0.searchNow()
    }
  }
  @Test func loadingPaginationFailuresKeyboardAndRefresh() async {
    let src = SampleSrc()
    var opened: [String] = []
    let tree = run(FileTreeModel(source: src)) { $0.onOpen = { opened.append($0.path) } }
    let ids = { tree.rows.map(\.id) }
    func step(_ act: (FileTreeModel) async -> Void) async -> FileTreeModel { await arun(tree, act) }
    await chk(
      ids() == ["#loading"],
      step { for _ in 0..<2 { await $0.loadRoot() } }.rows.allSatisfy { !$0.id.hasPrefix(".git") },
      src.requests == ["list "],
      run(tree) { $0.showsHidden = true }.rows.compactMap(\.entry).count == 7,
      ids().contains(".gitignore"), find(tree, "mod").rows.map(\.id) == ["src/util/mod.rs"],
      find(tree, "nothing-matches").rows.map(\.id) == ["#search-none"],
      find(tree, "").rows.map(\.id).contains("README.md"), !tree.expanded.contains("src"),
      step { await $0.expand("src") }.rows.filter { $0.directory == "src" }.allSatisfy {
        $0.depth == 1
      }, src.requests.filter { $0.hasPrefix("list") } == ["list ", "list src"],
      step {
        $0.collapse("src")
        await $0.expand("src")
      }.has("src/main.rs"), src.requests.filter { $0.hasPrefix("list") }.count == 2,
      run(tree) {
        $0.collapse("src")
        $0.moveSelection(by: 1)
      }.selection == ".git",
      step {
        $0.moveSelection(by: 3)
        for _ in 0..<2 { await $0.stepIn() }
      }.selection == "src/util",
      step {
        $0.moveSelection(by: 3)
        await $0.activateSelection()
        $0.stepOut()
      }.selection == "src", opened == ["src/main.rs"],
      !run(tree) { $0.stepOut() }.expanded.contains("src"),
      step { await $0.reveal("src/util/mod.rs") }.expanded == ["src", "src/util"],
      tree.selection == "src/util/mod.rs")
    _ = await (tree.expand("docs"), tree.collapse("docs"))
    let (before, err) = (src.requests.count, WSFail(.forbidden, message: "No access"))
    let paged = run(FileTreeModel(source: SampleSrc(pageSize: 3))) { $0.showsHidden = true }
    let failSrc = SampleSrc(failures: ["src": err])
    let failTree = run(FileTreeModel(source: failSrc)) { $0.showsHidden = true }
    let rootTree = FileTreeModel(source: SampleSrc(failures: ["": err]))
    await chk(
      step { await $0.refresh() }.has("src/util/mod.rs"),
      Array(src.requests.dropFirst(before)) == ["list ", "list src", "list src/util"],
      arun(paged) { await $0.loadRoot() }.rows.compactMap(\.entry).map(\.name) == [
        ".git", "assets", "docs",
      ], paged.rows.last?.content == .loadMore,
      arun(paged) { for _ in 0..<2 { await $0.loadMore("") } }.rows.compactMap(\.entry).count == 7,
      paged.rows.last?.content != .loadMore,
      arun(failTree) {
        await $0.loadRoot()
        await $0.expand("src")
      }.rows.contains { $0.content == .failure(err) },
      arun(failTree) {
        failSrc.failures = [:]
        await $0.retry("src")
        await $0.expand(".git")
      }.has("src/main.rs"), failTree.has(".git#empty"),
      arun(rootTree) { await $0.loadRoot() }.rootFailure == err)
  }
  @Test func activationScopeSearchStatesAndDebounce() async throws {
    let src = ListedSource(Self.entries)
    var opened: [String] = []
    let tree = run(FileTreeModel(source: src)) { $0.onOpen = { opened.append($0.path) } }
    func step(_ sel: String? = nil, _ act: (FileTreeModel) async -> Void) async -> FileTreeModel {
      if let sel { tree.selection = sel }
      return await arun(tree, act)
    }
    await chk(
      step { await $0.loadRoot() }.has("src"),
      step("z.txt") { await $0.activateSelection() }.selection == "z.txt", opened == ["z.txt"],
      step("src") { await $0.activateSelection() }.expanded == ["src"],
      step { await $0.activateSelection() }.expanded.isEmpty,
      step { for _ in 0..<2 { await $0.stepIn() } }.selection == "src/alpha.rs",
      step { await $0.toggle("src") }.selection == "src",
      step("dots") { for _ in 0..<2 { await $0.stepIn() } }.selection == "dots",
      step { await $0.showFolder("src") }.rows.compactMap(\.entry).map(\.path) == [
        "src/alpha.rs", "src/zeta.rs",
      ],
      run(tree) {
        $0.selection = "src/alpha.rs"
        $0.stepOut()
      }.selection == "src/alpha.rs",
      step {
        $0.searchDelay = .seconds(60)
        _ = await find($0, "alpha")
      }.isSearching, src.searchedFolders == ["src"],
      step { await $0.reveal("src/.hidden") }.root == "src", tree.selection == "src/.hidden",
      !tree.isSearching, step { await $0.reveal("z.txt") }.root.isEmpty, tree.selection == "z.txt",
      step {
        src.matches = PathSearchResult(entries: [ent("src", .directory)])
        _ = await find($0, "sr")
        $0.selection = "src"
        await $0.activateSelection()
      }.filter.isEmpty, tree.expanded == ["src"], tree.has("src/alpha.rs"),
      step {
        (src.matches, src.failure) = (
          PathSearchResult(entries: []), WSFail(.searchFailed, message: "Boom")
        )
        _ = await find($0, "x")
      }.rows.map(\.id) == ["#search-failure"],
      step {
        src.failure = nil
        await $0.searchNow()
      }.rows.map(\.content) == [.note("No matching files")], find(tree, "  ").search == .idle)
    tree.searchDelay = .milliseconds(1)
    (tree.filter, tree.filter, tree.include, tree.exclude) = ("z", "zz", "*.txt", "b")
    for _ in 0..<500 where !src.requests.contains("search zz") {
      try await Task.sleep(for: .milliseconds(2))
    }
    chk(src.requests.contains("search zz"), !src.requests.contains("search z"))
  }
}

@Suite("Workspace models, previews, and syntax") struct WorkspaceModelTests {
  @Test func previewsNotebooksRangesFileContentsAndSyntax() async throws {
    let nbJson =
      "{\"cells\":[{\"cell_type\":\"markdown\",\"source\":[\"# Title\\n\",\"Intro\"]},{\"cell_type\":\"code\",\"source\":\"print(1)\",\"outputs\":[{\"output_type\":\"stream\",\"text\":[\"1\\n\"]},{\"output_type\":\"execute_result\",\"data\":{\"text/plain\":\"2\"}},{\"output_type\":\"error\",\"ename\":\"ValueError\",\"evalue\":\"bad\"}]}]}"
    let cells = try NotebookCells.parse(nbJson).get()
    let (txt, src) = ("\u{1F600} fixture needle again.", SampleSrc())
    if case .line(let lhs?, let rhs?) = Samples.libDiff.splitRows[1] {
      chk(
        lhs.kind == .removed, rhs.kind == .added, lhs.changed == .init(start: 19, end: 19),
        rhs.changed == .init(start: 19, end: 51))
    } else {
      Issue.record("expected paired row")
    }
    let main = try await src.fileContents(Samples.mainFile.path)
    let img = try await src.fileContents(Samples.logoFile.path)
    if case .text(let preview) = Samples.mainFile.preview {
      chk(!main.truncated, main.data == Data(preview.text.utf8))
    } else {
      Issue.record("expected text sample")
    }
    for path in [Samples.generatedFile.path, Samples.binaryFile.path] {
      await #expect(throws: WSFail.self) { try await src.fileContents(path) }
    }
    func tok(_ inp: String, _ lang: SyntaxLanguage, multi: Bool = false) -> [(SyntaxToken, String)]
    {
      let (units, hltr) = (Array(inp.utf16), SyntaxHighlighter(language: lang))
      return (multi ? hltr.spans(inText: inp) : hltr.spans(in: inp)).map {
        ($0.token, String(decoding: units[$0.range], as: UTF16.self))
      }
    }
    chk(
      [
        ("docs/README.md", FilePreviewKind.markdown), ("site/Index.HTML", .html),
        ("logo.svg", .html), ("analysis.ipynb", .notebook), ("out/r.CSV", .dataTable),
        ("a.tsv", .dataTable), (".csv", nil), ("a.csv.md", .markdown), ("src/main.rs", nil),
        ("Makefile", nil),
      ].allSatisfy { FilePreviewKind.of(path: $0.0) == $0.1 },
      cells.map(\.kind) == [.markdown, .code], cells[0].source == "# Title\nIntro",
      cells[1].outputs == ["1\n", "2", "ValueError: bad"],
      NotebookCells.parse("{") == .failure(.init(message: "The notebook is not valid JSON.")),
      NotebookCells.parse("{}") == .failure(.init(message: "The notebook has no cells.")),
      TextRange(start: 3, end: 17).utf16Range(in: txt).map { String(txt[$0]) } == "fixture needle",
      TextRange(start: 5, end: 19).utf8Range(in: txt).map { String(txt[$0]) } == "fixture needle",
      TextRange(start: 1, end: 2).utf16Range(in: txt) == nil,
      TextRange(start: 1, end: 2).utf8Range(in: "é!") == nil,
      img.data == Data(base64Encoded: Samples.logoBase64),
      [
        (
          "pub fn greet(n: u32) -> String { \"hi \\\"x\\\"\" } // 42", SyntaxLanguage.rust, false,
          [SyntaxToken.keyword, .keyword, .type, .string, .comment]
        ), ("let x = 1_000.5;", .swift, false, [.keyword, .number]),
        ("total2 = x", .python, false, []), ("func main() // x", .go, false, [.keyword, .comment]),
        ("SELECT x -- note", .sql, false, [.keyword, .comment]),
        ("echo 1 # done", .php, false, [.keyword, .number, .comment]),
        ("true 'x'", .json, false, [.keyword]), ("```swift", .markdown, false, [.string]),
        ("> a quote", .markdown, false, [.comment]),
        ("/* one\ntwo */ let x = \"\"\"\nhi\n\"\"\"", .swift, true, [.comment, .keyword, .string]),
        ("'''doc\nstring'''\nx = 'a' # c\ny", .python, true, [.string, .string, .comment]),
        ("<!-- a\nb --><p>", .html, true, [.comment]),
      ].allSatisfy { tok($0.0, $0.1, multi: $0.2).map(\.0) == $0.3 },
      tok("const s = `a\nb`", .typescript, multi: true).map(\.1) == ["const", "`a\nb`"],
      tok("x = \"open\ny = 1", .python, multi: true).map(\.1) == ["\"open", "1"],
      [("ts", SyntaxLanguage.typescript), ("Python", .python), ("brainfuck", nil)].allSatisfy {
        SyntaxLanguage(fenceName: $0.0) == $0.1
      })
  }
  @Test func searchChangesDocumentTabsVisitsAndSaveGate() async throws {
    let (src, browser) = (SampleSrc(), Browser(source: SampleSrc()))
    let (changes, search) = (ChangesModel(source: SampleSrc()), ContentSearchModel(source: src))
    let doc: (String, UInt64?) -> WorkspaceDocument = { .file(path: $0, line: $1) }
    let (first, other) = (doc("README.md", 4), doc("src/main.rs", nil))
    await chk(
      arun(search) { await $0.search() }.state == .idle,
      arun(search) {
        $0.query.query = "Fixture Needle"
        await $0.search()
      }.state.value?.matchCount == 7, search.selection == "README.md:3:1",
      run(search) { $0.moveSelection(by: 1) }.selection == "README.md:5:7",
      arun(search) {
        (src.searchFailure, $0.query) = (
          WSFail(.searchFailed, message: "regex parse error"),
          .init(query: "(unclosed", regex: true)
        )
        await $0.search()
      }.state.failure?.message == "regex parse error",
      arun(changes) { await $0.reload() }.state.value?.totals.files == 4,
      arun(changes) {
        $0.moveSelection(by: 1)
        await $0.reload()
      }.selection == "src/new_file.rs",
      arun(changes) {
        $0.selection = "gone.txt"
        await $0.reload()
      }.selection == nil,
      WorkspaceFileBreadcrumbs.segments("src/util/mod.rs") == [
        "src", "src/util", "src/util/mod.rs",
      ])
    await browser.open(first)
    let edit = try #require(browser.editors[first.path])
    (edit.autosaveDelay, edit.text) = (nil, edit.text + " changed")
    await chk(
      arun(browser) { await $0.chooseFile(other.path) }.document == first,
      browser.openDocuments == [first],
      try arun(browser) { await $0.finishVisit(try #require($0.pendingFileVisit), save: false) }
        .openDocuments == [other], !edit.isDirty,
      arun(browser) { await $0.moveFileHistory(forward: false) }.openDocuments == [first],
      arun(browser) { await $0.moveFileHistory(forward: true) }.openDocuments == [other],
      arun(browser) {
        for tgt in [doc("README.md", nil), .diff(path: "src/lib.rs"), first] { await $0.open(tgt) }
      }.openDocuments.map(\.tabID) == ["file:src/main.rs", "file:README.md", "diff:src/lib.rs"])
    let read = browser.file.value
    await chk(
      run(browser) { $0.reveal(line: 3) }.document == doc("README.md", 3),
      browser.file.value == read,
      arun(browser) { await $0.close(doc("README.md", nil)) }.document == .diff(path: "src/lib.rs"),
      arun(browser) { await $0.close(other) }.document == .diff(path: "src/lib.rs"),
      run(browser) { $0.hideDocument() }.document == nil, browser.openDocuments.count == 1,
      arun(browser) { await $0.open(.diff(path: "README.md")) }.diff.failure?.kind == .notChanged)
    #if os(macOS)
      var (written, release): ([String], CheckedContinuation<Void, Never>?) = ([], nil)
      let gated = FileEditor(path: "a.txt", text: "one", lineEnding: .lf) { content, _ in
        written.append(content)
        if written.count == 1 { await withCheckedContinuation { release = $0 } }
        return .saved
      }
      (gated.autosaveDelay, gated.text, gated.autosaveDelay) = (nil, "two", .milliseconds(1))
      let firstSave = Task { await gated.save() }
      await chk(
        MainLoop.waitUntil(timeout: .seconds(5)) { release != nil },
        run(gated) { $0.text = "three" }.status == .saving,
        arun(firstSave) {
          release?.resume()
          await $0.value
        }.isCancelled == false,
        MainLoop.waitUntil(timeout: .seconds(5)) {
          written == ["two", "three"] && gated.status == .saved
        })
    #endif
  }
}

@Suite("File editing, comments, and review models") struct FileReviewModelTests {
  private func editor(
    _ src: SampleSrc, path: String = "notes.md", text: String, ending: LineEnding = .lf
  ) -> FileEditor {
    run(
      FileEditor(path: path, text: text, lineEnding: ending) { text, base throws(WSFail) in
        try await src.save(path, text: text, base: base)
      }
    ) { $0.autosaveDelay = nil }
  }
  @Test func editorSavesConflictsLineEndingsSpansAndSort() async throws {
    let src = run(SampleSrc()) { $0.savedTexts["notes.md"] = "one\n" }
    let edit = editor(src, text: "one\n")
    let delEdit = run(
      FileEditor(path: "del.txt", text: "old\n", lineEnding: .lf) { _, _ in .conflict(latest: nil) }
    ) { ($0.autosaveDelay, $0.text) = (nil, "mine\n") }
    src.savedTexts["win.txt"] = "a\r\nb\r\n"
    let crlf = editor(src, path: "win.txt", text: "a\r\nb\r\n", ending: .crlf)
    await chk(
      edit.status == .clean, run(edit) { $0.text = "two\n" }.status == .unsaved, edit.isDirty,
      arun(edit) { await $0.save() }.status == .saved, src.savedTexts["notes.md"] == "two\n",
      !edit.isDirty,
      arun(edit) {
        (src.failures["#save"], $0.text) = (WSFail(.forbidden, message: "Read-only"), "three\n")
        await $0.save()
      }.status == .failed("Read-only"), edit.isDirty,
      arun(edit) {
        (src.failures, src.savedTexts["notes.md"]) = ([:], "theirs\n")
        await $0.save()
      }.conflict == .init(latest: "theirs\n"), src.savedTexts["notes.md"] == "theirs\n",
      arun(edit) { await $0.save(force: true) }.conflict == nil,
      src.savedTexts["notes.md"] == "three\n",
      run(edit) {
        $0.text = "mine\n"
        $0.serverChanged("agent\n")
      }.conflict?.latest == "agent\n", run(edit) { $0.loadLatest() }.text == "agent\n",
      !edit.isDirty, run(edit) { $0.serverChanged("again\n") }.text == "again\n",
      edit.conflict == nil, arun(delEdit) { await $0.save() }.conflict == .init(latest: nil),
      run(delEdit) { $0.loadLatest() }.conflict == nil, delEdit.text == "old\n",
      crlf.text == "a\nb\n",
      arun(crlf) {
        $0.text = "a\nc\n"
        await $0.save()
      }.conflict == nil, src.savedTexts["win.txt"] == "a\r\nc\r\n")
    #if os(macOS)
      var autoWrites: [String] = []
      let autoEd = FileEditor(path: "a.txt", text: "a", lineEnding: .lf) { content, _ in
        _ = await (Task.yield(), autoWrites.append(content))
        return .saved
      }
      (autoEd.autosaveDelay, autoEd.text, autoEd.text) = (.milliseconds(1), "b", "c")
      _ = await MainLoop.waitUntil(timeout: .seconds(5)) { !autoWrites.isEmpty }
      #expect(autoWrites == ["c"])
    #endif
    let (txt, crlfTxt) = ("é one\ntwo three\nfour\n", "ab\ncd\nef")
    let now = Date(timeIntervalSince1970: 1_000)
    let oneRange = try #require(txt.range(of: "one"))
    let threeRange = try #require(txt.range(of: "three"))
    let span = try #require(
      FileTextSpan.selection(oneRange.lowerBound..<threeRange.upperBound, in: txt, path: "a.txt"))
    let line = try #require(FileTextSpan.line(2, in: "a\r\nbc\r\n", path: "w.txt"))
    let crlfRange = try #require(crlfTxt.range(of: "cd\ne"))
    let crlfSpan = try #require(
      FileTextSpan.selection(crlfRange, in: crlfTxt, path: "w.txt", crlf: true))
    let entries = [
      WorkspaceEntry(path: "c.rs", kind: .file, modifiedAt: now),
      .init(path: "a.txt", kind: .file, size: 10, modifiedAt: now.addingTimeInterval(-5)),
      ent("z", .directory), ent("b.md", .file, 30),
    ]
    chk(
      (span.start, span.end, span.reference) == (2, 15, "a.txt:1-2"),
      FileTextSpan.selection(try #require(txt.range(of: "\n")), in: txt, path: "a.txt") == nil,
      (line.start, line.end, line.text) == (3, 5, "bc"),
      (crlfSpan.start, crlfSpan.end, crlfSpan.text) == (4, 9, "cd\r\ne"),
      [
        (FileTreeSort.name, ["z", "a.txt", "b.md", "c.rs"]),
        (.size, ["z", "b.md", "a.txt", "c.rs"]), (.lastEdited, ["z", "c.rs", "a.txt", "b.md"]),
        (.type, ["z", "b.md", "c.rs", "a.txt"]),
      ].allSatisfy { $0.0.sorted(entries).map(\.path) == $0.1 })
  }
  @Test func commentsLifecycleMarksSaveDiscardAndClose() async throws {
    let (src, path) = (SampleSrc(), "src/main.rs")
    let browser = Browser(source: src)
    let list = { browser.comments[path]?.value ?? [] }
    await browser.open(.file(path: path, line: nil))
    try await browser.addComment(
      "Why?", on: try #require(FileTextSpan.line(2, in: Samples.mainText, path: path)))
    let firstID = try #require(list().first?.id)
    try await chk(
      arun(browser) {
        try await $0.updateComment(firstID, on: path, body: "Why not lib?")
        try await $0.updateComment(firstID, on: path, open: false)
      }.comments[path]?.value?.first?.body == "Why not lib?", list().first?.isOpen == false,
      arun(browser) { try await $0.updateComment(firstID, on: path, open: true) }.comments[path]?
        .value?.first?.isOpen == true)
    try await browser.addComment(
      "Linked", on: try #require(FileTextSpan.line(3, in: Samples.mainText, path: path)))
    let linkID = try #require(list().first { $0.body == "Linked" }?.id)
    try await browser.updateComment(linkID, on: path, open: false)
    await chk(
      arun(browser) { await $0.open(.file(path: path, line: nil), commentID: linkID) }
        .linkedCommentID == linkID, browser.document == .file(path: path, line: 3),
      arun(browser) { await $0.open(.file(path: path, line: 1)) }.linkedCommentID == nil)
    src.failures["#send"] = WSFail(.server, message: "Offline")
    await #expect(throws: WSFail.self) { try await browser.sendOpenComments(on: path) }
    try await chk(
      list().filter(\.isOpen).map(\.id) == [firstID],
      arun(browser) {
        src.failures["#send"] = nil
        try await $0.sendOpenComments(on: path)
      }.comments[path]?.value?.allSatisfy { !$0.isOpen } == true,
      src.requests.last { $0.hasPrefix("send-comments") } == "send-comments \(firstID)",
      arun(browser) { try await $0.deleteComment(firstID, on: path) }.comments[path] != nil,
      src.requests.contains("delete-comment \(firstID)"))
    func mkCmt(_ id: String, _ line: UInt64, _ rng: Range<UInt64>, open: Bool = true)
      -> FileCommentLine
    { mod(FileCommentLine(id: id, line: line, body: id, isOpen: open)) { $0.sourceRange = rng } }
    let (lines, one) = (["🙂one\r"[...], "two three"[...]], mkCmt("first", 1, 1..<9))
    let (two, sent) = (mkCmt("second", 2, 10..<15), mkCmt("sent", 2, 6..<9, open: false))
    let marks = SourceCommentMark.lines(lines, comments: [one, two, sent], selected: nil)
    let row = try #require(marks[1])
    let attr = mod(AttributedString("two three")) {
      SourceCommentMark.apply(row, to: &$0, selected: two.id)
    }
    let tabEd = try #require(browser.editors[path])
    (tabEd.autosaveDelay, tabEd.text) = (nil, "fn main() {}\n")
    let rev = tabEd.textRevision
    try await chk(
      marks[0] == [.init(id: "first", columns: 1..<4)],
      attr.runs.compactMap(\.link).compactMap { SourceCommentMark.comment(for: $0, in: row) } == [
        "first", "second",
      ], row == [.init(id: "first", columns: 0..<3), .init(id: "second", columns: 4..<9)],
      SourceCommentMark.lines(lines, comments: [sent], selected: sent.id)[1] == [
        .init(id: "sent", columns: 0..<3)
      ],
      ["other:0", "workspace-comment://0", "workspace-comment:2", "workspace-comment:0?line=2"]
        .allSatisfy {
          SourceCommentMark.comment(for: try #require(URL(string: $0)), in: row) == nil
        }, UnsavedFileEdits.paths.contains(path), browser.saveAll().isEmpty,
      src.savedTexts[path] == "fn main() {}\n",
      run(browser) {
        tabEd.text = "changed\n"
        $0.discardAll()
      }.editors[path]?.text == "fn main() {}\n", tabEd.textRevision == rev + 1,
      arun(browser) { _ in
        (tabEd.text, src.failures["#save"]) = (
          "failing\n", WSFail(.forbidden, message: "Read-only")
        )
      }.saveAll() == [path],
      arun(browser) { await $0.close(.file(path: path, line: nil)) }.pendingClose
        == .file(path: path, line: nil), browser.unsavedPaths == [path],
      arun(browser) { await $0.finishPendingClose(saving: false) }.openDocuments.isEmpty,
      browser.editors[path] == nil,
      arun(browser) { await $0.open(.file(path: "assets/logo.png", line: nil)) }.editors[
        "assets/logo.png"] == nil)
  }
  #if os(macOS)
    @Test func htmlBridgeMessagesSpansAndExistingComments() {
      let sel = HTMLBridgeMessage.selection(.init(text: "Aurora Sync", occurrence: 1))
      let html = "<h1>Title</h1>\n<p>Hello\n  world</p>\n"
      let span = FileTextSpan.html("Hello world", range: 18..<31, in: html, path: "site/a.html")
      let miss = FileTextSpan.html("gone", range: nil, in: html, path: "site/a.html")
      func occ(_ id: String, _ anchor: String, _ idx: Int, open: Bool = true) -> FileCommentLine {
        mod(RevFix.comment(id, anchor: anchor, isOpen: open)) { $0.htmlOccurrence = idx }
      }
      let rev = HTMLPreviewReview(
        path: "a.html",
        review: RevFix.context(comments: [
          occ("c1", "Aurora  Sync", 0), occ("c2", "Aurora Sync", 1),
          occ("c3", "Sent text", 0, open: false),
        ]), source: SampleSrc(), isDirty: false, selectedCommentID: .constant("c3"),
        comment: { _ in }, show: { _ in })
      chk(
        [
          (["type": "ready"] as [String: Any], HTMLBridgeMessage.ready),
          (["type": "selection", "text": " \n "], nil),
          (["type": "selection", "text": "Aurora Sync", "occ": 1], sel),
          (["type": "commentClick", "id": "c1"], .commentClick("c1")),
          (["type": "commentClick", "id": ""], nil),
          (["type": "selectionCleared"], .selectionCleared),
          (["type": "zoom", "action": "in"], .zoom(.zoomIn)),
          (["type": "zoom", "action": "bad"], nil),
        ].allSatisfy { HTMLBridgeMessage.parse($0.0) == $0.1 },
        (span.start, span.end, span.firstLine, span.lastLine) == (18, 31, 2, 3),
        (miss.start, miss.firstLine) == (0, 1), rev.marks.map(\.id) == ["c1", "c2", "c3"],
        rev.existingComment(on: .init(text: "Aurora\nSync", occurrence: 1))?.id == "c2",
        rev.existingComment(on: .init(text: "Sent text", occurrence: 0)) == nil)
    }
  #endif
}
