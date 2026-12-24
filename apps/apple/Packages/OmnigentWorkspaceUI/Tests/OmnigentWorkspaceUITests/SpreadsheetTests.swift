import Compression
import Foundation
import OmnigentCoreFFI
@testable import OmnigentWorkspaceUI
import Testing

// MARK: - Fixtures

/// The web's spreadsheet fixtures (`web/src/shell/__fixtures__`), written by openpyxl and
/// pyarrow or built by hand, so both readers are checked against the same files.
nonisolated enum SpreadsheetFixtures {
  static let directory = URL(filePath: #filePath)
    .deletingLastPathComponent()  // this file
    .deletingLastPathComponent()  // OmnigentWorkspaceUITests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // OmnigentWorkspaceUI
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // apple
    .deletingLastPathComponent()  // apps
    .appending(path: "web/src/shell/__fixtures__")

  static func bytes(_ name: String) throws -> [UInt8] {
    [UInt8](try Data(contentsOf: directory.appending(path: name)))
  }

  /// A table as the core builds one from records, without its types and ranks: names
  /// labeled, rows padded to the widest, at most 500 columns.
  static func table(_ records: SpreadsheetRecords) -> DataTablePreview? {
    guard let header = records.records.first else { return nil }
    let rows = Array(records.records.dropFirst())
    let width = min(500, rows.map(\.count).reduce(header.count, max))
    let columns = (0..<width).map { index in
      let name = index < header.count ? header[index] : ""
      return DataTableColumn(
        id: index,
        name: name.trimmingCharacters(in: .whitespaces).isEmpty
          ? "column \(index + 1)" : name, type: .text, ranks: [])
    }
    let padded = rows.map { row in
      Array(row.prefix(width)) + Array(repeating: "", count: max(0, width - row.count))
    }
    return DataTablePreview(
      columns: columns, rows: padded, totalRows: records.totalRows,
      totalColumns: max(records.totalColumns, width), format: records.description,
      textCut: records.textCut)
  }

  /// The sheets of the workbook fixture `name`, read with the test table builder.
  static func workbook(
    _ name: String, maxBytes: Int = WorkbookArchive.maxWorkbookBytes,
    tableBudget: WorkbookTableBudget = WorkbookTableBudget()
  ) throws -> [SpreadsheetSheet] {
    try WorkbookReader.read(
      try bytes(name), maxBytes: maxBytes, tableBudget: tableBudget
    ) { table($0) }
  }

  /// A stored (uncompressed) zip of `parts`, with the header fields the reader uses.
  static func storedZip(_ parts: [(name: String, data: [UInt8])]) -> [UInt8] {
    var locals: [UInt8] = []
    var directory: [UInt8] = []
    for part in parts {
      let name = Array(part.name.utf8)
      var local = little(0x0403_4B50, 4) + Array(repeating: 0, count: 26)
      local.replaceSubrange(18..<22, with: little(part.data.count, 4))
      local.replaceSubrange(22..<26, with: little(part.data.count, 4))
      local.replaceSubrange(26..<28, with: little(name.count, 2))
      var central = little(0x0201_4B50, 4) + Array(repeating: 0, count: 42)
      central.replaceSubrange(20..<24, with: little(part.data.count, 4))
      central.replaceSubrange(24..<28, with: little(part.data.count, 4))
      central.replaceSubrange(28..<30, with: little(name.count, 2))
      central.replaceSubrange(42..<46, with: little(locals.count, 4))
      directory += central + name
      locals += local + name + part.data
    }
    var end = little(0x0605_4B50, 4) + Array(repeating: 0, count: 18)
    end.replaceSubrange(8..<10, with: little(parts.count, 2))
    end.replaceSubrange(10..<12, with: little(parts.count, 2))
    end.replaceSubrange(12..<16, with: little(directory.count, 4))
    end.replaceSubrange(16..<20, with: little(locals.count, 4))
    return locals + directory + end
  }

  /// A workbook whose one sheet, `S1`, is `sheet`.
  static func workbook(sheet: [UInt8]) -> [UInt8] {
    let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    let relationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    let workbook =
      "<workbook xmlns=\"\(main)\" xmlns:r=\"\(relationships)\"><sheets>"
      + "<sheet name=\"S1\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>"
    let rels =
      "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
      + "<Relationship Id=\"rId1\" Type=\"\(relationships)/worksheet\" "
      + "Target=\"worksheets/sheet1.xml\"/></Relationships>"
    return storedZip([
      ("xl/workbook.xml", Array(workbook.utf8)),
      ("xl/_rels/workbook.xml.rels", Array(rels.utf8)),
      ("xl/worksheets/sheet1.xml", sheet),
    ])
  }

  /// A worksheet of inline-text cells, one row per entry of `rows`.
  static func worksheet(_ rows: [[String]], declaration: String = "") -> String {
    let cells = rows.map { row in
      "<row>"
        + row.map { "<c t=\"inlineStr\"><is><t>\($0)</t></is></c>" }.joined() + "</row>"
    }
    return declaration
      + "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
      + "<sheetData>\(cells.joined())</sheetData></worksheet>"
  }

  private static func little(_ value: Int, _ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
  }
}

// MARK: - Parquet

/// Parquet files read for the table preview, against the web's `parquet.test.ts` fixtures.
@Suite("Parquet preview")
struct SpreadsheetParquetTests {
  private typealias Fixtures = SpreadsheetFixtures

  private static func table(_ name: String, maxValues: Int = ParquetReader.maxValues) throws
    -> DataTablePreview?
  {
    try ParquetReader.read(try Fixtures.bytes(name), maxValues: maxValues).flatMap(Fixtures.table)
  }

  @Test(
    "Snappy, Zstandard, Brotli and LZ4_RAW files preserve schema, cells and summary",
    arguments: [
      "sales.snappy.parquet", "sales.zstd.parquet", "sales.brotli.parquet", "sales.lz4.parquet",
    ])
  func sales(filename: String) throws {
    let table = try #require(try Self.table(filename))
    #expect(
      table.columns.map(\.name) == [
        "region", "units", "revenue", "closed", "seen_at", "won", "tags",
      ])
    #expect(
      table.rows == [
        ["West", "10", "1234.5", "2026-03-01", "2026-03-01T12:00:00Z", "true", "[\"a\",\"b\"]"],
        ["East", "2", "99.95", "2026-01-15", "", "false", "[]"],
        ["North", "", "0.5", "", "2026-02-01T08:05:00Z", "true", ""],
      ])
    #expect(table.summary == "3 rows \u{00B7} 7 columns \u{00B7} Parquet")
  }

  @Test("Hadoop-framed LZ4 from the Apache parquet-testing corpus preserves every row")
  func hadoopLZ4() throws {
    // apache/parquet-testing data/hadoop_lz4_compressed.parquet, written by parquet-mr.
    let table = try #require(try Self.table("hadoop-lz4.parquet"))
    #expect(table.columns.map(\.name) == ["c0", "c1", "v11"])
    #expect(
      table.rows == [
        ["1593604800", "(3 bytes)", "42"], ["1593604800", "(3 bytes)", "7.7"],
        ["1593604801", "(3 bytes)", "42.125"], ["1593604801", "(3 bytes)", "7.7"],
      ])
  }

  @Test(
    "v1 pages independently encode repeated and optional levels, including lists split across pages"
  )
  func legacyLevels() throws {
    // The three pages use BIT_PACKED/RLE, RLE/BIT_PACKED, then BIT_PACKED for both level streams.
    let table = try #require(try Self.table("legacy-levels.parquet"))
    #expect(table.columns.map(\.name) == ["items"])
    #expect(
      table.rows.map { $0.first } == [
        "", "[]", "[10,null,20]", "[30]", "[null]", "[]", "[40,50]", "", "[60]",
      ])
  }

  @Test(
    "legacy levels follow the format's three-bit example and reject truncated or impossible levels")
  func legacyBitOrder() throws {
    var cursor = ParquetCursor([0x05, 0x39, 0x77, 0xAA][...])
    #expect(try ParquetEncodings.bitPackedLevels(&cursor, maximum: 7, count: 8) == Array(0...7))
    #expect(Array(cursor.rest) == [0xAA])
    var short = ParquetCursor([0x05, 0x39][...])
    #expect(throws: ParquetMalformed.self) {
      try ParquetEncodings.bitPackedLevels(&short, maximum: 7, count: 6)
    }
    var invalid = ParquetCursor([0xC0][...])
    #expect(throws: ParquetMalformed.self) {
      try ParquetEncodings.bitPackedLevels(&invalid, maximum: 2, count: 1)
    }
  }

  @Test("binary columns show their size while annotated strings decode")
  func binary() throws {
    let table = try #require(try Self.table("binary.parquet"))
    #expect(table.columns.map(\.name) == ["blob", "name"])
    #expect(table.rows == [["(3 bytes)", "café"]])
  }

  @Test("the first rows are kept and all of them counted from the footer")
  func rows() throws {
    let table = try #require(try Self.table("rows2500.parquet"))
    #expect(table.rows.count == 1000)
    #expect(table.rows.last == ["999", "row 999"])
    #expect(table.totalRows == 2500)
  }

  @Test("the first 500 columns of a wider file show, every column counted")
  func wide() throws {
    let table = try #require(try Self.table("wide520.parquet"))
    #expect(table.columns.count == 500)
    #expect(table.columns.last?.name == "c499")
    #expect(table.totalColumns == 520)
    #expect(table.rows.first?.last == "499")
  }

  @Test("nested text is built only as far as the table can keep it")
  func repeatedList() throws {
    let table = try #require(try Self.table("repeated-list.parquet"))
    #expect(table.rows.count == 1, "the row past the budget is the last one built")
    let cell = try #require(table.rows.first?.first)
    #expect(cell.hasSuffix("\u{2026}"))
    #expect(cell.utf16.count <= DataTablePreview.maxChars + 1)
    #expect(table.totalRows == 1000)
  }

  @Test("whole flat chunks count against the value limit before any is read")
  func valueLimit() throws {
    #expect(throws: SpreadsheetFailure.self) {
      try ParquetReader.read(try Fixtures.bytes("flat-one-group.parquet"), maxValues: 50_000)
    }
  }

  @Test("nested columns past the value limit show a placeholder while flat columns fill in")
  func skippedNested() throws {
    let listOnly = try #require(try Self.table("repeated-list.parquet", maxValues: 1_000_000))
    #expect(listOnly.rows.count == 1000)
    #expect(Set(listOnly.rows.map { $0.joined() }) == [ParquetText.skippedNested])
    let mixed = try #require(try Self.table("list-and-id.parquet", maxValues: 1_000_000))
    #expect(mixed.columns.map(\.name) == ["id", "l"])
    #expect(mixed.rows.count == 1000)
    #expect(
      Array(mixed.rows.prefix(3)) == [
        ["0", ParquetText.skippedNested], ["1", ParquetText.skippedNested],
        ["2", ParquetText.skippedNested],
      ])
  }

  @Test("damaged Zstandard frames fail without using the declared frame size for allocation")
  func malformedZstandard() {
    let partial: [UInt8] = [0x28, 0xB5, 0x2F, 0xFD]
    #expect(throws: DecompressionFailure.self) {
      try Decompression.zstandard(partial[...], size: 64)
    }
  }

  @Test("standalone previews name LZO when the host supplies no decoder")
  func missingLZO() throws {
    let result = SpreadsheetReader.read(
      Data(try Fixtures.bytes("counts-raw.lzo.parquet")), format: .parquet, truncated: false,
      makeTable: Fixtures.table)
    #expect(
      result
        == .unreadable(
          "This file is compressed with LZO, which the preview can't read yet. Download it to open it."
        ))
  }

  @Test("a file that isn't Parquet says so")
  func unreadable() {
    let other = SpreadsheetReader.read(
      Data("not parquet at all".utf8), format: .parquet, truncated: false
    ) { Fixtures.table($0) }
    #expect(other == .unreadable("This file isn't a readable Parquet file."))
  }

  @Test("Brotli and LZ4 pages decode, LZ4 in Hadoop's frames or as one raw block")
  func blockCodecs() throws {
    let text = Array("hello world".utf8)
    // One uncompressed Brotli meta-block of 11 bytes, then the empty last one.
    let brotli: [UInt8] = [0xA0, 0x00, 0x10] + text + [0x03]
    #expect(try Decompression.decode(brotli[...], size: 11, format: .brotli) == text)
    // A raw LZ4 block of 11 literals.
    let lz4: [UInt8] = [0xB0] + text
    #expect(try Decompression.decode(lz4[...], size: 11, format: .lz4) == text)
    #expect(try Decompression.hadoopLZ4(([0, 0, 0, 11, 0, 0, 0, 12] + lz4)[...], size: 11) == text)
    #expect(try Decompression.hadoopLZ4(lz4[...], size: 11) == text, "older writers' raw block")
    #expect(throws: DecompressionFailure.self) {
      try Decompression.decode(lz4[...], size: 12, format: .lz4)
    }
    #expect(throws: DecompressionFailure.self) {
      try Decompression.decode(lz4[...], size: 10, format: .lz4)
    }
    #expect(ParquetReader.readableCodecs.isSuperset(of: [4, 5, 7]))
  }

  @Test("values show as the web shows them")
  func cellText() {
    let march = SpreadsheetText.days(year: 2026, month: 3, day: 1) * SpreadsheetText.dayMillis
    #expect(ParquetText.cell(.date(millis: nil), isDate: false) == "(out-of-range date)")
    #expect(ParquetText.cell(.date(march), isDate: true) == "2026-03-01")
    #expect(ParquetText.cell(.date(march + 45_000_000), isDate: false) == "2026-03-01T12:30:00Z")
    #expect(ParquetText.cell(.bigInt(12), isDate: false) == "12")
    let object = ParquetValue.object([ParquetField(name: "a", value: .bigInt(1))])
    #expect(ParquetText.cell(object, isDate: false) == "{\"a\":\"1\"}")
    let nested = ParquetValue.object([
      ParquetField(name: "a", value: .list([.number(1), .null, .text("x")])),
      ParquetField(name: "b", value: .object([ParquetField(name: "c", value: .bool(true))])),
      ParquetField(name: "skipped", value: .missing),
    ])
    #expect(ParquetText.cell(nested, isDate: false) == "{\"a\":[1,null,\"x\"],\"b\":{\"c\":true}}")
    let list = ParquetValue.list([.date(march), .bytes(3)])
    #expect(ParquetText.cell(list, isDate: false) == "[\"2026-03-01T00:00:00.000Z\",\"(3 bytes)\"]")
    let long = ParquetValue.list([.text("abc"), .text("abc"), .text("abc")])
    #expect(ParquetText.cell(long, isDate: false, limit: 8) == "[\"abc\",\"\u{2026}")
  }
}

