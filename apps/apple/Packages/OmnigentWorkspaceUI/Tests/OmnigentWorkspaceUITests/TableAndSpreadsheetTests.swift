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
      ),
      ("xl/worksheets/sheet1.xml", sheet),
    ]
    if let styles { parts.append(("xl/styles.xml", Array(styles.utf8))) }
    var locals: [UInt8] = []
    var cdir: [UInt8] = []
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

@Suite("Data tables and spreadsheets", .serialized)
struct TableAndSpreadsheetTests {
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
    var qry = DataTableQuery()
    for (col, exp) in [(1, [2, 0, 3, 1]), (1, [3, 0, 2, 1]), (1, all), (0, [1, 0, 3, 2])] {
      qry.cycleSort(col)
      #expect(qry.rows(of: tbl) == exp)
    }
    for asc in [false, true] { qry.request(.init(column: 0, ascending: asc)) }
    #expect(qry.sort == nil)
    for _ in 0..<2 { qry.addFilter(0) }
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
    let qTbl = DataTablePreview(
      columns: [], rows: [["a", "b\tc", "say \"hi\"", "x\ny"]], totalRows: 1, totalColumns: 4)
    let baseSummary = tbl.summary == "4 rows \u{00B7} 2 columns" && tbl.omissionNote == nil
    let longSummary =
      long.summary == "5,000 rows \u{00B7} 600 columns \u{00B7} windows-1252"
      && long.omissionNote?.contains("first 4 of 5,000 rows") == true
    long.truncated = true
    var find = DataTableFind()
    func runFind(_ txt: String, _ rows: [Int] = all) -> String? {
      find.text = txt
      find.search(tbl, rows: rows)
      return find.status
    }
    let find1 = runFind("LE") == "1 of 2" && find.matches.map(\.row) == [0, 3]
    find.step(forward: true)
    let find2 = find.currentMatch == .init(row: 3, column: 0)
    for fwd in [true, false] { find.step(forward: fwd) }
    let find3 =
      find.status == "2 of 2" && runFind("LE", [3, 2, 1, 0]) == "1 of 2"
      && find.currentMatch == .init(row: 3, column: 0) && runFind("zoé") == "1 of 1"
      && find.matches == [.init(row: 2, column: 0)] && runFind("nowhere") == "Not found"
    find.close()
    #expect(
      baseSummary && longSummary && long.summary.hasPrefix("At least 5,000 rows")
        && qTbl.rowText(0) == "a\t\"b\tc\"\t\"say \"\"hi\"\"\"\t\"x\ny\""
        && qTbl.rowText(3).isEmpty && qTbl.cell(0, 9).isEmpty && find1 && find2 && find3
        && find.matches.isEmpty && !find.isShown)
    #if os(macOS)
      let win = Win(DataTableView(table: tbl).makeView(), width: 760, height: 420)
      defer { win.close() }
      try win.view(WorkspaceMenuButton.self, id: "workspace.table.add-filter").commands().first?
        .perform()
      win.settle()
      try win.type("lee")
      win.settle()
      let grid = try win.view(DataGridTable.self)
      let filtered = grid.numberOfRows == 2
      grid.delegate?.tableView?(grid, didClick: try #require(grid.tableColumns.last))
      let matchingShown = try win.shows("2 matching")
      let remBtn = win.allViews.compactMap { $0 as? WorkspaceButton }.first {
        $0.accessibilityLabel() == "Remove the filter on name"
      }
      try #require(remBtn).performClick(nil)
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
      seg.choose?(1)
      bookWin.settle()
      let emptyShown = try bookWin.shows("Empty Sheet")
      try bookWin.button(id: "workspace.spreadsheet.download").performClick(nil)
      seg.choose?(0)
      bookWin.settle()
      let zoeShown = try bookWin.shows("Zoe")
      #expect(
        filtered && matchingShown && grid.numberOfRows == 4 && emptyShown && saved && zoeShown)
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
      #expect(
        tbl.columns.map(\.name) == cols && tbl.rows == salesRows
          && tbl.summary == "3 rows \u{00B7} 7 columns \u{00B7} Parquet")
    }
    let (had, leg, bin, rows, wide, rep) = (
      try Self.parq("hadoop-lz4"), try Self.parq("legacy-levels"), try Self.parq("binary"),
      try Self.parq("rows2500"), try Self.parq("wide520"), try Self.parq("repeated-list")
    )
    let (cell, mixed) = (
      try #require(rep.rows.first?.first), try Self.parq("list-and-id", max: 1_000_000)
    )
    let skip = ParquetText.skippedNested
    var cur = ParquetCursor([0x05, 0x39, 0x77, 0xAA][...])
    let levels = try ParquetEncodings.bitPackedLevels(&cur, maximum: 7, count: 8)
    let readParq = {
      SpreadsheetReader.read($0, format: .parquet, truncated: false, makeTable: Fix.table)
    }
    let lzoRes = readParq(Data(try Fix.bytes("counts-raw.lzo.parquet")))
    let rawText = Array("hello world".utf8)
    let lz4: [UInt8] = [0xB0] + rawText
    let lz4Out = try Decompression.hadoopLZ4(lz4[...], size: 11)
    let mar = SpreadsheetText.days(year: 2026, month: 3, day: 1) * SpreadsheetText.dayMillis
    let nested = ParquetValue.object([
      .init(name: "a", value: .list([.number(1), .null, .text("x")])),
      .init(name: "b", value: .object([.init(name: "c", value: .bool(true))])),
      .init(name: "skipped", value: .missing),
    ])
    let cellsOK = [
      (ParquetValue.date(millis: nil), false, "(out-of-range date)"),
      (.date(mar), true, "2026-03-01"), (.date(mar + 45_000_000), false, "2026-03-01T12:30:00Z"),
      (.bigInt(12), false, "12"),
      (.object([.init(name: "a", value: .bigInt(1))]), false, "{\"a\":\"1\"}"),
      (nested, false, "{\"a\":[1,null,\"x\"],\"b\":{\"c\":true}}"),
      (.list([.date(mar), .bytes(3)]), false, "[\"2026-03-01T00:00:00.000Z\",\"(3 bytes)\"]"),
    ].allSatisfy { ParquetText.cell($0.0, isDate: $0.1) == $0.2 }
    #expect(
      had.columns.map(\.name) == ["c0", "c1", "v11"] && had.rows.count == 4
        && had.rows[0] == ["1593604800", "(3 bytes)", "42"]
        && leg.rows.map(\.first) == [
          "", "[]", "[10,null,20]", "[30]", "[null]", "[]", "[40,50]", "", "[60]",
        ] && bin.columns.map(\.name) == ["blob", "name"] && bin.rows == [["(3 bytes)", "café"]]
        && rows.rows.count == 1_000 && rows.rows.last == ["999", "row 999"]
        && rows.totalRows == 2_500 && wide.columns.count == 500
        && wide.columns.last?.name == "c499" && wide.totalColumns == 520
        && wide.rows.first?.last == "499" && rep.rows.count == 1 && rep.totalRows == 1_000
        && cell.hasSuffix("\u{2026}") && cell.utf16.count <= DataTablePreview.maxChars + 1
        && mixed.rows.count == 1_000 && mixed.columns.map(\.name) == ["id", "l"]
        && Array(mixed.rows.prefix(2)) == [["0", skip], ["1", skip]] && levels == Array(0...7)
        && Array(cur.rest) == [0xAA]
        && lzoRes
          == .unreadable(
            "This file is compressed with LZO, which the preview can't read yet. Download it to open it."
          )
        && readParq(Data("not parquet".utf8))
          == .unreadable("This file isn't a readable Parquet file.")
        && lz4Out == rawText
        && ParquetReader.readableCodecs.isSuperset(of: [4, 5, 7]) && cellsOK
        && ParquetText.cell(
          .list([.text("abc"), .text("abc"), .text("abc")]), isDate: false, limit: 8)
          == "[\"abc\",\"\u{2026}"
    )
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
    let sheetXml: (String) -> String = {
      "<worksheet xmlns=\"\(Fix.mainNS)\"><sheetData>\($0)</sheetData></worksheet>"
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
      #expect(res.first?.message == nil && res.first?.table?.rows == [["café, crème"]])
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
      #expect(
        sheet.message == nil && sheet.table?.rows == rows && (name == nil || sheet.name == name)
          && (cols.isEmpty || sheet.table?.columns.map(\.name) == cols))
    }
    for file in ["renamed-strings", "renamed-styles", "parent-relative-sheet"] {
      let sheet = try #require(try Fix.workbook(file).first)
      #expect(
        sheet.name == "Orders" && sheet.table?.columns.map(\.name) == ["item", "when"]
          && sheet.message == nil && sheet.table?.rows == [["pens", "2026-03-01"]])
    }
    let (wide, shared) = (
      try #require(try Fix.workbook("wide520").first?.table),
      try #require(try Fix.workbook("shared-repeated").first?.table)
    )
    let (under, tight, sparse, reloc, stored) = (
      try Fix.workbook("understated"), try Fix.workbook("budget", maxBytes: 20_500),
      try Fix.workbook("sparse-sheets", budget: .init(cells: 250, chars: 1_000_000)),
      try Fix.workbook("relocated-workbook"), try Fix.workbook("ascii-stored")
    )
    let readXlsx: (Data, Bool) -> SpreadsheetPreview = {
      SpreadsheetReader.read($0, format: .xlsx, truncated: $1, makeTable: Fix.table)
    }
    let (limit, damaged) = (
      WorkbookReader.pastWorkbookLimit, readXlsx(Data(try Fix.bytes("damaged.xlsx")), false)
    )
    let badZipOK =
      if case .unreadable(let msg) = readXlsx(Data("not a zip".utf8), false) {
        msg.hasPrefix("This file isn't a readable Excel workbook.")
      } else { false }
    #expect(
      sheets.map(\.name) == ["Sales", "Notes", "Empty"] && sheets[2].table == nil
        && sales.columns.map(\.name) == ["region", "units", "revenue", "closed", "won", "column 6"]
        && sales.rows == expRows
        && sales.summary == "3 rows \u{00B7} 6 columns \u{00B7} Excel workbook"
        && sheets[1].table?.rows == [["café, crème"], ["line one\nline two"]]
        && styled.first?.table?.rows == [["2025-01-01"], ["2025-01-01"]]
        && wide.columns.count == 500 && wide.totalColumns == 520 && wide.totalRows == 2
        && shared.rows.count == 62 && shared.totalRows == 1_000
        && under.allSatisfy { $0.table == nil && $0.message == WorkbookReader.tooLargeSheet }
        && tight.map(\.table?.rows) == [[["pens"]], nil, [["pens"]]]
        && tight.map(\.message) == [nil, WorkbookReader.tooLargeSheet, nil]
        && sparse.map(\.table?.rows.count) == [9, 9, nil, nil]
        && sparse[0].table?.columns.count == 10
        && sparse.map(\.message) == [nil, nil, limit, limit]
        && reloc.map(\.name) == ["Orders", "Linked"] && reloc[1].table == nil
        && stored.contains { $0.table != nil } && badZipOK
        && damaged == .unreadable("This Excel workbook is damaged.")
        && readXlsx(Data(), true)
          == .unreadable(
            "This file is larger than the preview limit, so it can't be read here. Download it to open it."
          )
    )
  }
  @Test func spreadsheetValuesPathsAndCodecs() throws {
    let eFmt: (ExcelElapsedFormat.Unit, Bool) -> ExcelElapsedFormat = {
      .init(unit: $0, showsSeconds: $1)
    }
    let (hrs, hrsMin, minSec, sec) = (
      eFmt(.hours, true), eFmt(.hours, false), eFmt(.minutes, true), eFmt(.seconds, true)
    )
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
    let (inflated, gunzipped, unsnapped, hyb, delta) = (
      try Decompression.inflate(deflated[...], limit: text.count),
      try Decompression.gunzip(gzip[...], limit: text.count),
      try Snappy.decompress(snappy[...], limit: 12),
      try ParquetEncodings.hybrid(hybrid[...], bitWidth: 3, count: 13),
      try ParquetEncodings.deltaBinaryPacked(&cur)
    )
    #expect(
      [
        (45_658.0, false, "2025-01-01"), (45_658.5, false, "2025-01-01 12:00:00"),
        (0.25, false, "06:00:00"), (1, false, "1900-01-01"), (60, false, "1900-02-29"),
        (59.999999, false, "1900-02-29 00:00:00"), (61, false, "1900-03-01"),
        (0, true, "1904-01-01"), (0.5, true, "1904-01-01 12:00:00"),
        (2_958_465, false, "9999-12-31"), (2_958_465, true, "2958465"), (-1, false, "-1"),
        (2_958_465.99999999, false, "2958465.99999999"),
      ].allSatisfy { ExcelValues.serialText($0.0, date1904: $0.1) == $0.2 }
        && ["hh:mm", "h:mm AM/PM", "[h]:mm:ss", "e h:mm", "yyyy-mm-dd hh:mm"].map(
          ExcelValues.isTimeFormat) == [true, true, false, false, false]
        && ["yyyy-mm-dd", "[$-409]mmm d, yyyy", "[h]:mm", "0.00%", "\"m\"0", "General"].map(
          ExcelValues.isDateFormat) == [true, true, true, false, false, false]
        && ["[h]:mm:ss", "[h]:mm", "[mm]:ss", "[ss]", "h:mm", "\"[h]\" mm"].map(
          ExcelValues.elapsedFormat) == [hrs, hrsMin, minSec, sec, nil, nil]
        && [
          (1.5, hrs, "36:00:00"), (1.5, hrsMin, "36:00"), (1.5, minSec, "2160:00"),
          (1.5, sec, "129600"), (-0.5, hrs, "-12:00:00"),
        ].allSatisfy { ExcelValues.elapsedText($0.0, format: $0.1) == $0.2 }
        && [
          (1.0, "1"), (-0.0, "0"), (1234.5, "1234.5"), (1e21, "1e+21"), (1e-7, "1e-7"),
          (0.000_001, "0.000001"),
        ].allSatisfy { SpreadsheetText.number($0.0) == $0.1 }
        && SpreadsheetText.excelNumber("0.30000000000000004") == "0.3"
        && SpreadsheetText.excelNumber("12abc") == "12abc"
        && [
          ("xl/workbook.xml", "worksheets/sheet1.xml", "xl/worksheets/sheet1.xml" as String?),
          ("xl/workbook.xml", "../xl/worksheets/./sheet1.xml", "xl/worksheets/sheet1.xml"),
          ("xl/workbook.xml", "/xl/styles.xml", "xl/styles.xml"),
          ("", "xl/workbook.xml", "xl/workbook.xml"),
          ("xl/workbook.xml", "../../outside.xml", nil),
        ].allSatisfy { PackagePaths.resolve($0.0, $0.1) == $0.2 }
        && PackagePaths.relationships(of: "xl/workbook.xml") == "xl/_rels/workbook.xml.rels"
        && PackagePaths.relationships(of: "") == "_rels/.rels" && inflated == text
        && gunzipped == text && unsnapped == Array("abcdabcdabcd".utf8)
        && hyb == [3, 3, 3, 3, 3, 0, 1, 2, 3, 4, 5, 6, 7] && delta == [7, 9, 11, 13, 15])
    #expect(throws: DecompressionFailure.tooLarge) {
      try Decompression.inflate(deflated[...], limit: text.count - 1)
    }
    #expect(throws: DecompressionFailure.malformed) {
      try Decompression.gunzip([1, 2, 3][...], limit: 10)
    }
    #expect(throws: Snappy.Malformed.self) { try Snappy.decompress(snappy[...], limit: 11) }
  }
}
