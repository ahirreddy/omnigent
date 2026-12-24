import Foundation

/// What a workbook's sheet tables may still hold, in cells and characters: each sheet's table
/// is kept, so a workbook of many sparse sheets needs a cap of its own.
nonisolated struct WorkbookTableBudget {
  var cells = 1_000_000
  var chars = 10_000_000
}

/// Reads an Excel workbook's visible sheets for the table preview, as the web's `readWorkbook`
/// does: parts found through the package's relationships, every part within the inflation
/// allowance, and the sheets' tables within the workbook's budget.
nonisolated struct WorkbookReader {
  static let tooLargeSheet =
    "This sheet is too large to preview. Download the workbook to open it."
  static let pastWorkbookLimit =
    "This sheet is past what the preview holds for one workbook. Download the workbook to open it."

  private var archive: WorkbookArchive
  private var tableBudget: WorkbookTableBudget

  /// A sheet's table, a sheet past the limits, or one past the workbook's budget.
  private enum SheetResult {
    case table(DataTablePreview?)
    case message(String)
  }

  /// The visible sheets of `bytes`, in workbook order.
  /// - Parameters:
  ///   - bytes: The `.xlsx` file.
  ///   - maxBytes: The most its parts may inflate to together.
  ///   - tableBudget: What its sheets' tables may hold together.
  ///   - makeTable: Builds each sheet's table.
  /// - Returns: The sheets.
  /// - Throws: ``SpreadsheetFailure`` when the workbook can't be read.
  static func read(
    _ bytes: [UInt8], maxBytes: Int = WorkbookArchive.maxWorkbookBytes,
    tableBudget: WorkbookTableBudget = WorkbookTableBudget(),
    makeTable: SpreadsheetTableBuilder
  ) throws(SpreadsheetFailure) -> [SpreadsheetSheet] {
    do throws(WorkbookFailure) {
      var reader = Self(
        archive: try WorkbookArchive(bytes: bytes, allowance: maxBytes), tableBudget: tableBudget)
      return try reader.sheets(makeTable: makeTable)
    } catch {
      throw SpreadsheetFailure(message: error.message)
    }
  }

  private mutating func sheets(makeTable: SpreadsheetTableBuilder) throws(WorkbookFailure)
    -> [SpreadsheetSheet]
  {
    // The package's own relationships are optional: Excel's default place is the fallback.
    let root: [RelationshipsXML.Relationship]
    do throws(WorkbookFailure) {
      root = try relationships(of: "")
    } catch WorkbookFailure.tooLarge {
      throw .tooLarge
    } catch {
      root = []
    }
    let declared = Self.part(ofType: "officeDocument", in: root)
    let workbookPath =
      declared.flatMap { archive.entries[$0] == nil ? nil : $0 } ?? "xl/workbook.xml"
    let workbook = WorkbookPartXML()
    guard let workbookPart = try archive.part(workbookPath) else {
      throw .unreadable("This file isn't a readable Excel workbook.")
    }
    try workbook.parse(workbookPart)
    let relationships = try relationships(of: workbookPath)
    let context = try context(relationships, date1904: workbook.date1904)
    var tables: [String: SheetResult] = [:]
    var sheets: [SpreadsheetSheet] = []
    // One sheet at a time, so only one inflated part is held at once.
    for sheet in workbook.sheets where !sheet.hidden {
      let name = sheet.name ?? "Sheet \(sheets.count + 1)"
      let target = relationships.first { $0.id == (sheet.relationshipID ?? "") }?.target
      if let target, tables[target] == nil {
        tables[target] = try table(target, context: context, makeTable: makeTable)
      }
      let id = sheets.count
      switch target.flatMap({ tables[$0] }) {
      case .table(let table):
        sheets.append(SpreadsheetSheet(id: id, name: name, table: table))
      case .message(let message):
        sheets.append(SpreadsheetSheet(id: id, name: name, table: nil, message: message))
      case nil:
        sheets.append(SpreadsheetSheet(id: id, name: name, table: nil))
      }
    }
    return sheets
  }

  /// The shared strings, date styles and date system every sheet reads.
  private mutating func context(
    _ relationships: [RelationshipsXML.Relationship], date1904: Bool
  ) throws(WorkbookFailure) -> WorksheetContext {
    // A workbook that declares no such part may still keep it where Excel does.
    let shared = SharedStringsXML()
    let sharedPath =
      Self.part(ofType: "sharedStrings", in: relationships) ?? "xl/sharedStrings.xml"
    if let part = try archive.part(sharedPath) { try shared.parse(part) }
    let stylesPath = Self.part(ofType: "styles", in: relationships) ?? "xl/styles.xml"
    var styles: StylesXML?
    if let part = try archive.part(stylesPath) {
      let parsed = StylesXML()
      try parsed.parse(part)
      styles = parsed
    }
    return WorksheetContext(
      sharedStrings: shared.strings, dateStyles: ExcelValues.dateStyles(styles), date1904: date1904)
  }

  /// One sheet part's table, within the inflation allowance and the workbook's table budget.
  private mutating func table(
    _ target: String, context: WorksheetContext, makeTable: SpreadsheetTableBuilder
  ) throws(WorkbookFailure) -> SheetResult {
    // The workbook's tables already hold all they may; nothing more is read.
    guard tableBudget.cells > 0, tableBudget.chars > 0 else {
      return .message(Self.pastWorkbookLimit)
    }
    let worksheet = WorksheetXML(context: context)
    do throws(WorkbookFailure) {
      if let part = try archive.part(target) { try worksheet.parse(part) }
    } catch WorkbookFailure.tooLarge {
      // A sheet past the size limits is marked, and the sheets that fit still show.
      return .message(Self.tooLargeSheet)
    }
    let table = worksheet.sheetRecords.flatMap(makeTable)
    let size = table.map(Self.size) ?? (cells: 0, chars: 0)
    // A table that doesn't fit what's left isn't kept, and later sheets aren't read.
    guard size.cells <= tableBudget.cells, size.chars <= tableBudget.chars else {
      tableBudget.cells = 0
      return .message(Self.pastWorkbookLimit)
    }
    tableBudget.cells -= size.cells
    tableBudget.chars -= size.chars
    return .table(table)
  }

  /// The cells (padding included) and characters `table` holds.
  private static func size(_ table: DataTablePreview) -> (cells: Int, chars: Int) {
    let names = table.columns.reduce(into: 0) { $0 += $1.name.utf16.count }
    let chars = table.rows.reduce(into: names) { total, row in
      total += row.reduce(into: 0) { $0 += $1.utf16.count }
    }
    return (table.columns.count * (table.rows.count + 1), chars)
  }

  /// `part`'s relationships inside the archive; external targets are left out.
  private mutating func relationships(of part: String) throws(WorkbookFailure)
    -> [RelationshipsXML.Relationship]
  {
    guard let bytes = try archive.part(PackagePaths.relationships(of: part)) else { return [] }
    let parsed = RelationshipsXML()
    try parsed.parse(bytes)
    return parsed.relationships.compactMap { relationship in
      guard !relationship.external,
        let path = PackagePaths.resolve(part, relationship.target)
      else { return nil }
      // A target may percent-encode its name; the archive entry is tried as written first.
      let decoded = relationship.target.removingPercentEncoding.flatMap {
        PackagePaths.resolve(part, $0)
      }
      let found = archive.entries[path] == nil ? decoded ?? path : path
      return RelationshipsXML.Relationship(
        id: relationship.id, type: relationship.type, target: found, external: false)
    }
  }

  /// The first relationship of `type`, for example `styles`, in either Open XML namespace.
  private static func part(
    ofType type: String, in relationships: [RelationshipsXML.Relationship]
  ) -> String? {
    relationships.first { $0.type.hasSuffix("/\(type)") }?.target
  }
}