// MARK: - Workbook

/// Excel workbooks read for the table preview, against the web's `xlsx.test.ts` fixtures.
@Suite("Excel workbook preview")
struct SpreadsheetWorkbookTests {
  private typealias Fixtures = SpreadsheetFixtures

  @Test("every visible sheet reads in order, with numbers, dates, booleans and formulas")
  func sales() throws {
    let sheets = try Fixtures.workbook("sales.xlsx")
    #expect(sheets.map(\.name) == ["Sales", "Notes", "Empty"], "the hidden sheet is skipped")
    #expect(sheets[2].table == nil)
    let sales = try #require(sheets[0].table)
    #expect(
      sales.columns.map(\.name) == ["region", "units", "revenue", "closed", "won", "column 6"])
    #expect(
      sales.rows == [
        ["West", "10", "1234.5", "2026-03-01", "TRUE", "=B2*2"],
        ["East", "2", "99.95", "2026-01-15 09:30:00", "FALSE", ""],
        ["North", "", "0.5", "", "TRUE", ""],
      ])
    #expect(sales.totalRows == 3)
    #expect(sales.summary == "3 rows \u{00B7} 6 columns \u{00B7} Excel workbook")
    #expect(sheets[1].table?.rows == [["café, crème"], ["line one\nline two"]])
  }

  @Test("a cell without a style index takes the first cell format")
  func defaultStyle() throws {
    let sheet = Array(
      """
      <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>
      <row><c t="inlineStr"><is><t>date</t></is></c></row>
      <row><c><v>45658</v></c></row><row><c s="0"><v>45658</v></c></row>
      </sheetData></worksheet>
      """.utf8)
    let styles =
      "<styleSheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
      + "<cellXfs count=\"1\"><xf numFmtId=\"14\"/></cellXfs></styleSheet>"
    var parts = try Self.parts(Fixtures.workbook(sheet: sheet))
    parts.append(("xl/styles.xml", Array(styles.utf8)))
    let sheets = try WorkbookReader.read(Fixtures.storedZip(parts)) { Fixtures.table($0) }
    #expect(sheets.first?.table?.rows == [["2025-01-01"], ["2025-01-01"]])
  }

  @Test("XML with a namespace prefix, as the Open XML SDK writes it, reads too")
  func prefixed() throws {
    let report = try #require(try Fixtures.workbook("prefixed.xlsx").first)
    #expect(report.name == "Report")
    #expect(report.table?.columns.map(\.name) == ["item", "count"])
    #expect(report.table?.rows == [["pens", "12"]])
  }

  @Test(
    "a worksheet in UTF-16, or ASCII declared as UTF-16, reads",
    arguments: [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf16, .utf8])
  func encodings(encoding: String.Encoding) throws {
    let xml = Fixtures.worksheet(
      [["item"], ["café, crème"]], declaration: "<?xml version=\"1.0\" encoding=\"UTF-16\"?>")
    let bytes = try #require(xml.data(using: encoding))
    let sheets = try WorkbookReader.read(Fixtures.workbook(sheet: [UInt8](bytes))) {
      Fixtures.table($0)
    }
    #expect(sheets.first?.message == nil)
    #expect(sheets.first?.table?.rows == [["café, crème"]])
  }

  @Test("the first 500 columns of a wider sheet show, every column and row counted")
  func wide() throws {
    let wide = try #require(try Fixtures.workbook("wide520.xlsx").first?.table)
    #expect(wide.columns.count == 500)
    #expect(wide.totalColumns == 520)
    #expect(wide.totalRows == 2)
  }

  @Test("a damaged workbook, or a file that isn't one, says so")
  func unreadable() throws {
    let damaged = SpreadsheetReader.read(
      Data(try Fixtures.bytes("damaged.xlsx")), format: .xlsx, truncated: false
    ) { Fixtures.table($0) }
    #expect(damaged == .unreadable("This Excel workbook is damaged."))
    let other = SpreadsheetReader.read(Data("not a zip".utf8), format: .xlsx, truncated: false) {
      Fixtures.table($0)
    }
    guard case .unreadable(let message) = other else {
      Issue.record("a file that isn't a zip reads as \(other)")
      return
    }
    #expect(message.hasPrefix("This file isn't a readable Excel workbook."))
    let cut = SpreadsheetReader.read(Data(), format: .xlsx, truncated: true) { Fixtures.table($0) }
    #expect(
      cut
        == .unreadable(
          "This file is larger than the preview limit, so it can't be read here. "
            + "Download it to open it."))
  }

  @Test("a shared string repeated down the sheet stops being kept past the text budget")
  func sharedRepeated() throws {
    let sheet = try #require(try Fixtures.workbook("shared-repeated.xlsx").first?.table)
    // 61 rows of 32,767 characters fit two million; the 62nd is kept for the core to cut.
    #expect(sheet.rows.count == 62)
    #expect(sheet.totalRows == 1000)
  }

  @Test(
    "times, durations and a saved formula result show as Excel shows them",
    arguments: [
      ("times1900.xlsx", ["00:00:00", "1899-12-31", "12:00:00", "3", "36:00:00", "2160:00"]),
      ("times1904.xlsx", ["00:00:00", "1904-01-01", "12:00:00", "3", "36:00:00", "2160:00"]),
    ])
  func times(name: String, row: [String]) throws {
    let sheet = try #require(try Fixtures.workbook(name).first?.table)
    #expect(
      sheet.columns.map(\.name) == ["time", "date", "short time", "total", "elapsed", "minutes"])
    #expect(sheet.rows == [row])
  }

  @Test("a part that inflates past the limit marks its sheets, whatever size it declares")
  func understated() throws {
    let sheets = try Fixtures.workbook("understated.xlsx")
    #expect(sheets.map(\.name) == ["Times", "Again"])
    #expect(sheets.allSatisfy { $0.table == nil && $0.message == WorkbookReader.tooLargeSheet })
  }

  @Test("a shared part reads once, and every part counts against the workbook's allowance")
  func allowance() throws {
    let small = try Fixtures.workbook("budget.xlsx", maxBytes: 10_000)
    #expect(small.map(\.name) == ["Small", "Big", "Again"])
    #expect(small.map(\.table?.rows) == [[["pens"]], nil, [["pens"]]])
    #expect(small.map(\.message) == [nil, WorkbookReader.tooLargeSheet, nil])
    // Big fits 20,500 bytes alone, but not after the package's other parts were read.
    let tight = try Fixtures.workbook("budget.xlsx", maxBytes: 20_500)
    #expect(tight.map(\.message) == [nil, WorkbookReader.tooLargeSheet, nil])
  }

  @Test("distinct sparse sheets stop being kept once the workbook's tables fill its budget")
  func tableBudget() throws {
    let sheets = try Fixtures.workbook(
      "sparse-sheets.xlsx", tableBudget: WorkbookTableBudget(cells: 250, chars: 1_000_000))
    #expect(sheets.map(\.table?.rows.count) == [9, 9, nil, nil])
    #expect(
      sheets.map(\.message) == [
        nil, nil, WorkbookReader.pastWorkbookLimit, WorkbookReader.pastWorkbookLimit,
      ])
    #expect(
      try Fixtures.workbook("sparse-sheets.xlsx").allSatisfy { $0.table?.columns.count == 10 })
  }

  @Test("a saved blank result is blank and an uncomputed formula shows its text")
  func formulas() throws {
    #expect(
      try Fixtures.workbook("formula-results.xlsx").first?.table?.rows == [["row", "", "=B2*2"]])
  }

  @Test(
    "parts are found through the workbook's relationships",
    arguments: ["renamed-strings.xlsx", "renamed-styles.xlsx", "parent-relative-sheet.xlsx"])
  func relationships(name: String) throws {
    let sheet = try #require(try Fixtures.workbook(name).first)
    #expect(sheet.name == "Orders")
    #expect(sheet.message == nil)
    #expect(sheet.table?.columns.map(\.name) == ["item", "when"])
    #expect(sheet.table?.rows == [["pens", "2026-03-01"]])
    #expect(sheet.table?.totalRows == 1)
  }

  @Test("a relocated workbook is found through the package, and an external sheet is skipped")
  func relocated() throws {
    let sheets = try Fixtures.workbook("relocated-workbook.xlsx")
    #expect(sheets.map(\.name) == ["Orders", "Linked"])
    #expect(sheets.map(\.table?.rows) == [[["pens", "2026-03-01"]], nil])
  }

  @Test("a workbook stored without compression, whose bytes are ASCII, reads")
  func stored() throws {
    #expect(try Fixtures.workbook("ascii-stored.xlsx").contains { $0.table != nil })
  }

  /// The parts of a stored zip built by the fixtures, to add one.
  private static func parts(_ zip: [UInt8]) throws -> [(name: String, data: [UInt8])] {
    var archive = try WorkbookArchive(bytes: zip)
    var parts: [(name: String, data: [UInt8])] = []
    for name in archive.entries.keys.sorted() {
      parts.append((name, try archive.part(name) ?? []))
    }
    return parts
  }
}

