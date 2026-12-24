import Foundation

/// A Parquet value as the web's reader (hyparquet) gives it, before it is shown as text.
nonisolated enum ParquetValue {
  /// No value at all: a struct member or map value that wasn't there (JavaScript's
  /// `undefined`), left out of an object's JSON.
  case missing
  case null
  case bool(Bool)
  /// A JavaScript number: 32-bit integers, floats, doubles and decimals.
  case number(Double)
  /// A 64-bit integer (a JavaScript `bigint`), written exactly and quoted in JSON.
  case bigInt(Int64)
  case bigUnsigned(UInt64)
  case text(String)
  /// Bytes that aren't text, shown by their count.
  case bytes(Int)
  /// A date or timestamp, in milliseconds since 1970; `nil` past what a JavaScript date holds.
  case date(millis: Int64?)
  case list([Self])
  case object([ParquetField])

  /// The largest time a JavaScript date holds, either side of 1970.
  static let maxDateMillis: Int64 = 8_640_000_000_000_000

  /// A date of `millis`, or an out-of-range one.
  static func date(_ millis: Int64?) -> Self {
    .date(millis: millis.flatMap { abs($0) <= maxDateMillis ? $0 : nil })
  }
}

/// A struct member.
nonisolated struct ParquetField {
  let name: String
  let value: ParquetValue
}

/// Parquet values as the table shows them (web `parquetCellText`).
nonisolated enum ParquetText {
  /// What a nested column shows when its values are past the preview's decoding limit.
  static let skippedNested = "(too many values to preview)"

  /// `value` as a cell shows it, for example `2026-03-01` for a date column.
  /// - Parameters:
  ///   - value: The value.
  ///   - isDate: The column is a `DATE`, which shows no time.
  ///   - limit: The most characters to build for a nested value; past it the text is cut and
  ///     ends in `…`.
  /// - Returns: The text.
  static func cell(_ value: ParquetValue, isDate: Bool, limit: Int = .max) -> String {
    switch value {
    case .missing, .null: return ""
    case .bool(let flag): return flag ? "true" : "false"
    case .number(let number): return SpreadsheetText.number(number)
    case .bigInt(let integer): return String(integer)
    case .bigUnsigned(let integer): return String(integer)
    case .text(let text): return text
    case .bytes(let count): return "(\(count) bytes)"
    case .date(let millis): return dateText(millis, isDate: isDate)
    case .list, .object: return json(value, limit: limit)
    }
  }

  /// A date as an ISO date, or a date and time; a time at midnight shows as its date.
  private static func dateText(_ millis: Int64?, isDate: Bool) -> String {
    guard let millis else { return "(out-of-range date)" }
    let iso = isoText(millis)
    if isDate || iso.hasSuffix("T00:00:00.000Z") {
      return String(iso.prefix(while: { $0 != "T" }))
    }
    return iso.replacing(".000Z", with: "Z")
  }

  /// A nested value as JSON, cut at `limit` and ending in `…` past it.
  private static func json(_ value: ParquetValue, limit: Int) -> String {
    var writer = JSONText(limit: limit)
    do {
      try writer.write(value)
      return writer.text
    } catch {
      return SpreadsheetText.prefix(writer.text, utf16Count: limit) + "\u{2026}"
    }
  }

  /// `toISOString`'s text, for example `2026-03-01T12:00:00.000Z`.
  static func isoText(_ millis: Int64) -> String {
    let (date, time) = SpreadsheetText.civil(millis)
    return "\(date)T\(time.textWithMillis)Z"
  }
}