// MARK: - Package Archive & Paths

/// Why a workbook (or one of its sheets) can't be read.
nonisolated enum WorkbookFailure: Error, Hashable {
  /// The workbook can't be read, with the message to show.
  case unreadable(String)
  /// A part inflates past the limits; the sheet that needs it is marked too large.
  case tooLarge

  static let damaged = Self.unreadable("This Excel workbook is damaged.")
  static let tooLargeMessage = "This workbook is too large to preview. Download it to open it."

  /// The message the viewer shows when this ends the whole workbook.
  var message: String {
    switch self {
    case .unreadable(let message): message
    case .tooLarge: Self.tooLargeMessage
    }
  }
}

/// The parts of an `.xlsx` zip, inflated on demand within the workbook's allowance (web
/// `zipEntries` and `readPart`).
nonisolated struct WorkbookArchive {
  /// One part's place in the zip.
  struct Entry {
    let method: Int
    let compressedSize: Int
    let uncompressedSize: Int
    let offset: Int
  }

  /// The most bytes one part may inflate to, so a zip bomb can't exhaust memory.
  static let maxPartBytes = 64 * 1024 * 1024
  /// The most bytes all of a workbook's parts may inflate to together.
  static let maxWorkbookBytes = 256 * 1024 * 1024

  private static let endOfDirectory: UInt32 = 0x0605_4B50
  private static let directoryEntry: UInt32 = 0x0201_4B50
  private static let localHeader: UInt32 = 0x0403_4B50

  let bytes: [UInt8]
  let entries: [String: Entry]
  /// Bytes the parts may still inflate to.
  private(set) var allowance: Int

  /// The zip's directory.
  /// - Parameters:
  ///   - bytes: The file.
  ///   - allowance: The most bytes every part read may inflate to together.
  /// - Throws: ``WorkbookFailure`` when it isn't a zip or its directory is damaged.
  init(bytes: [UInt8], allowance: Int = maxWorkbookBytes) throws(WorkbookFailure) {
    self.bytes = bytes
    self.allowance = allowance
    entries = try Self.entries(bytes)
  }

  private static func entries(_ bytes: [UInt8]) throws(WorkbookFailure) -> [String: Entry] {
    // The directory's end record sits 22 bytes from the end, before an optional comment.
    let last = bytes.count - 22
    let end = stride(from: last, through: max(0, last - 0xFFFF), by: -1).first {
      uint32(bytes, $0) == endOfDirectory
    }
    guard let end else {
      throw .unreadable(
        "This file isn't a readable Excel workbook. "
          + "It may be password-protected or an older .xls file.")
    }
    var entries: [String: Entry] = [:]
    let count = uint16(bytes, end + 10) ?? 0
    var cursor = uint32(bytes, end + 16).map(Int.init) ?? -1
    for _ in 0..<count {
      guard uint32(bytes, cursor) == directoryEntry, let nameLength = uint16(bytes, cursor + 28),
        let extra = uint16(bytes, cursor + 30), let comment = uint16(bytes, cursor + 32),
        cursor + 46 + nameLength <= bytes.count
      else { throw .damaged }
      let name = SpreadsheetText.utf8(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])
      entries[name] = Entry(
        method: uint16(bytes, cursor + 10) ?? 0,
        compressedSize: uint32(bytes, cursor + 20).map(Int.init) ?? 0,
        uncompressedSize: uint32(bytes, cursor + 24).map(Int.init) ?? 0,
        offset: uint32(bytes, cursor + 42).map(Int.init) ?? -1)
      cursor += 46 + nameLength + extra + comment
    }
    return entries
  }

  // The part `name` inflated, or `nil` (not an empty part) when the zip has none. Its inflated
  // (or compressed) bytes come out of the allowance, so a part can't be retried for free.
  // swiftlint:disable:next discouraged_optional_collection
  mutating func part(_ name: String) throws(WorkbookFailure) -> [UInt8]? {
    guard let entry = entries[name] else { return nil }
    guard Self.uint32(bytes, entry.offset) == Self.localHeader,
      let nameLength = Self.uint16(bytes, entry.offset + 26),
      let extraLength = Self.uint16(bytes, entry.offset + 28)
    else { throw .damaged }
    let limit = min(Self.maxPartBytes, allowance)
    if entry.uncompressedSize > limit { throw .tooLarge }
    let start = entry.offset + 30 + nameLength + extraLength
    guard start + entry.compressedSize <= bytes.count else { throw .damaged }
    let data = bytes[start..<(start + entry.compressedSize)]
    let part: [UInt8]
    switch entry.method {
    case 0:
      part = Array(data)
    case 8:
      // A spent allowance opens no more compressed parts, even one declaring no bytes.
      if limit <= 0 || data.count > limit { throw .tooLarge }
      do {
        part = try Decompression.inflate(data, limit: limit, expected: entry.uncompressedSize)
      } catch {
        allowance -= limit
        throw .tooLarge
      }
    default:
      throw .unreadable("This workbook uses a compression the preview can't read.")
    }
    if part.count > limit { throw .tooLarge }
    allowance -= max(part.count, data.count)
    return part
  }

  static func uint16(_ bytes: [UInt8], _ offset: Int) -> Int? {
    guard offset >= 0, offset + 2 <= bytes.count else { return nil }
    return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
  }

  static func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32? {
    guard offset >= 0, offset + 4 <= bytes.count else { return nil }
    return (0..<4).reduce(into: UInt32(0)) { value, index in
      value |= UInt32(bytes[offset + index]) << (8 * index)
    }
  }
}