// MARK: - Values

/// Excel's serials and number formats, JavaScript's number text, and the decoders the
/// spreadsheet readers use, as the web's `xlsx.test.ts` and `parquet.test.ts` check them.
@Suite("Spreadsheet values and decoders")
struct SpreadsheetValueTests {
  @Test(
    "an Excel serial shows as a date, a time or both",
    arguments: [
      (45_658.0, false, "2025-01-01"), (45_658.5, false, "2025-01-01 12:00:00"),
      (0.25, false, "06:00:00"), (1, false, "1900-01-01"), (59, false, "1900-02-28"),
      (60, false, "1900-02-29"), (60.5, false, "1900-02-29 12:00:00"), (61, false, "1900-03-01"),
      (0, true, "1904-01-01"), (1e12, false, "1000000000000"), (-1, false, "-1"),
      (2_958_465, false, "9999-12-31"), (2_958_465, true, "2958465"),
      (0.4166666, false, "10:00:00"), (0.5, true, "1904-01-01 12:00:00"),
      (59.999999, false, "1900-02-29 00:00:00"), (60.999999, false, "1900-03-01 00:00:00"),
      (2_958_465.99998, false, "9999-12-31 23:59:58"),
      (2_958_465.99999999, false, "2958465.99999999"),
    ])
  func serials(serial: Double, date1904: Bool, text: String) {
    #expect(ExcelValues.serialText(serial, date1904: date1904) == text)
  }

