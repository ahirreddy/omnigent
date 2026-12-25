public import Foundation

/// Decodes an LZO1X page using the uncompressed byte count from its header.
public typealias ParquetLZODecoder = @Sendable (Data, UInt64) -> Data?

/// Binary spreadsheet or columnar format parsed into preview tables.
nonisolated public enum SpreadsheetFormat: Hashable, Sendable {
  /// Excel workbook (`.xlsx`).
  case xlsx
  /// Apache Parquet file (`.parquet`).
  case parquet

  /// Returns the spreadsheet format inferred from `path`, if any.
  public static func of(path: String) -> Self? {
    let name = WorkspacePaths.name(of: path).lowercased()
    guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return nil }
    switch name[name.index(after: dot)...] {
    case "xlsx": return .xlsx
    case "parquet": return .parquet
    default: return nil
    }
  }

  /// Display title for the viewer header and table summary.
  public var title: String { self == .xlsx ? "Excel workbook" : "Parquet" }
}

/// Raw sheet records before column typing and ranking.
nonisolated public struct SpreadsheetRecords: Hashable, Sendable {
  /// Header row followed by kept data rows.
  public var records: [[String]]
  /// Total data row count in the sheet.
  public var totalRows: Int
  /// Total column count across the widest row.
  public var totalColumns: Int
  /// Source format description (for example `Parquet`).
  public var description: String
  /// Whether text was already truncated by the reader.
  public var textCut: Bool

  /// Creates sheet records.
  public init(
    records: [[String]], totalRows: Int, totalColumns: Int, description: String,
    textCut: Bool = false
  ) {
    self.records = records
    self.totalRows = totalRows
    self.totalColumns = totalColumns
    self.description = description
    self.textCut = textCut
  }
}

/// Converts raw spreadsheet records into a typed `DataTablePreview`.
public typealias SpreadsheetTableBuilder = @Sendable (SpreadsheetRecords) -> DataTablePreview?

/// Single workbook sheet or Parquet table entry.
nonisolated public struct SpreadsheetSheet: Hashable, Sendable, Identifiable {
  /// Zero-based sheet position.
  public var id: Int
  /// Sheet name.
  public var name: String
  /// Parsed preview table, or `nil` when empty or unreadable.
  public var table: DataTablePreview?
  /// Failure explanation when `table` is unavailable.
  public var message: String?

  /// Creates a sheet entry.
  public init(id: Int, name: String, table: DataTablePreview?, message: String? = nil) {
    self.id = id
    self.name = name
    self.table = table
    self.message = message
  }
}

/// Preview payload for an Excel workbook or Parquet file.
nonisolated public enum SpreadsheetPreview: Hashable, Sendable {
  /// Visible sheets in workbook order.
  case sheets([SpreadsheetSheet])
  /// Unreadable file explanation.
  case unreadable(String)
}

nonisolated struct SpreadsheetFailure: Error, Hashable {
  let message: String
  static let generic = Self(
    message: "This file couldn't be read. Download it to open it elsewhere.")
}

/// Reads Excel workbooks and Parquet files into `SpreadsheetPreview` tables.
nonisolated public enum SpreadsheetReader {
  /// Decodes `data` as `format` into preview sheets or an unreadable message.
  public static func read(
    _ data: Data, format: SpreadsheetFormat, truncated: Bool,
    decompressLZO: ParquetLZODecoder? = nil, makeTable: SpreadsheetTableBuilder
  ) -> SpreadsheetPreview {
    guard !truncated else {
      return .unreadable(
        "This file is larger than the preview limit, so it can't be read here. "
          + "Download it to open it.")
    }
    let bytes = [UInt8](data)
    do throws(SpreadsheetFailure) {
      switch format {
      case .xlsx: return .sheets(try WorkbookReader.read(bytes, makeTable: makeTable))
      case .parquet:
        let table = try ParquetReader.read(bytes, decompressLZO: decompressLZO).flatMap(makeTable)
        return .sheets([SpreadsheetSheet(id: 0, name: format.title, table: table)])
      }
    } catch {
      return .unreadable(error.message)
    }
  }
}