/// Paths inside an Open XML package.
nonisolated enum PackagePaths {
  /// `target` resolved against the part `source` that names it, for example
  /// `("xl/workbook.xml", "../xl/worksheets/sheet1.xml")` is `xl/worksheets/sheet1.xml`; `nil`
  /// for a target that climbs out of the package (web `resolvePartPath`).
  static func resolve(_ source: String, _ target: String) -> String? {
    var segments: [Substring] =
      target.hasPrefix("/")
      ? [] : Array(source.split(separator: "/", omittingEmptySubsequences: false).dropLast())
    for segment in target.split(separator: "/", omittingEmptySubsequences: false) {
      if segment == ".." {
        guard !segments.isEmpty else { return nil }
        segments.removeLast()
      } else if segment != "." && !segment.isEmpty {
        segments.append(segment)
      }
    }
    return segments.joined(separator: "/")
  }

  /// `xl/workbook.xml` gives `xl/_rels/workbook.xml.rels`; the package (`""`) gives
  /// `_rels/.rels`.
  static func relationships(of part: String) -> String {
    let directory = part.lastIndex(of: "/").map { part[...$0] } ?? ""
    let name = part.lastIndex(of: "/").map { part[part.index(after: $0)...] } ?? Substring(part)
    return "\(directory)_rels/\(name).rels"
  }
}