/// A nested value as JSON (web `boundedJson`), stopping once the text passes its limit: a
/// list repeating one long string can describe far more text than the file holds.
nonisolated struct JSONText {
  struct PastLimit: Error {}

  let limit: Int
  private(set) var text = ""
  private var length = 0

  init(limit: Int) {
    self.limit = limit
  }

  // swiftlint:disable:next cyclomatic_complexity
  mutating func write(_ value: ParquetValue) throws(PastLimit) {
    switch value {
    case .missing, .null: try emit("null")
    case .bool(let flag): try emit(flag ? "true" : "false")
    case .number(let number): try emit(number.isFinite ? SpreadsheetText.number(number) : "null")
    case .bigInt(let integer): try emit("\"\(integer)\"")
    case .bigUnsigned(let integer): try emit("\"\(integer)\"")
    // A long string is cut before it is quoted, so it isn't copied whole.
    case .text(let string):
      try emit(
        Self.quoted(SpreadsheetText.prefix(string, utf16Count: limit < .max ? limit + 1 : limit)))
    case .bytes(let count): try emit("\"(\(count) bytes)\"")
    case .date(let millis): try emit(millis.map { "\"\(ParquetText.isoText($0))\"" } ?? "null")
    case .list(let items):
      try emit("[")
      for (index, item) in items.enumerated() {
        if index > 0 { try emit(",") }
        try write(item)
      }
      try emit("]")
    case .object(let fields):
      try emit("{")
      var first = true
      for field in fields {
        if case .missing = field.value { continue }
        try emit("\(first ? "" : ",")\(Self.quoted(field.name)):")
        first = false
        try write(field.value)
      }
      try emit("}")
    }
  }

  private mutating func emit(_ piece: String) throws(PastLimit) {
    text += piece
    length += piece.utf16.count
    if length > limit { throw PastLimit() }
  }

  /// `JSON.stringify` of a string.
  static func quoted(_ string: String) -> String {
    var quoted = "\""
    for scalar in string.unicodeScalars {
      switch scalar {
      case "\"": quoted += "\\\""
      case "\\": quoted += "\\\\"
      case "\n": quoted += "\\n"
      case "\r": quoted += "\\r"
      case "\t": quoted += "\\t"
      case "\u{08}": quoted += "\\b"
      case "\u{0C}": quoted += "\\f"
      case let control where control.value < 0x20:
        quoted += "\\u" + SpreadsheetText.pad(Int64(control.value), 4, hex: true)
      default: quoted.unicodeScalars.append(scalar)
      }
    }
    return quoted + "\""
  }
}

// MARK: - Nested Value Assembly

/// One leaf column's levels and values, as its pages decoded them.
nonisolated struct ParquetLeafData {
  var definitions: [Int] = []
  var repetitions: [Int] = []
  var values: [ParquetValue] = []
}

/// Builds rows of nested values from leaf columns' levels, as hyparquet's `assembleLists` and
/// `assembleNested` do: lists from repetition levels, nulls from definition levels, then
/// structs, lists and maps from the schema.
nonisolated enum ParquetAssembly {
  /// A leaf's values per row, nested in a list for each non-required level of its path.
  /// - Parameters:
  ///   - data: The leaf's levels and values.
  ///   - path: The repetition of each node from the schema's root (required) to the leaf.
  /// - Returns: One value per row.
  /// - Throws: ``ParquetMalformed`` when the levels and values don't agree.
  static func lists(_ data: ParquetLeafData, path: [ParquetRepetition]) throws(ParquetMalformed)
    -> [ParquetValue]
  {
    let maxDefinition = path.dropFirst().count(where: { $0 != .required })
    let count = max(data.definitions.count, data.repetitions.count)
    guard count > 0 else { return data.values }
    var lists = OpenLists(path: path)
    var valueIndex = 0
    for index in 0..<count {
      let definition =
        data.definitions.indices.contains(index) ? data.definitions[index] : maxDefinition
      lists.close(
        repeatingAt: data.repetitions.indices.contains(index) ? data.repetitions[index] : 0)
      lists.open(definedTo: definition)
      if definition == maxDefinition {
        guard data.values.indices.contains(valueIndex) else { throw ParquetMalformed() }
        lists.append(data.values[valueIndex])
        valueIndex += 1
      } else {
        lists.append(lists.depth == path.count - 2 ? .null : .list([]))
      }
    }
    return lists.rows()
  }

  /// Replaces the leaf columns under `node` in `data` with `node`'s own values.
  /// - Parameters:
  ///   - data: Values per row, by node key.
  ///   - node: The schema node.
  ///   - depth: How many lists deep `node`'s values sit in each row.
  /// - Throws: ``ParquetMalformed`` when a child's values are missing or don't line up.
  static func nested(_ data: inout [String: [ParquetValue]], _ node: ParquetSchemaNode, depth: Int)
    throws(ParquetMalformed)
  {
    let optional = node.repetition == .optional
    let nextDepth = optional ? depth + 1 : depth
    if node.isListLike {
      var element = node.children[0]
      var elementDepth = nextDepth
      if element.children.count == 1 {
        element = element.children[0]
        elementDepth += 1
      }
      try nested(&data, element, depth: elementDepth)
      guard let values = data.removeValue(forKey: element.key) else { throw ParquetMalformed() }
      data[node.key] = optional ? flatten(values, depth: depth) : values
    } else if node.isMapLike {
      let entries = node.children[0]
      for child in entries.children { try nested(&data, child, depth: nextDepth + 1) }
      let keyNode = entries.children.first { $0.name == "key" } ?? entries.children[0]
      let valueNode = entries.children.first { $0.name == "value" } ?? entries.children[1]
      guard let keys = data.removeValue(forKey: keyNode.key),
        let values = data.removeValue(forKey: valueNode.key), keys.count == values.count
      else { throw ParquetMalformed() }
      let maps = try self.maps(keys, values, depth: nextDepth)
      data[node.key] = optional ? flatten(maps, depth: depth) : maps
    } else if !node.children.isEmpty {
      let invertDepth = node.repetition == .required ? depth : depth + 1
      var members: [(String, [ParquetValue])] = []
      for child in node.children {
        try nested(&data, child, depth: invertDepth)
        guard let values = data.removeValue(forKey: child.key) else { throw ParquetMalformed() }
        members.append((child.name, values))
      }
      let structs = try invert(members, depth: invertDepth)
      data[node.key] = optional ? flatten(structs, depth: depth) : structs
    }
  }

  /// Each value at `depth` replaced by the first item of its list (an optional level's list).
  private static func flatten(_ values: [ParquetValue], depth: Int) -> [ParquetValue] {
    values.map { value in
      guard case .list(let items) = value else { return depth > 0 ? value : .missing }
      return depth > 0 ? .list(flatten(items, depth: depth - 1)) : items.first ?? .missing
    }
  }

  /// Key and value lists paired into objects at `depth`.
  private static func maps(_ keys: [ParquetValue], _ values: [ParquetValue], depth: Int)
    throws(ParquetMalformed) -> [ParquetValue]
  {
    try zip(keys, values).map { (pair) throws(ParquetMalformed) -> ParquetValue in
      let keyItems = items(pair.0)
      let valueItems = items(pair.1)
      if depth > 0 { return .list(try maps(keyItems, valueItems, depth: depth - 1)) }
      guard case .list = pair.0 else { return .missing }
      return .object(
        keyItems.enumerated().map { index, name in
          // A key without its value maps to null.
          var item = valueItems.indices.contains(index) ? valueItems[index] : .null
          if case .missing = item { item = .null }
          return ParquetField(name: ParquetText.cell(name, isDate: false), value: item)
        })
    }
  }

  /// Members' values zipped into structs at `depth`.
  private static func invert(_ members: [(String, [ParquetValue])], depth: Int)
    throws(ParquetMalformed) -> [ParquetValue]
  {
    let length = members.first?.1.count ?? 0
    guard members.allSatisfy({ $0.1.count == length }) else { throw ParquetMalformed() }
    return try (0..<length).map { (index: Int) throws(ParquetMalformed) -> ParquetValue in
      if depth > 0 {
        return .list(try invert(members.map { ($0.0, items($0.1[index])) }, depth: depth - 1))
      }
      return .object(members.map { ParquetField(name: $0.0, value: $0.1[index]) })
    }
  }

  private static func items(_ value: ParquetValue) -> [ParquetValue] {
    if case .list(let items) = value { items } else { [] }
  }
}

