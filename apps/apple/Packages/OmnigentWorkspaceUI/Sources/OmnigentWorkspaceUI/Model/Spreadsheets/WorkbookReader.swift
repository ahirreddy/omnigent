import Foundation

nonisolated struct WorkbookTableBudget { var cells = 1_000_000, chars = 10_000_000 }
nonisolated struct WorkbookReader {
  static let tooLargeSheet = "This sheet is too large to preview. Download the workbook to open it."
  static let pastWorkbookLimit = "This sheet is past what the preview holds for one workbook. Download the workbook to open it."
  private struct Relationship {
    let id, type, target: String
    let external: Bool
  }
  private struct SheetEntry {
    let name, relationshipID: String?
    let hidden: Bool
  }
  private var archive: WorkbookArchive
  private var tableBudget: WorkbookTableBudget
  static func read(_ bytes: [UInt8], maxBytes: Int = WorkbookArchive.maxWorkbookBytes, tableBudget: WorkbookTableBudget = WorkbookTableBudget(), makeTable: SpreadsheetTableBuilder) throws(SpreadsheetFailure) -> [SpreadsheetSheet] {
    do throws(WorkbookFailure) {
      var reader = Self(archive: try WorkbookArchive(bytes: bytes, allowance: maxBytes), tableBudget: tableBudget)
      return try reader.sheets(makeTable: makeTable)
    } catch { throw SpreadsheetFailure(message: error.message) }
  }
  private mutating func sheets(makeTable: SpreadsheetTableBuilder) throws(WorkbookFailure) -> [SpreadsheetSheet] {
    let root: [Relationship]
    do throws(WorkbookFailure) { root = try relationships(of: "") } catch WorkbookFailure.tooLarge { throw .tooLarge } catch { root = [] }
    let workbookPath = Self.part(ofType: "officeDocument", in: root).flatMap { archive.entries[$0] == nil ? nil : $0 } ?? "xl/workbook.xml"
    guard let workbookPart = try archive.part(workbookPath) else { throw .unreadable("This file isn't a readable Excel workbook.") }
    var (sheetList, date1904) = ([SheetEntry](), false)
    try XMLScanner.parse(workbookPart, start: { name, attributes in
      if name == "workbookPr" { date1904 = ["1", "true"].contains(attributes["date1904"] ?? "") }
      if name == "sheet" { sheetList.append(SheetEntry(name: attributes["name"], relationshipID: XMLScanner.prefixed("id", in: attributes), hidden: ["hidden", "veryHidden"].contains(attributes["state"] ?? ""))) }
    })
    let relationships = try relationships(of: workbookPath)
    let context = try loadContext(relationships, date1904: date1904)
    var (tables, sheets) = ([String: (DataTablePreview?, String?)](), [SpreadsheetSheet]())
    for sheet in sheetList where !sheet.hidden {
      let target = relationships.first { $0.id == (sheet.relationshipID ?? "") }?.target
      if let target, tables[target] == nil { tables[target] = try table(target, context: context, makeTable: makeTable) }
      let resolved = target.flatMap { tables[$0] } ?? (nil, nil)
      sheets.append(SpreadsheetSheet(id: sheets.count, name: sheet.name ?? "Sheet \(sheets.count + 1)", table: resolved.0, message: resolved.1))
    }
    return sheets
  }
  private mutating func loadContext(_ relationships: [Relationship], date1904: Bool) throws(WorkbookFailure) -> WorksheetContext {
    WorksheetContext(
      sharedStrings: try archive.part(Self.part(ofType: "sharedStrings", in: relationships) ?? "xl/sharedStrings.xml").map(Self.parseSharedStrings) ?? [],
      dateStyles: try archive.part(Self.part(ofType: "styles", in: relationships) ?? "xl/styles.xml").map(Self.parseStyles) ?? [:], date1904: date1904)
  }
  private static func parseSharedStrings(_ part: [UInt8]) throws(WorkbookFailure) -> [String] {
    var (strings, current) = ([String](), nil as RunText?)
    try XMLScanner.parse(part, start: { name, _ in if name == "si" { current = RunText() } else { current?.start(name) } }, end: { name in
      if name == "si", let run = current {
        strings.append(run.text)
        current = nil
      } else { current?.end(name) }
    }, text: { current?.append($0) })
    return strings
  }
  private static func parseStyles(_ part: [UInt8]) throws(WorkbookFailure) -> [Int: ExcelDateStyle] {
    var (customFormats, cellFormats, depth, saw) = ([Int: String](), [Int](), 0, false)
    try XMLScanner.parse(part, start: { name, attributes in
      switch name {
      case "numFmt": if let id = attributes["numFmtId"].flatMap(Int.init) { customFormats[id] = attributes["formatCode"] ?? "" }
      case "cellXfs":
        if !saw { depth += 1 }
        saw = true
      case "xf" where depth > 0: cellFormats.append(attributes["numFmtId"].flatMap(Int.init) ?? 0)
      default: break
      }
    }, end: { if $0 == "cellXfs", depth > 0 { depth -= 1 } })
    return ExcelValues.dateStyles(customFormats: customFormats, cellFormats: cellFormats)
  }
  private mutating func table(_ target: String, context: WorksheetContext, makeTable: SpreadsheetTableBuilder) throws(WorkbookFailure) -> (DataTablePreview?, String?) {
    guard tableBudget.cells > 0, tableBudget.chars > 0 else { return (nil, Self.pastWorkbookLimit) }
    let parsedRecords: SpreadsheetRecords?
    do throws(WorkbookFailure) { parsedRecords = try archive.part(target).flatMap { part throws(WorkbookFailure) in try WorksheetParser(context: context).parse(part) } } catch WorkbookFailure.tooLarge { return (nil, Self.tooLargeSheet) }
    let table = parsedRecords.flatMap(makeTable)
    let (cells, chars) = table.map { table -> (Int, Int) in
      let names = table.columns.reduce(into: 0) { $0 += $1.name.utf16.count }
      return (table.columns.count * (table.rows.count + 1), table.rows.reduce(into: names) { total, row in total += row.reduce(into: 0) { $0 += $1.utf16.count } })
    } ?? (0, 0)
    guard cells <= tableBudget.cells, chars <= tableBudget.chars else {
      tableBudget.cells = 0
      return (nil, Self.pastWorkbookLimit)
    }
    (tableBudget.cells, tableBudget.chars) = (tableBudget.cells - cells, tableBudget.chars - chars)
    return (table, nil)
  }
  private mutating func relationships(of part: String) throws(WorkbookFailure) -> [Relationship] {
    guard let bytes = try archive.part(PackagePaths.relationships(of: part)) else { return [] }
    var raw: [Relationship] = []
    try XMLScanner.parse(bytes, start: { name, attributes in
      guard name == "Relationship" else { return }
      raw.append(Relationship(id: attributes["Id"] ?? "", type: attributes["Type"] ?? "", target: attributes["Target"] ?? "", external: attributes["TargetMode"] == "External"))
    })
    return raw.compactMap { relationship in
      guard !relationship.external, let path = PackagePaths.resolve(part, relationship.target) else { return nil }
      let decoded = relationship.target.removingPercentEncoding.flatMap { PackagePaths.resolve(part, $0) }
      return Relationship(id: relationship.id, type: relationship.type, target: archive.entries[path] == nil ? decoded ?? path : path, external: false)
    }
  }
  private static func part(ofType type: String, in relationships: [Relationship]) -> String? { relationships.first { $0.type.hasSuffix("/\(type)") }?.target }
}
nonisolated private final class WorksheetParser {
  private enum Field { case value, formula }
  private struct Cell {
    var reference, type, value, formula: String?
    var style: Int
    var inline: RunText?
    var field: Field?
  }
  private let context: WorksheetContext
  private var records: [[String]] = [], row: [String] = []
  private var totalRows = 0, widest = 0, keptChars = 0, nextColumn = 0
  private var rowHasValue = false
  private var cell: Cell?
  init(context: WorksheetContext) { self.context = context }
  func parse(_ part: [UInt8]) throws(WorkbookFailure) -> SpreadsheetRecords? {
    try XMLScanner.parse(part, start: { [self] in start($0, attributes: $1) }, end: { [self] in end($0) }, text: { [self] in text($0) })
    return records.isEmpty ? nil : SpreadsheetRecords(records: records, totalRows: totalRows, totalColumns: widest, description: SpreadsheetFormat.xlsx.title)
  }
  private func start(_ name: String, attributes: [String: String]) {
    switch name {
    case "row": (row, rowHasValue, nextColumn) = ([], false, 0)
    case "c": cell = Cell(reference: attributes["r"], type: attributes["t"], style: attributes["s"].flatMap(Int.init) ?? 0)
    case "v" where cell != nil && cell?.value == nil:
      cell?.value = ""
      cell?.field = .value
    case "f" where cell != nil && cell?.formula == nil:
      cell?.formula = ""
      cell?.field = .formula
    case "is" where cell != nil && cell?.inline == nil: cell?.inline = RunText()
    default: cell?.inline?.start(name)
    }
  }
  private func end(_ name: String) {
    switch name {
    case "row": endRow()
    case "c": endCell()
    case "v", "f": cell?.field = nil
    default: cell?.inline?.end(name)
    }
  }
  private func text(_ text: String) {
    guard cell != nil else { return }
    switch cell?.field {
    case .value: cell?.value? += text
    case .formula: cell?.formula? += text
    case nil: cell?.inline?.append(text)
    }
  }
  private func endCell() {
    guard let finished = cell else { return }
    cell = nil
    let column = finished.reference.flatMap(ExcelValues.columnIndex) ?? nextColumn
    nextColumn = column + 1
    let text = cellText(finished)
    guard !text.isEmpty else { return }
    (rowHasValue, widest) = (true, max(widest, column + 1))
    guard column < DataTablePreview.maxColumns else { return }
    if row.count <= column { row += repeatElement("", count: column - row.count + 1) }
    row[column] = text
  }
  private func endRow() {
    guard rowHasValue else { return }
    if !records.isEmpty { totalRows += 1 }
    guard records.count <= DataTablePreview.maxRows, keptChars <= DataTablePreview.maxChars else { return }
    if !records.isEmpty { keptChars += row.reduce(into: 0) { $0 += $1.unicodeScalars.count } }
    records.append(row)
  }
  private func cellText(_ cell: Cell) -> String {
    if cell.type == "inlineStr" { return cell.inline?.text ?? "" }
    let value = cell.value ?? ""
    if cell.type == "str", cell.value != nil { return value }
    if value.isEmpty { return cell.formula.map { $0.isEmpty ? "" : "=\($0)" } ?? "" }
    switch cell.type {
    case "s":
      guard let index = Int(value.trimmingCharacters(in: .whitespaces)), context.sharedStrings.indices.contains(index) else { return "" }
      return context.sharedStrings[index]
    case "b": return value == "1" ? "TRUE" : "FALSE"
    case "str", "e", "d": return value
    default: return numericText(value, styleIndex: cell.style)
    }
  }
  private func numericText(_ value: String, styleIndex: Int) -> String {
    guard let style = context.dateStyles[styleIndex], let serial = Double(value.trimmingCharacters(in: .whitespaces)), serial.isFinite else { return SpreadsheetText.excelNumber(value) }
    switch style {
    case .elapsed(let format): return ExcelValues.elapsedText(serial, format: format)
    case .time: return ExcelValues.serialText(serial, date1904: context.date1904, timeOnly: true)
    case .date: return ExcelValues.serialText(serial, date1904: context.date1904)
    }
  }
}
nonisolated enum WorkbookFailure: Error, Hashable {
  case unreadable(String), tooLarge
  static let damaged = Self.unreadable("This Excel workbook is damaged.")
  var message: String { if case .unreadable(let message) = self { message } else { "This workbook is too large to preview. Download it to open it." } }
}
nonisolated struct WorkbookArchive {
  struct Entry { let method, compressedSize, uncompressedSize, offset: Int }
  static let maxPartBytes = 64 * 1024 * 1024, maxWorkbookBytes = 256 * 1024 * 1024
  let bytes: [UInt8]
  let entries: [String: Entry]
  private(set) var allowance: Int
  init(bytes: [UInt8], allowance: Int = maxWorkbookBytes) throws(WorkbookFailure) { (self.bytes, self.allowance, entries) = (bytes, allowance, try Self.entries(bytes)) }
  private static func entries(_ bytes: [UInt8]) throws(WorkbookFailure) -> [String: Entry] {
    let last = bytes.count - 22
    guard let end = stride(from: last, through: max(0, last - 0xFFFF), by: -1).first(where: { uint(bytes, $0, 4) == 0x0605_4B50 }) else {
      throw .unreadable("This file isn't a readable Excel workbook. It may be password-protected or an older .xls file.")
    }
    var (entries, cursor) = ([String: Entry](), uint(bytes, end + 16, 4).map(Int.init) ?? -1)
    for _ in 0..<(uint(bytes, end + 10, 2).map(Int.init) ?? 0) {
      guard uint(bytes, cursor, 4) == 0x0201_4B50, let nameLength = uint(bytes, cursor + 28, 2).map(Int.init),
        let extra = uint(bytes, cursor + 30, 2).map(Int.init), let comment = uint(bytes, cursor + 32, 2).map(Int.init),
        cursor + 46 + nameLength <= bytes.count else { throw .damaged }
      entries[SpreadsheetText.utf8(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])] = Entry(
        method: uint(bytes, cursor + 10, 2).map(Int.init) ?? 0, compressedSize: uint(bytes, cursor + 20, 4).map(Int.init) ?? 0,
        uncompressedSize: uint(bytes, cursor + 24, 4).map(Int.init) ?? 0, offset: uint(bytes, cursor + 42, 4).map(Int.init) ?? -1)
      cursor += 46 + nameLength + extra + comment
    }
    return entries
  }
  // swiftlint:disable:next discouraged_optional_collection
  mutating func part(_ name: String) throws(WorkbookFailure) -> [UInt8]? {
    guard let entry = entries[name] else { return nil }
    guard Self.uint(bytes, entry.offset, 4) == 0x0403_4B50, let nameLength = Self.uint(bytes, entry.offset + 26, 2).map(Int.init),
      let extraLength = Self.uint(bytes, entry.offset + 28, 2).map(Int.init) else { throw .damaged }
    let limit = min(Self.maxPartBytes, allowance)
    if entry.uncompressedSize > limit { throw .tooLarge }
    let start = entry.offset + 30 + nameLength + extraLength
    guard start + entry.compressedSize <= bytes.count else { throw .damaged }
    let data = bytes[start..<(start + entry.compressedSize)]
    let part: [UInt8]
    switch entry.method {
    case 0: part = Array(data)
    case 8:
      if limit <= 0 || data.count > limit { throw .tooLarge }
      do { part = try Decompression.inflate(data, limit: limit, expected: entry.uncompressedSize) } catch {
        allowance -= limit
        throw .tooLarge
      }
    default: throw .unreadable("This workbook uses a compression the preview can't read.")
    }
    if part.count > limit { throw .tooLarge }
    allowance -= max(part.count, data.count)
    return part
  }
  private static func uint(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> UInt32? {
    offset >= 0 && offset + count <= bytes.count ? (0..<count).reduce(into: UInt32(0)) { $0 |= UInt32(bytes[offset + $1]) << (8 * $1) } : nil
  }
}
nonisolated enum PackagePaths {
  static func resolve(_ source: String, _ target: String) -> String? {
    var segments: [Substring] = target.hasPrefix("/") ? [] : Array(source.split(separator: "/", omittingEmptySubsequences: false).dropLast())
    for segment in target.split(separator: "/", omittingEmptySubsequences: false) {
      if segment == ".." {
        guard !segments.isEmpty else { return nil }
        segments.removeLast()
      } else if segment != "." && !segment.isEmpty { segments.append(segment) }
    }
    return segments.joined(separator: "/")
  }
  static func relationships(of part: String) -> String {
    let slash = part.lastIndex(of: "/")
    return "\(slash.map { part[...$0] } ?? "")_rels/\(slash.map { part[part.index(after: $0)...] } ?? Substring(part)).rels"
  }
}
nonisolated private final class XMLScanner: NSObject, XMLParserDelegate {
  private let onStart: (String, [String: String]) -> Void
  private let onEnd, onText: (String) -> Void
  init(start: @escaping (String, [String: String]) -> Void, end: @escaping (String) -> Void, text: @escaping (String) -> Void) { (onStart, onEnd, onText) = (start, end, text) }
  static func parse(_ part: [UInt8], start: @escaping (String, [String: String]) -> Void, end: @escaping (String) -> Void = { _ in }, text: @escaping (String) -> Void = { _ in }) throws(WorkbookFailure) {
    let parser = XMLParser(data: Data(utf8Declared(part)))
    let delegate = Self(start: start, end: end, text: text)
    unsafe parser.delegate = delegate
    guard withExtendedLifetime(delegate, { parser.parse() }) else { throw .damaged }
  }
  func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) { onStart(Self.localName(elementName), attributes) }
  func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) { onEnd(Self.localName(elementName)) }
  func parser(_ parser: XMLParser, foundCharacters string: String) { onText(string) }
  func parser(_ parser: XMLParser, foundCDATA block: Data) { onText(SpreadsheetText.utf8(block)) }
  static func localName(_ name: String) -> String { name.lastIndex(of: ":").map { String(name[name.index(after: $0)...]) } ?? name }
  static func prefixed(_ local: String, in attributes: [String: String]) -> String? { attributes.first { $0.key.contains(":") && localName($0.key) == local }?.value }
  private static func utf8Declared(_ part: [UInt8]) -> [UInt8] {
    guard part.starts(with: Array("<?xml".utf8)), let close = part.prefix(256).firstIndex(of: 0x3E) else { return part }
    let declaration = SpreadsheetText.utf8(part[...close]).lowercased()
    return declaration.contains("utf-16") || declaration.contains("ucs-2") ? Array(part[(close + 1)...]) : part
  }
}
nonisolated private struct RunText {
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
  mutating func append(_ string: String) { if inRun { text += string } }
}
nonisolated private struct WorksheetContext {
  let sharedStrings: [String]
  let dateStyles: [Int: ExcelDateStyle]
  let date1904: Bool
}
nonisolated enum ExcelDateStyle: Hashable { case date, time, elapsed(ExcelElapsedFormat) }
nonisolated struct ExcelElapsedFormat: Hashable {
  enum Unit: Hashable { case hours, minutes, seconds }
  let unit: Unit
  let showsSeconds: Bool
}
nonisolated enum ExcelValues {
  private static let builtInTimeFormats: Set<Int> = [18, 19, 20, 21, 45, 47]
  private static let builtInDateFormats = Set([14, 15, 16, 17, 18, 19, 20, 21, 22, 45, 46, 47]).union(27...36).union(50...58)
  private static let dayMillis = SpreadsheetText.dayMillis
  private static let epoch1900 = SpreadsheetText.days(year: 1899, month: 12, day: 30) * dayMillis
  private static let epoch1904 = SpreadsheetText.days(year: 1904, month: 1, day: 1) * dayMillis
  private static let lastDateMillis = SpreadsheetText.days(year: 10_000, month: 1, day: 1) * dayMillis
  static func bareFormat(_ code: String) -> String {
    let characters = Array(code)
    var (bare, index) = ("", 0)
    while index < characters.count {
      let character = characters[index]
      if character == "\"", let close = characters[(index + 1)...].firstIndex(of: "\"") { index = close + 1 } else if character == "\\", index + 1 < characters.count {
        index += 2
      } else if character == "[", let close = characters[(index + 1)...].firstIndex(of: "]") {
        let inner = String(characters[(index + 1)..<close])
        let lower = inner.lowercased()
        if let first = lower.first, "hms".contains(first), lower.allSatisfy({ $0 == first }) { bare += "[\(inner)]" }
        index = close + 1
      } else {
        bare.append(character)
        index += 1
      }
    }
    return bare
  }
  static func isDateFormat(_ code: String) -> Bool {
    let bare = bareFormat(code).lowercased()
    return bare.contains { "dmyhs".contains($0) } && !bare.contains("general")
  }
  static func isTimeFormat(_ code: String) -> Bool {
    let bare = bareFormat(code).lowercased()
    return bare.contains { "hs".contains($0) } && !bare.contains { "dyegb".contains($0) } && !bare.contains("mmm") && elapsedFormat(code) == nil
  }
  static func elapsedFormat(_ code: String) -> ExcelElapsedFormat? {
    var (outside, letter, rest) = ("", nil as Character?, Substring(bareFormat(code).lowercased()))
    while let start = rest.firstIndex(of: "["), let end = rest[start...].firstIndex(of: "]") {
      outside += rest[..<start]
      letter = letter ?? rest[start...].dropFirst().first
      rest = rest[rest.index(after: end)...]
    }
    outside += rest
    guard let letter else { return nil }
    let unit: ExcelElapsedFormat.Unit = letter == "h" ? .hours : letter == "m" ? .minutes : .seconds
    return ExcelElapsedFormat(unit: unit, showsSeconds: unit == .seconds || outside.contains("s"))
  }
  static func dateStyles(customFormats: [Int: String], cellFormats: [Int]) -> [Int: ExcelDateStyle] {
    var dated: [Int: ExcelDateStyle] = [:]
    for (index, id) in cellFormats.enumerated() {
      let code = customFormats[id]
      guard code.map(isDateFormat) ?? builtInDateFormats.contains(id) else { continue }
      let elapsed: ExcelElapsedFormat? = code != nil ? code.flatMap(elapsedFormat) : (id == 46 ? ExcelElapsedFormat(unit: .hours, showsSeconds: true) : nil)
      dated[index] = elapsed.map(ExcelDateStyle.elapsed) ?? ((code.map(isTimeFormat) ?? builtInTimeFormats.contains(id)) ? .time : .date)
    }
    return dated
  }
  static func serialText(_ serial: Double, date1904: Bool, timeOnly: Bool = false) -> String {
    let seconds = SpreadsheetText.round(serial * Double(dayMillis) / 1000)
    let rounded = seconds * 1000 / Double(dayMillis)
    let millis = Double(date1904 ? epoch1904 : (rounded < 60 ? epoch1900 + dayMillis : epoch1900)) + seconds * 1000
    guard serial >= 0, millis < Double(lastDateMillis) else { return SpreadsheetText.excelNumber(SpreadsheetText.number(serial)) }
    let (isoDay, time) = SpreadsheetText.civil(Int64(millis))
    let day = !date1904 && rounded.rounded(.down) == 60 ? "1900-02-29" : isoDay
    return timeOnly ? time.text : serial == serial.rounded(.down) ? day : (serial < 1 && !date1904 ? time.text : "\(day) \(time.text)")
  }
  static func elapsedText(_ days: Double, format: ExcelElapsedFormat) -> String {
    let step = format.showsSeconds ? 1.0 : 60.0
    let scaled = SpreadsheetText.round(abs(days) * 86_400 / step) * step
    guard scaled < 1e15 else { return SpreadsheetText.excelNumber(SpreadsheetText.number(days)) }
    let (total, minutes) = (Int64(scaled), Int64(scaled) / 60)
    let seconds = format.showsSeconds ? ":\(SpreadsheetText.pad(total % 60, 2))" : ""
    let text = format.unit == .hours ? "\(minutes / 60):\(SpreadsheetText.pad(minutes % 60, 2))\(seconds)"
      : format.unit == .minutes ? "\(minutes)\(seconds)" : "\(total)"
    return days < 0 ? "-\(text)" : text
  }
  static func columnIndex(_ reference: String) -> Int? {
    var index = 0
    for scalar in reference.unicodeScalars {
      guard ("A"..."Z").contains(scalar) else { break }
      index = index * 26 + Int(scalar.value) - 64
      if index > 16_384 { return nil }
    }
    return index > 0 ? index - 1 : nil
  }
}