// MARK: - Workbook XML Parsers

/// Reads a workbook part's XML by local name, whatever namespace prefix it carries: the Open XML
/// SDK writes `<x:row>` where Excel writes `<row>`.
nonisolated class WorkbookXMLReader: NSObject, XMLParserDelegate {
  /// Parses `part`, calling the subclass's element and text methods.
  /// - Parameter part: The part's bytes.
  /// - Throws: ``WorkbookFailure/damaged`` for malformed XML.
  final func parse(_ part: [UInt8]) throws(WorkbookFailure) {
    let parser = XMLParser(data: Data(Self.utf8Declared(part)))
    // The parser holds its delegate unretained; this reader outlives the parse.
    unsafe parser.delegate = self
    guard parser.parse() else { throw .damaged }
  }

  /// Called at each element's start, with its local name.
  func start(_ name: String, attributes: [String: String]) {}
  /// Called at each element's end, with its local name.
  func end(_ name: String) {}
  /// Called with text inside the current element, possibly in pieces.
  func text(_ text: String) {}

  final func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String] = [:]
  ) {
    start(Self.localName(elementName), attributes: attributes)
  }

  final func parser(
    _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
    qualifiedName: String?
  ) {
    end(Self.localName(elementName))
  }

  final func parser(_ parser: XMLParser, foundCharacters string: String) {
    text(string)
  }

  final func parser(_ parser: XMLParser, foundCDATA block: Data) {
    text(SpreadsheetText.utf8(block))
  }

  /// `x:row` is `row`.
  static func localName(_ name: String) -> String {
    name.lastIndex(of: ":").map { String(name[name.index(after: $0)...]) } ?? name
  }

  /// A prefixed attribute's value by its local name, for example `r:id`.
  static func prefixed(_ local: String, in attributes: [String: String]) -> String? {
    attributes.first { key, _ in key.contains(":") && localName(key) == local }?.value
  }

  /// ASCII-shaped bytes whose declaration names UTF-16 (or UCS-2) are UTF-8: the declaration
  /// is dropped so the parser reads them as such.
  private static func utf8Declared(_ part: [UInt8]) -> [UInt8] {
    guard part.starts(with: Array("<?xml".utf8)), let close = part.prefix(256).firstIndex(of: 0x3E)
    else { return part }
    let declaration = SpreadsheetText.utf8(part[...close]).lowercased()
    guard declaration.contains("utf-16") || declaration.contains("ucs-2") else { return part }
    return Array(part[(close + 1)...])
  }
}

