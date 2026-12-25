import Foundation

/// Inferred column type for a data table.
nonisolated public enum DataColumnType: String, Hashable, Sendable {
  /// Numeric values.
  case number
  /// ISO date or timestamp values.
  case date
  /// General text values.
  case text
}

/// Column metadata and precomputed sort ranks for a data table.
nonisolated public struct DataTableColumn: Hashable, Sendable, Identifiable {
  /// Zero-based column index.
  public var id: Int
  /// Column header name.
  public var name: String
  /// Inferred column type.
  public var type: DataColumnType
  /// Ascending sort rank per row (0 for empty cells).
  public var ranks: [UInt32]

  /// Creates a column definition.
  public init(id: Int, name: String, type: DataColumnType, ranks: [UInt32]) {
    self.id = id
    self.name = name
    self.type = type
    self.ranks = ranks
  }
}

/// Tabular preview for CSV, TSV, Excel, and Parquet files.
nonisolated public struct DataTablePreview: Hashable, Sendable {
  /// Columns in file order.
  public var columns: [DataTableColumn]
  /// Retained rows matching ``columns`` width.
  public var rows: [[String]]
  /// Total data rows in the file.
  public var totalRows: Int
  /// Widest column count in the file.
  public var totalColumns: Int
  /// Character encoding name.
  public var encoding: String
  /// Optional format label displayed in place of encoding.
  public var format: String?
  /// Whether text was truncated due to the preview character budget.
  public var textCut: Bool
  /// Whether the file was truncated by the server.
  public var truncated: Bool

  static let maxRows = 1000
  static let maxColumns = 500
  static let maxChars = 2_000_000
  static let maxNameChars = 1000

  /// Creates a data table preview.
  public init(
    columns: [DataTableColumn], rows: [[String]], totalRows: Int, totalColumns: Int,
    encoding: String = "utf-8", format: String? = nil, textCut: Bool = false,
    truncated: Bool = false
  ) {
    self.columns = columns
    self.rows = rows
    self.totalRows = totalRows
    self.totalColumns = totalColumns
    self.encoding = encoding
    self.format = format
    self.textCut = textCut
    self.truncated = truncated
  }

  /// Cell text at `(row, column)`, or empty string if out of bounds.
  public func cell(_ row: Int, _ column: Int) -> String {
    rows.indices.contains(row) && rows[row].indices.contains(column) ? rows[row][column] : ""
  }

  /// Summary string describing row count, column count, and format or encoding.
  public var summary: String {
    let rowCount = "\(truncated ? "At least " : "")\(Self.count(totalRows, "row"))"
    let source = format ?? (encoding == "utf-8" ? nil : encoding)
    let sourceNote = source.map { " \u{00B7} \($0)" } ?? ""
    return "\(rowCount) \u{00B7} \(Self.count(totalColumns, "column"))\(sourceNote)"
  }

  /// Note explaining omitted rows, columns, or truncated text.
  public var omissionNote: String? {
    var notes: [String] = []
    if rows.count < totalRows {
      notes.append(
        truncated
          ? "the first \(rows.count.formatted()) rows"
          : "the first \(rows.count.formatted()) of \(totalRows.formatted()) rows")
    }
    let columnsCut = columns.count < totalColumns
    if columnsCut {
      notes.append("the first \(columns.count.formatted()) of \(totalColumns.formatted()) columns")
    }
    guard !notes.isEmpty || textCut else { return nil }
    var sentences: [String] = []
    if !notes.isEmpty { sentences.append("Showing \(notes.joined(separator: " and ")).") }
    if textCut { sentences.append("Text past the preview's limit is cut short.") }
    if !truncated {
      sentences.append(
        "Download the file to see \(columnsCut || textCut ? "all of it" : "every row").")
    }
    return sentences.joined(separator: " ")
  }

  /// Formats `row` as tab-separated text with RFC-style quoting.
  public func rowText(_ row: Int) -> String {
    guard rows.indices.contains(row) else { return "" }
    return rows[row].map { cell in
      cell.contains(where: { "\t\n\r\"".contains($0) })
        ? "\"\(cell.replacing("\"", with: "\"\""))\"" : cell
    }.joined(separator: "\t")
  }

  private static func count(_ count: Int, _ noun: String) -> String {
    "\(count.formatted()) \(count == 1 ? noun : "\(noun)s")"
  }
}