/// The lists open while a leaf's levels are read, the innermost last (hyparquet's container
/// stack), with the schema depth and the definition and repetition levels reached.
nonisolated private struct OpenLists {
  let path: [ParquetRepetition]
  private var stack: [[ParquetValue]] = [[]]
  private(set) var depth = 0
  private var definitionLevel = 0
  private var repetitionLevel = 0

  init(path: [ParquetRepetition]) {
    self.path = path
  }

  private func repetition(_ index: Int) -> ParquetRepetition? {
    path.indices.contains(index) ? path[index] : nil
  }

  /// Closes the lists past the level a value repeats at.
  mutating func close(repeatingAt level: Int) {
    while depth > 0, level < repetitionLevel || repetition(depth) != .repeated {
      if repetition(depth) != .required {
        closeInnermost()
        definitionLevel -= 1
      }
      if repetition(depth) == .repeated { repetitionLevel -= 1 }
      depth -= 1
    }
  }

  /// Opens lists down to where a value is defined.
  mutating func open(definedTo definition: Int) {
    while depth < path.count - 2 || repetition(depth + 1) == .repeated,
      definitionLevel < definition || repetition(depth + 1) == .required
    {
      depth += 1
      if repetition(depth) != .required {
        stack.append([])
        definitionLevel += 1
      }
      if repetition(depth) == .repeated { repetitionLevel += 1 }
    }
  }

  mutating func append(_ value: ParquetValue) {
    stack[stack.count - 1].append(value)
  }

  /// One value per row, every list closed.
  mutating func rows() -> [ParquetValue] {
    while stack.count > 1 { closeInnermost() }
    return stack[0]
  }

  private mutating func closeInnermost() {
    let finished = stack.removeLast()
    stack[stack.count - 1].append(.list(finished))
  }
}

// MARK: - Physical Type Conversion