nonisolated enum SpreadsheetText {
  static let dayMillis: Int64 = 86_400_000

  static func number(_ value: Double) -> String {
    if value.isNaN { return "NaN" }
    if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
    if value == 0 { return "0" }
    let (digits, point) = shortestDigits(abs(value))
    let sign = value < 0 ? "-" : ""
    let count = digits.count
    if count <= point, point <= 21 {
      return "\(sign)\(digits)\(String(repeating: "0", count: point - count))"
    }
    if point > 0, point <= 21 { return "\(sign)\(digits.prefix(point)).\(digits.dropFirst(point))" }
    if point > -6, point <= 0 {
      return "\(sign)0.\(String(repeating: "0", count: -point))\(digits)"
    }
    let exponent = point - 1
    let mantissa = count == 1 ? digits : "\(digits.prefix(1)).\(digits.dropFirst())"
    return "\(sign)\(mantissa)e\(exponent >= 0 ? "+" : "-")\(abs(exponent))"
  }

  private static func shortestDigits(_ value: Double) -> (String, Int) {
    let text = "\(value)"
    let parts = text.split(separator: "e", maxSplits: 1)
    let whole = (parts.first.map(String.init) ?? text).split(separator: ".", maxSplits: 1)
    let integer = whole.first.map(String.init) ?? ""
    var digits = integer + (whole.count > 1 ? String(whole[1]) : "")
    var point = integer.count + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
    while digits.hasPrefix("0"), digits.count > 1 {
      digits.removeFirst()
      point -= 1
    }
    while digits.hasSuffix("0"), digits.count > 1 { digits.removeLast() }
    return (digits, point)
  }

  static func utf8(_ bytes: some Collection<UInt8>) -> String {
    // swiftlint:disable:next optional_data_string_conversion
    String(decoding: bytes, as: UTF8.self)
  }

  static func excelNumber(_ value: String) -> String {
    guard let number = Double(value.trimmingCharacters(in: .whitespaces)), number.isFinite else {
      return value
    }
    return Self.number(significant15(number))
  }

  static func significant15(_ value: Double) -> Double {
    guard value != 0 else { return value }
    let (digits, point) = shortestDigits(abs(value))
    guard digits.count > 15 else { return value }
    var kept = digits.utf8.prefix(15).map { Int($0) - 48 }
    var exponent = point
    if digits.utf8.dropFirst(15).first.map({ Int($0) - 48 >= 5 }) == true {
      var index = kept.count - 1
      while index >= 0, kept[index] == 9 {
        kept[index] = 0
        index -= 1
      }
      if index >= 0 {
        kept[index] += 1
      } else {
        kept.insert(1, at: 0)
        exponent += 1
      }
    }
    return Double("\(value < 0 ? "-" : "")0.\(kept.map(String.init).joined())e\(exponent)") ?? value
  }

  static func round(_ value: Double) -> Double { (value + 0.5).rounded(.down) }

  static func civil(_ millis: Int64) -> (date: String, time: TimeOfDay) {
    let days = millis >= 0 ? millis / dayMillis : -((-millis + dayMillis - 1) / dayMillis)
    let civil = civilDate(days)
    let monthDay = "\(pad(civil.month, 2))-\(pad(civil.day, 2))"
    let date =
      (0...9999).contains(civil.year)
      ? "\(pad(civil.year, 4))-\(monthDay)"
      : "\(civil.year < 0 ? "-" : "+")\(pad(abs(civil.year), 6))-\(monthDay)"
    return (date, TimeOfDay(millis: millis - days * dayMillis))
  }

  struct TimeOfDay {
    let millis: Int64

    var text: String {
      let seconds = millis / 1000
      return "\(pad(seconds / 3600, 2)):\(pad(seconds / 60 % 60, 2)):\(pad(seconds % 60, 2))"
    }

    var textWithMillis: String { "\(text).\(pad(millis % 1000, 3))" }
  }

  static func pad(_ value: Int64, _ width: Int, hex: Bool = false) -> String {
    let digits = String(value, radix: hex ? 16 : 10)
    return String(repeating: "0", count: max(0, width - digits.count)) + digits
  }

  static func prefix(_ text: String, utf16Count count: Int) -> String {
    guard text.utf16.count > count else { return text }
    var length = 0
    var result = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      length += scalar.utf16.count
      if length > count { break }
      result.append(scalar)
    }
    return String(result)
  }

  private static func civilDate(_ days: Int64) -> (year: Int64, month: Int64, day: Int64) {
    let shifted = days + 719_468
    let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
    let dayOfEra = shifted - era * 146_097
    let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
    let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
    let monthIndex = (5 * dayOfYear + 2) / 153
    let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
    let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
    return (yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month, day)
  }

  static func days(year: Int64, month: Int64, day: Int64) -> Int64 {
    let shiftedYear = month <= 2 ? year - 1 : year
    let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
    let yearOfEra = shiftedYear - era * 400
    let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
    return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
  }
}