/// Sort and column-filter query applied to a ``DataTablePreview``.
nonisolated public struct DataTableQuery: Hashable, Sendable {
  /// Column sort order.
  public struct Sort: Hashable, Sendable {
    /// Column index.
    public var column: Int
    /// Whether sorting ascending.
    public var ascending: Bool

    /// Creates a sort specification.
    public init(column: Int, ascending: Bool) {
      self.column = column
      self.ascending = ascending
    }
  }

  /// Substring filter applied to one column.
  public struct Filter: Hashable, Sendable, Identifiable {
    /// Column index.
    public var column: Int
    /// Filter query text.
    public var text: String

    /// Stable identifier matching ``column``.
    public var id: Int { column }

    /// Creates a column filter.
    public init(column: Int, text: String = "") {
      self.column = column
      self.text = text
    }
  }

  /// Active sort order, or `nil` for file order.
  public var sort: Sort?
  /// Active column filters.
  public var filters: [Filter]

  /// Creates a query.
  public init(sort: Sort? = nil, filters: [Filter] = []) {
    self.sort = sort
    self.filters = filters
  }

  /// Cycles column sort through ascending, descending, and file order.
  public mutating func cycleSort(_ column: Int) {
    guard let sort, sort.column == column else {
      self.sort = Sort(column: column, ascending: true)
      return
    }
    self.sort = sort.ascending ? Sort(column: column, ascending: false) : nil
  }

  /// Applies a header-requested sort order, clearing when cycling back from descending.
  public mutating func request(_ requested: Sort?) {
    if let requested, let sort, sort.column == requested.column, !sort.ascending,
      requested.ascending
    {
      self.sort = nil
    } else {
      sort = requested
    }
  }

  /// Adds a filter for `column` if not already present.
  public mutating func addFilter(_ column: Int) {
    if !filters.contains(where: { $0.column == column }) { filters.append(Filter(column: column)) }
  }

  /// Removes any filter on `column`.
  public mutating func removeFilter(_ column: Int) { filters.removeAll { $0.column == column } }

  /// Whether at least one filter contains non-whitespace text.
  public var isFiltering: Bool { filters.contains { !Self.needle($0.text).isEmpty } }

  /// Returns matching row indices in sorted order with empty cells placed last.
  public func rows(of table: DataTablePreview) -> [Int] {
    let active = filters.compactMap { filter -> (column: Int, needle: String)? in
      let text = Self.needle(filter.text)
      return text.isEmpty ? nil : (filter.column, text)
    }
    var shown = table.rows.indices.filter { row in
      active.allSatisfy { table.cell(row, $0.column).lowercased().contains($0.needle) }
    }
    guard let sort, let column = table.columns.first(where: { $0.id == sort.column }) else {
      return shown
    }
    let rank = { (row: Int) -> UInt32 in
      column.ranks.indices.contains(row) ? column.ranks[row] : 0
    }
    shown.sort { first, second in
      let (firstRank, secondRank) = (rank(first), rank(second))
      if (firstRank == 0) != (secondRank == 0) { return secondRank == 0 }
      if firstRank != secondRank {
        return sort.ascending ? firstRank < secondRank : firstRank > secondRank
      }
      return first < second
    }
    return shown
  }

  private static func needle(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

/// Case- and accent-insensitive find state across visible data table cells.
nonisolated public struct DataTableFind: Hashable, Sendable {
  /// Matching cell coordinate.
  public struct Match: Hashable, Sendable {
    /// Row index in the underlying table.
    public var row: Int
    /// Column identifier.
    public var column: Int

    /// Creates a match coordinate.
    public init(row: Int, column: Int) {
      self.row = row
      self.column = column
    }
  }

  /// Whether the find bar is visible.
  public var isShown = false
  /// Current find text.
  public var text = ""
  /// Matching cells in display order.
  public private(set) var matches: [Match] = []
  /// Index of the current match in ``matches``.
  public private(set) var current: Int?
  private var matched: Set<Match> = []

  /// Creates a closed find state.
  public init() {}

  /// Currently selected match, if any.
  public var currentMatch: Match? { current.map { matches[$0] } }

  /// Status summary for the find bar.
  public var status: String? {
    guard !Self.needle(text).isEmpty else { return nil }
    guard let current else { return "Not found" }
    return "\(current + 1) of \(matches.count.formatted())"
  }

  /// Whether the cell at `(row, column)` matches the active query.
  public func isMatch(row: Int, column: Int) -> Bool {
    matched.contains(Match(row: row, column: column))
  }

  /// Searches `rows` of `table` for ``text``.
  public mutating func search(_ table: DataTablePreview, rows: [Int]) {
    let needle = Self.needle(text)
    let previous = currentMatch
    var found: [Match] = []
    if !needle.isEmpty {
      for row in rows {
        for column in table.columns
        where table.cell(row, column.id).range(
          of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        {
          found.append(Match(row: row, column: column.id))
        }
      }
    }
    matches = found
    matched = Set(found)
    current = found.isEmpty ? nil : (previous.flatMap { found.firstIndex(of: $0) } ?? 0)
  }

  /// Advances or rewinds to the next match, wrapping around.
  public mutating func step(forward: Bool) {
    guard !matches.isEmpty else { return }
    current =
      current.map { ($0 + (forward ? 1 : matches.count - 1)) % matches.count }
      ?? (forward ? 0 : matches.count - 1)
  }

  /// Closes the find bar and clears match highlights.
  public mutating func close() {
    isShown = false
    matches = []
    matched = []
    current = nil
  }

  private static func needle(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