  @Test("time, date and elapsed formats are told apart")
  func formats() {
    let time = [
      "hh:mm", "h:mm AM/PM", "[h]:mm:ss", "mm:ss", "e h:mm", "yyyy-mm-dd hh:mm", "mmm-yy",
    ]
    #expect(time.map(ExcelValues.isTimeFormat) == [true, true, false, true, false, false, false])
    let dates = ["yyyy-mm-dd", "[$-409]mmm d, yyyy", "[h]:mm", "0.00%", "\"m\"0", "[Red]#,##0"]
    #expect(dates.map(ExcelValues.isDateFormat) == [true, true, true, false, false, false])
    #expect(!ExcelValues.isDateFormat("General"))
    let elapsed = ["[h]:mm:ss", "[h]:mm", "[mm]:ss", "[ss]", "h:mm", "\"[h]\" mm"].map(
      ExcelValues.elapsedFormat)
    #expect(
      elapsed == [
        ExcelElapsedFormat(unit: .hours, showsSeconds: true),
        ExcelElapsedFormat(unit: .hours, showsSeconds: false),
        ExcelElapsedFormat(unit: .minutes, showsSeconds: true),
        ExcelElapsedFormat(unit: .seconds, showsSeconds: true), nil, nil,
      ])
  }

  @Test("elapsed time counts in its largest unit")
  func elapsedText() {
    let hours = ExcelElapsedFormat(unit: .hours, showsSeconds: true)
    #expect(ExcelValues.elapsedText(1.5, format: hours) == "36:00:00")
    #expect(
      ExcelValues.elapsedText(1.5, format: ExcelElapsedFormat(unit: .hours, showsSeconds: false))
        == "36:00")
    #expect(
      ExcelValues.elapsedText(1.5, format: ExcelElapsedFormat(unit: .minutes, showsSeconds: true))
        == "2160:00")
    #expect(
      ExcelValues.elapsedText(1.5, format: ExcelElapsedFormat(unit: .seconds, showsSeconds: true))
        == "129600")
    #expect(ExcelValues.elapsedText(0.000_694_444_4, format: hours) == "0:01:00")
    #expect(ExcelValues.elapsedText(-0.5, format: hours) == "-12:00:00")
  }

  @Test("numbers read as JavaScript writes them, and Excel's at 15 digits")
  func numbers() {
    let cases: [(Double, String)] = [
      (1, "1"), (-0.0, "0"), (1234.5, "1234.5"), (0.1, "0.1"), (1e21, "1e+21"),
      (1.2345678901234568e20, "123456789012345680000"), (1e-7, "1e-7"),
      (0.000_001, "0.000001"), (-2.5e-8, "-2.5e-8"),
    ]
    for (value, text) in cases { #expect(SpreadsheetText.number(value) == text) }
    #expect(SpreadsheetText.excelNumber("0.30000000000000004") == "0.3")
    #expect(SpreadsheetText.excelNumber("12abc") == "12abc")
  }

  @Test("relationship targets resolve against the part that names them")
  func paths() {
    #expect(
      PackagePaths.resolve("xl/workbook.xml", "worksheets/sheet1.xml") == "xl/worksheets/sheet1.xml"
    )
    #expect(
      PackagePaths.resolve("xl/workbook.xml", "../xl/worksheets/./sheet1.xml")
        == "xl/worksheets/sheet1.xml")
    #expect(PackagePaths.resolve("xl/workbook.xml", "/xl/styles.xml") == "xl/styles.xml")
    #expect(PackagePaths.resolve("", "xl/workbook.xml") == "xl/workbook.xml")
    #expect(PackagePaths.resolve("xl/workbook.xml", "../../outside.xml") == nil)
    #expect(PackagePaths.relationships(of: "xl/workbook.xml") == "xl/_rels/workbook.xml.rels")
    #expect(PackagePaths.relationships(of: "") == "_rels/.rels")
  }

  @Test("raw deflate and gzip inflate within their limit")
  func inflate() throws {
    let text = Array(String(repeating: "spreadsheet ", count: 200).utf8)
    let deflated = Self.deflate(text)
    try #require(!deflated.isEmpty)
    #expect(try Decompression.inflate(deflated[...], limit: text.count) == text)
    #expect(throws: DecompressionFailure.tooLarge) {
      try Decompression.inflate(deflated[...], limit: text.count - 1)
    }
    // A gzip member: its header, the deflate stream, then a trailer the inflater ignores.
    let member: [UInt8] =
      [0x1F, 0x8B, 8, 0x08, 0, 0, 0, 0, 0, 3] + Array("a.bin".utf8) + [0]
      + deflated + Array(repeating: 0, count: 8)
    #expect(try Decompression.gunzip(member[...], limit: text.count) == text)
    #expect(throws: DecompressionFailure.malformed) {
      try Decompression.gunzip([1, 2, 3][...], limit: 10)
    }
  }

  @Test("a Snappy block's literals and copies, overlapping ones included")
  func snappy() throws {
    // "abcd" as a literal, then a copy of 8 from 4 back: "abcdabcdabcd".
    let block: [UInt8] = [12, 3 << 2, 0x61, 0x62, 0x63, 0x64, 0b0001_0001, 4]
    #expect(try Snappy.decompress(block[...], limit: 12) == Array("abcdabcdabcd".utf8))
    #expect(throws: Snappy.Malformed.self) { try Snappy.decompress(block[...], limit: 11) }
  }

  @Test("the RLE hybrid and delta encodings decode")
  func encodings() throws {
    // An RLE run of five 3s, then one bit-packed group of 0...7 at three bits.
    let hybrid: [UInt8] = [5 << 1, 3, 1 << 1 | 1, 0x88, 0xC6, 0xFA]
    #expect(
      try ParquetEncodings.hybrid(hybrid[...], bitWidth: 3, count: 13) == [
        3, 3, 3, 3, 3, 0, 1, 2, 3, 4, 5, 6, 7,
      ])
    // DELTA_BINARY_PACKED: block 128, 4 miniblocks, 5 values from 7, each 2 more than the last.
    let delta: [UInt8] = [128, 1, 4, 5, 14, 4, 0, 0, 0, 0]
    var cursor = ParquetCursor(delta[...])
    #expect(try ParquetEncodings.deltaBinaryPacked(&cursor) == [7, 9, 11, 13, 15])
  }

  private static func deflate(_ input: [UInt8]) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: input.count + 64)
    let written = output.withUnsafeMutableBufferPointer { destination in
      input.withUnsafeBufferPointer { source in
        guard let target = destination.baseAddress, let origin = source.baseAddress else {
          return 0
        }
        return unsafe compression_encode_buffer(
          target, destination.count, origin, source.count, nil, COMPRESSION_ZLIB)
      }
    }
    return Array(output.prefix(written))
  }
}