/// A part's relationships (`_rels/*.rels`).
nonisolated final class RelationshipsXML: WorkbookXMLReader {
  struct Relationship {
    let id: String
    let type: String
    let target: String
    let external: Bool
  }

  private(set) var relationships: [Relationship] = []

  override func start(_ name: String, attributes: [String: String]) {
    guard name == "Relationship" else { return }
    relationships.append(
      Relationship(
        id: attributes["Id"] ?? "", type: attributes["Type"] ?? "",
        target: attributes["Target"] ?? "", external: attributes["TargetMode"] == "External"))
  }
}

/// The workbook part: its sheets, in order, and its date system.
nonisolated final class WorkbookPartXML: WorkbookXMLReader {
  struct Sheet {
    let name: String?
    let hidden: Bool
    let relationshipID: String?
  }

  private(set) var sheets: [Sheet] = []
  private(set) var date1904 = false

  override func start(_ name: String, attributes: [String: String]) {
    switch name {
    case "workbookPr":
      date1904 = ["1", "true"].contains(attributes["date1904"] ?? "")
    case "sheet":
      sheets.append(
        Sheet(
          name: attributes["name"],
          hidden: ["hidden", "veryHidden"].contains(attributes["state"] ?? ""),
          relationshipID: Self.prefixed("id", in: attributes)))
    default:
      break
    }
  }
}

/// Text runs (`<t>`) under an element, leaving out phonetic guides (`<rPh>`).
nonisolated struct RunText {
  private var inRun = false
  private var phoneticDepth = 0
  private(set) var text = ""

  mutating func start(_ name: String) {
    if name == "rPh" { phoneticDepth += 1 }
    if name == "t", phoneticDepth == 0 { inRun = true }
  }

  mutating func end(_ name: String) {
    if name == "rPh" { phoneticDepth -= 1 }
    if name == "t" { inRun = false }
  }

  mutating func append(_ string: String) {
    if inRun { text += string }
  }
}

/// The shared strings part: each `<si>`'s text.
nonisolated final class SharedStringsXML: WorkbookXMLReader {
  private(set) var strings: [String] = []
  private var current: RunText?

  override func start(_ name: String, attributes: [String: String]) {
    if name == "si" { current = RunText() } else { current?.start(name) }
  }

  override func end(_ name: String) {
    if name == "si", let current {
      strings.append(current.text)
      self.current = nil
    } else {
      current?.end(name)
    }
  }

  override func text(_ text: String) {
    current?.append(text)
  }
}

/// The styles part: custom number formats, and each cell format's number format.
nonisolated final class StylesXML: WorkbookXMLReader {
  private(set) var customFormats: [Int: String] = [:]
  /// Each cell format's (`<cellXfs>`'s `<xf>`) number format id, in order.
  private(set) var cellFormats: [Int] = []
  private var cellFormatsDepth = 0
  private var sawCellFormats = false

  override func start(_ name: String, attributes: [String: String]) {
    switch name {
    case "numFmt":
      if let id = attributes["numFmtId"].flatMap(Int.init) {
        customFormats[id] = attributes["formatCode"] ?? ""
      }
    case "cellXfs":
      // Only the first list counts, as the web reads it.
      if !sawCellFormats { cellFormatsDepth += 1 }
      sawCellFormats = true
    case "xf" where cellFormatsDepth > 0:
      cellFormats.append(attributes["numFmtId"].flatMap(Int.init) ?? 0)
    default:
      break
    }
  }

  override func end(_ name: String) {
    if name == "cellXfs", cellFormatsDepth > 0 { cellFormatsDepth -= 1 }
  }
}

// MARK: - Worksheet XML Parser

/// What a worksheet's cells show, given the workbook's shared strings and styles.
nonisolated struct WorksheetContext {
  let sharedStrings: [String]
  let dateStyles: [Int: ExcelDateStyle]
  let date1904: Bool
}

/// The text element of a cell being read.
nonisolated private enum WorksheetField {
  case value
  case formula
}