/// Turns a column's physical values into what the table shows, as hyparquet converts them with
/// `utf8: false`: dates and timestamps as dates, decimals scaled, 64-bit integers exact, text
/// only where the schema says so, and other bytes by their count.
nonisolated struct ParquetConverter {
  let type: ParquetPhysicalType
  let meaning: ParquetMeaning
  let typeLength: Int

  private static let dayMillis = SpreadsheetText.dayMillis
  /// The Julian day of 1970-01-01, for `INT96` timestamps.
  private static let unixJulianDay: Int64 = 2_440_588

  func value(_ raw: Int32) -> ParquetValue {
    switch meaning {
    case .date:
      let (millis, overflow) = Int64(raw).multipliedReportingOverflow(by: Self.dayMillis)
      return .date(overflow ? nil : millis)
    case .decimal(let scale): return .number(Double(raw) * pow(10, -Double(scale)))
    case .unsigned: return .number(Double(UInt32(bitPattern: raw)))
    default: return .number(Double(raw))
    }
  }

  func value(_ raw: Int64) -> ParquetValue {
    switch meaning {
    case .timestamp(let perMillisecond): return .date(raw / perMillisecond)
    case .decimal(let scale): return .number(Double(raw) * pow(10, -Double(scale)))
    case .unsigned: return .bigUnsigned(UInt64(bitPattern: raw))
    case .date:
      let (millis, overflow) = raw.multipliedReportingOverflow(by: Self.dayMillis)
      return .date(overflow ? nil : millis)
    default: return .bigInt(raw)
    }
  }

  func value(_ raw: Float) -> ParquetValue { .number(Double(raw)) }

  func value(_ raw: Double) -> ParquetValue { .number(raw) }

  func value(_ raw: Bool) -> ParquetValue { .bool(raw) }

  /// A `BYTE_ARRAY`, `FIXED_LEN_BYTE_ARRAY` or `INT96` value.
  func value(_ bytes: ArraySlice<UInt8>) -> ParquetValue {
    if type == .int96 { return int96(bytes) }
    switch meaning {
    case .string: return .text(SpreadsheetText.utf8(bytes))
    case .decimal(let scale): return .number(Self.signedBigEndian(bytes) * pow(10, -Double(scale)))
    case .uuid where bytes.count == 16: return .text(Self.uuid(bytes))
    case .float16 where bytes.count == 2: return .number(Self.half(bytes))
    default: return .bytes(bytes.count)
    }
  }

  /// Nanoseconds into the day, then the Julian day.
  private func int96(_ bytes: ArraySlice<UInt8>) -> ParquetValue {
    guard bytes.count == 12 else { return .date(nil) }
    let little = { (range: Range<Int>) in
      range.reversed().reduce(into: UInt64(0)) {
        $0 = $0 << 8 | UInt64(bytes[bytes.startIndex + $1])
      }
    }
    let nanos = Int64(bitPattern: little(0..<8))
    let day = Int64(Int32(truncatingIfNeeded: little(8..<12)))
    let (days, overflow) = (day - Self.unixJulianDay).multipliedReportingOverflow(
      by: Self.dayMillis)
    return .date(overflow ? nil : days.addingReportingOverflow(nanos / 1_000_000).partialValue)
  }

  /// A two's complement big-endian integer, as a JavaScript number (web `parseDecimal`).
  private static func signedBigEndian(_ bytes: ArraySlice<UInt8>) -> Double {
    let value = bytes.reduce(0.0) { $0 * 256 + Double($1) }
    let bits = Double(bytes.count * 8)
    return value >= pow(2, bits - 1) ? value - pow(2, bits) : value
  }

  private static func uuid(_ bytes: ArraySlice<UInt8>) -> String {
    let hex = bytes.map { SpreadsheetText.pad(Int64($0), 2, hex: true) }.joined()
    let groups = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { range in
      String(hex.dropFirst(range.lowerBound).prefix(range.count))
    }
    return groups.joined(separator: "-")
  }

  /// An IEEE half-precision float, little-endian.
  private static func half(_ bytes: ArraySlice<UInt8>) -> Double {
    let bits = Int(bytes[bytes.startIndex]) | Int(bytes[bytes.startIndex + 1]) << 8
    let sign = bits & 0x8000 != 0 ? -1.0 : 1.0
    let exponent = (bits >> 10) & 0x1F
    let fraction = Double(bits & 0x3FF)
    switch exponent {
    case 0: return sign * fraction * pow(2, -24)
    case 0x1F: return fraction == 0 ? sign * .infinity : .nan
    default: return sign * (1 + fraction / 1024) * pow(2, Double(exponent - 15))
    }
  }
}