/// A worksheet's records (web `sheetTable`): rows with a value, cells placed by their reference,
/// the first rows kept and every row and column counted.
nonisolated final class WorksheetXML: WorkbookXMLReader {
  /// One cell while it is read.
  private struct Cell {
    var reference: String?
    var type: String?
    var style: Int
    var value: String?
    var formula: String?
    var inline: RunText?
    var field: WorksheetField?
  }

  private let context: WorksheetContext
  private(set) var records: [[String]] = []
  private(set) var totalRows = 0
  private(set) var widest = 0
  /// Characters of the kept rows; past the table's budget, rows are only counted.
  private var keptChars = 0
  private var row: [String] = []
  private var rowHasValue = false
  private var nextColumn = 0
  private var cell: Cell?

  init(context: WorksheetContext) {
    self.context = context
  }

  /// The records, or `nil` for a sheet with no values.
  var sheetRecords: SpreadsheetRecords? {
    records.isEmpty
      ? nil
      : SpreadsheetRecords(
        records: records, totalRows: totalRows, totalColumns: widest,
        description: SpreadsheetFormat.xlsx.title)
  }

  override func start(_ name: String, attributes: [String: String]) {
    switch name {
    case "row":
      row = []
      rowHasValue = false
      nextColumn = 0
    case "c":
      cell = Cell(
        reference: attributes["r"], type: attributes["t"],
        style: attributes["s"].flatMap(Int.init) ?? 0)
    case "v" where cell != nil && cell?.value == nil:
      cell?.value = ""
      cell?.field = .value
    case "f" where cell != nil && cell?.formula == nil:
      cell?.formula = ""
      cell?.field = .formula
    case "is" where cell != nil && cell?.inline == nil:
      cell?.inline = RunText()
    default:
      cell?.inline?.start(name)
    }
  }

  override func end(_ name: String) {
    switch name {
    case "row":
      endRow()
    case "c":
      endCell()
    case "v", "f":
      cell?.field = nil
    default:
      cell?.inline?.end(name)
    }
  }

  override func text(_ text: String) {
    guard cell != nil else { return }
    switch cell?.field {
    case .value: cell?.value? += text
    case .formula: cell?.formula? += text
    case nil: cell?.inline?.append(text)
    }
  }

  private func endCell() {
    guard let cell else { return }
    self.cell = nil
    let column = cell.reference.flatMap(ExcelValues.columnIndex) ?? nextColumn
    nextColumn = column + 1
    let text = cellText(cell)
    guard !text.isEmpty else { return }
    // Counted however far right it is; kept only within the column cap.
    rowHasValue = true
    widest = max(widest, column + 1)
    guard column < DataTablePreview.maxColumns else { return }
    if row.count <= column {
      row.append(contentsOf: repeatElement("", count: column - row.count + 1))
    }
    row[column] = text
  }

  private func endRow() {
    // Rows that only carry formatting don't count.
    guard rowHasValue else { return }
    if !records.isEmpty { totalRows += 1 }
    // Rows past the text budget can't be kept; the first past it is, for the table to cut.
    guard records.count <= DataTablePreview.maxRows, keptChars <= DataTablePreview.maxChars
    else { return }
    if !records.isEmpty {
      keptChars += row.reduce(into: 0) { $0 += $1.unicodeScalars.count }
    }
    records.append(row)
  }

  /// A cell's text, as Excel shows it (web `cellText`).
  private func cellText(_ cell: Cell) -> String {
    if cell.type == "inlineStr" { return cell.inline?.text ?? "" }
    let value = cell.value ?? ""
    // A text formula's saved result can be empty; that blank is what Excel shows.
    if cell.type == "str", cell.value != nil { return value }
    if value.isEmpty {
      // A formula the writer saved without computing; show what it would compute.
      return cell.formula.map { $0.isEmpty ? "" : "=\($0)" } ?? ""
    }
    switch cell.type {
    case "s":
      guard let index = Int(value.trimmingCharacters(in: .whitespaces)),
        context.sharedStrings.indices.contains(index)
      else { return "" }
      return context.sharedStrings[index]
    case "b":
      return value == "1" ? "TRUE" : "FALSE"
    case "str", "e", "d":
      return value
    default:
      return numberText(value, style: context.dateStyles[cell.style])
    }
  }

  private func numberText(_ value: String, style: ExcelDateStyle?) -> String {
    if let style, let serial = Double(value.trimmingCharacters(in: .whitespaces)),
      serial.isFinite
    {
      switch style {
      case .elapsed(let format): return ExcelValues.elapsedText(serial, format: format)
      case .time: return ExcelValues.serialText(serial, date1904: context.date1904, timeOnly: true)
      case .date: return ExcelValues.serialText(serial, date1904: context.date1904)
      }
    }
    return SpreadsheetText.excelNumber(value)
  }
}

// MARK: - Excel Formats & Serials

/// How a cell style shows a date serial (web `DateStyle`).
nonisolated enum ExcelDateStyle: Hashable {
  /// A date, with the time when the serial has one.
  case date
  /// Only the time of day.
  case time
  /// Elapsed time counted in its largest unit past a day, for example `[h]:mm:ss`.
  case elapsed(ExcelElapsedFormat)
}

/// How an elapsed format counts: its largest unit, and whether it shows seconds.
nonisolated struct ExcelElapsedFormat: Hashable {
  enum Unit: Hashable {
    case hours
    case minutes
    case seconds
  }

  let unit: Unit
  let showsSeconds: Bool
}

/// Excel's number formats and date serials, as the web's `xlsx.ts` reads them.
nonisolated enum ExcelValues {
  /// Built-in formats that show only a time of day, for example 21 is `h:mm:ss`.
  static let builtInTimeFormats: Set<Int> = [18, 19, 20, 21, 45, 47]
  /// The built-in elapsed format, `[h]:mm:ss`.
  static let builtInElapsedFormat = 46
  /// Built-in formats that show a date or time.
  static let builtInDateFormats = Set([14, 15, 16, 17, 18, 19, 20, 21, 22, 45, 46, 47])
    .union(27...36).union(50...58)

  // Day zero of each date system, in milliseconds since 1970. Excel's 1900 system counts a
  // 29 February 1900 that never was (serial 60): this epoch is right from March 1900 on.
  private static let epoch1900 = SpreadsheetText.days(year: 1899, month: 12, day: 30) * dayMillis
  private static let epoch1904 = SpreadsheetText.days(year: 1904, month: 1, day: 1) * dayMillis
  private static let phantomLeapDay = 60.0
  /// The end of 9999-12-31, the last moment Excel shows as a date.
  private static let lastDateMillis =
    SpreadsheetText.days(year: 10_000, month: 1, day: 1) * dayMillis
  private static let dayMillis = SpreadsheetText.dayMillis

  /// A format code without its quoted text, escapes and brackets other than elapsed units.
  static func bareFormat(_ code: String) -> String {
    let characters = Array(code)
    var bare = ""
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if character == "\"", let close = characters[(index + 1)...].firstIndex(of: "\"") {
        index = close + 1
      } else if character == "\\", index + 1 < characters.count {
        index += 2
      } else if character == "[", let close = characters[(index + 1)...].firstIndex(of: "]") {
        let inner = String(characters[(index + 1)..<close])
        if isElapsedUnit(inner) { bare += "[\(inner)]" }
        index = close + 1
      } else {
        bare.append(character)
        index += 1
      }
    }
    return bare
  }

  /// `h`, `mm` or `sss`: one unit letter, repeated.
  private static func isElapsedUnit(_ inner: String) -> Bool {
    let lower = inner.lowercased()
    guard let first = lower.first, "hms".contains(first) else { return false }
    return lower.allSatisfy { $0 == first }
  }

  /// Whether a custom number format shows a date or time, for example `yyyy-mm-dd`.
  static func isDateFormat(_ code: String) -> Bool {
    let bare = bareFormat(code).lowercased()
    return bare.contains(where: { "dmyhs".contains($0) }) && !bare.contains("general")
  }

  /// Whether a date or time format shows only a time of day, for example `hh:mm`.
  static func isTimeFormat(_ code: String) -> Bool {
    let bare = bareFormat(code).lowercased()
    // `m` next to `h` or `s` is minutes; three or more is a month; `e`, `g` and `b` are eras.
    return bare.contains(where: { "hs".contains($0) })
      && !bare.contains(where: { "dyegb".contains($0) }) && !bare.contains("mmm")
      && elapsedFormat(code) == nil
  }

  /// How an elapsed format counts, for example `[mm]:ss` is minutes with seconds; `nil` for a
  /// format that isn't elapsed.
  static func elapsedFormat(_ code: String) -> ExcelElapsedFormat? {
    let bare = bareFormat(code).lowercased()
    // Only elapsed units stay bracketed in the bare format; the rest is outside them.
    var outside = ""
    var letter: Character?
    var rest = Substring(bare)
    while let start = rest.firstIndex(of: "["), let end = rest[start...].firstIndex(of: "]") {
      outside += rest[..<start]
      letter = letter ?? rest[start...].dropFirst().first
      rest = rest[rest.index(after: end)...]
    }
    outside += rest
    guard let letter else { return nil }
    let unit: ExcelElapsedFormat.Unit =
      switch letter {
      case "h": .hours
      case "m": .minutes
      default: .seconds
      }
    // Seconds show when the unit is seconds or an `s` follows outside the brackets.
    return ExcelElapsedFormat(unit: unit, showsSeconds: unit == .seconds || outside.contains("s"))
  }

  /// Each cell format's date style, by its index (web `dateStyles`).
  static func dateStyles(_ styles: StylesXML?) -> [Int: ExcelDateStyle] {
    guard let styles else { return [:] }
    var dated: [Int: ExcelDateStyle] = [:]
    for (index, id) in styles.cellFormats.enumerated() {
      let code = styles.customFormats[id]
      guard code.map(isDateFormat) ?? builtInDateFormats.contains(id) else { continue }
      let elapsed: ExcelElapsedFormat? =
        if let code {
          elapsedFormat(code)
        } else {
          id == builtInElapsedFormat ? ExcelElapsedFormat(unit: .hours, showsSeconds: true) : nil
        }
      let timeOnly = code.map(isTimeFormat) ?? builtInTimeFormats.contains(id)
      dated[index] = elapsed.map(ExcelDateStyle.elapsed) ?? (timeOnly ? .time : .date)
    }
    return dated
  }

  /// An Excel date serial as ISO text: a date, a time, or both (web `excelSerialToText`).
  /// - Parameters:
  ///   - serial: Days since the workbook's epoch, for example `46082.5`.
  ///   - date1904: The workbook uses the 1904 date system.
  ///   - timeOnly: The cell's format shows only a time of day.
  /// - Returns: For example `"2026-03-01"`, `"12:00:00"` or `"2026-03-01 12:00:00"`.
  static func serialText(_ serial: Double, date1904: Bool, timeOnly: Bool = false) -> String {
    // Excel shows times to the nearest second, so the day is the rounded serial's.
    let seconds = SpreadsheetText.round(serial * Double(dayMillis) / 1000)
    let rounded = seconds * 1000 / Double(dayMillis)
    let epoch =
      date1904 ? epoch1904 : (rounded < phantomLeapDay ? epoch1900 + dayMillis : epoch1900)
    let millis = Double(epoch) + seconds * 1000
    // Excel shows no date before its epoch or past 9999; the number stays visible.
    guard serial >= 0, millis < Double(lastDateMillis) else {
      return SpreadsheetText.excelNumber(SpreadsheetText.number(serial))
    }
    let (isoDay, time) = SpreadsheetText.civil(Int64(millis))
    // Excel shows the phantom day as the date it counts.
    let day = !date1904 && rounded.rounded(.down) == phantomLeapDay ? "1900-02-29" : isoDay
    if timeOnly { return time.text }
    if serial == serial.rounded(.down) { return day }
    // The 1900 system's day zero isn't a date Excel names; the 1904 system's is.
    return serial < 1 && !date1904 ? time.text : "\(day) \(time.text)"
  }

  /// Elapsed time counted in `format`'s largest unit, as Excel shows it: 1.5 days is
  /// `"36:00:00"` as `[h]:mm:ss` and `"2160:00"` as `[mm]:ss` (web `elapsedText`).
  static func elapsedText(_ days: Double, format: ExcelElapsedFormat) -> String {
    let step = format.showsSeconds ? 1.0 : 60.0
    let scaled = SpreadsheetText.round(abs(days) * 86_400 / step) * step
    // Past this the count is no longer a whole number of seconds.
    guard scaled < 1e15 else { return SpreadsheetText.excelNumber(SpreadsheetText.number(days)) }
    let total = Int64(scaled)
    let minutes = total / 60
    let seconds = format.showsSeconds ? ":\(SpreadsheetText.pad(total % 60, 2))" : ""
    let text =
      switch format.unit {
      case .hours: "\(minutes / 60):\(SpreadsheetText.pad(minutes % 60, 2))\(seconds)"
      case .minutes: "\(minutes)\(seconds)"
      case .seconds: "\(total)"
      }
    return days < 0 ? "-\(text)" : text
  }

  /// `"BC12"` is 54: the zero-based column of a cell reference's letters; `nil` without letters.
  static func columnIndex(_ reference: String) -> Int? {
    var index = 0
    for scalar in reference.unicodeScalars {
      guard ("A"..."Z").contains(scalar) else { break }
      index = index * 26 + Int(scalar.value) - 64
      // Excel's last column is XFD; anything past it isn't a reference.
      if index > 16_384 { return nil }
    }
    return index > 0 ? index - 1 : nil
  }
}
