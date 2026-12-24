import Foundation

/// Reads a Parquet file's schema and first rows for the table preview, as the web's
/// `readParquet` does: the row count from the footer, the first 500 top-level columns, nested
/// values as JSON, and bounds on what is decoded and built.
nonisolated struct ParquetReader {
  /// The most values the selected chunks may hold: pages decode whole before the rows are cut.
  static let maxValues = 10_000_000
  /// The most uncompressed bytes the selected chunks may hold.
  static let maxBytes: Int64 = 64 * 1024 * 1024
  /// Codecs this reader decompresses: uncompressed, Snappy, gzip, Brotli, LZ4 (Hadoop frames or
  /// a raw block), Zstandard and LZ4_RAW.
  static let readableCodecs: Set<Int64> = [0, 1, 2, 4, 5, 6, 7]

  private static let notParquet = SpreadsheetFailure(
    message: "This file isn't a readable Parquet file.")
  private static let pastMemoryLimit = SpreadsheetFailure(
    message: "Reading this file would exceed the preview's memory limit. Download it to open it.")

  let bytes: [UInt8]
  let decompressLZO: ParquetLZODecoder?
  let metadata: ParquetMetadata

  /// The records of the Parquet file `bytes`, or `nil` for a file with no columns.
  /// - Parameters:
  ///   - bytes: The whole file.
  ///   - maxValues: The most values the chunks read may hold.
  ///   - decompressLZO: The host's decoder for LZO1X pages.
  /// - Returns: The records.
  /// - Throws: ``SpreadsheetFailure`` with the message to show.
  static func read(
    _ bytes: [UInt8], maxValues: Int = Self.maxValues, decompressLZO: ParquetLZODecoder? = nil
  ) throws(SpreadsheetFailure)
    -> SpreadsheetRecords?
  {
    let reader = Self(
      bytes: bytes, decompressLZO: decompressLZO,
      metadata: try footer(bytes, hasLZO: decompressLZO != nil))
    return try reader.records(maxValues: maxValues)
  }

  /// The footer: `PAR1`, the file, the Thrift footer, its length and `PAR1` again.
  private static func footer(_ bytes: [UInt8], hasLZO: Bool) throws(SpreadsheetFailure)
    -> ParquetMetadata
  {
    let magic = Array("PAR1".utf8)
    guard bytes.count >= 12, bytes.starts(with: magic), bytes.suffix(4).elementsEqual(magic)
    else { throw notParquet }
    let length = (0..<4).reduce(into: 0) { $0 |= Int(bytes[bytes.count - 8 + $1]) << (8 * $1) }
    let start = bytes.count - 8 - length
    guard start >= 4 else { throw notParquet }
    var reader = ThriftReader(bytes: bytes, position: start)
    let metadata: ParquetMetadata
    do {
      metadata = try ParquetMetadata(try reader.readStruct())
    } catch {
      throw notParquet
    }
    let codecs = metadata.rowGroups.flatMap { $0.columns.map(\.codec) }
    let supported = hasLZO ? readableCodecs.union([3]) : readableCodecs
    if let codec = codecs.first(where: { !supported.contains($0) }) {
      let names = ParquetMetadata.codecNames
      let name = names.indices.contains(Int(codec)) ? names[Int(codec)] : "codec \(codec)"
      throw SpreadsheetFailure(
        message:
          "This file is compressed with \(name), which the preview can't read yet. "
          + "Download it to open it.")
    }
    return metadata
  }

  private func records(maxValues: Int) throws(SpreadsheetFailure) -> SpreadsheetRecords? {
    guard !metadata.fields.isEmpty else { return nil }
    // Only the kept columns are read; the rest are counted.
    let columns = Array(metadata.fields.prefix(DataTablePreview.maxColumns))
    let nested = Set(
      columns.filter { $0.repetition == .repeated || !$0.children.isEmpty }.map(\.name))
    // Past the budget, skip nested columns first so flat columns can still show.
    let names = Set(columns.map(\.name))
    let skipNested = !withinReadBudget(names, maxValues: maxValues)
    let read = columns.filter { !(skipNested && nested.contains($0.name)) }
    if skipNested, !withinReadBudget(Set(read.map(\.name)), maxValues: maxValues) {
      throw Self.pastMemoryLimit
    }
    let rowCount = Int(clamping: max(0, min(metadata.rowCount, Int64(DataTablePreview.maxRows))))
    let values = try rows(of: read, count: rowCount)
    let header = columns.map(\.name)
    var records = [header]
    // Cells are built only while the text budget lasts; the row that passes it is the last
    // one built, and the table keeps or cuts it.
    var budget =
      DataTablePreview.maxChars
      - header.reduce(into: 0) { $0 += min($1.utf16.count, DataTablePreview.maxNameChars) }
    for row in 0..<rowCount where budget >= 0 {
      records.append(
        columns.map { column in
          let text =
            skipNested && nested.contains(column.name)
            ? ParquetText.skippedNested
            : ParquetText.cell(
              values[column.name]?[row] ?? .missing, isDate: column.meaning == .date,
              limit: max(budget, 0) + 1)
          budget -= text.utf16.count
          return text
        })
    }
    return SpreadsheetRecords(
      records: records, totalRows: Int(clamping: metadata.rowCount),
      totalColumns: metadata.fields.count, description: SpreadsheetFormat.parquet.title)
  }

  /// Whether the whole chunks of `columns` in the row groups the preview reads stay within the
  /// value and byte limits, since even a flat column's first page can hold more values than
  /// the rows it shows.
  private func withinReadBudget(_ columns: Set<String>, maxValues: Int) -> Bool {
    var rows: Int64 = 0
    var values: Int64 = 0
    var bytes: Int64 = 0
    for group in metadata.rowGroups where rows < Int64(DataTablePreview.maxRows) {
      guard group.rowCount >= 0 else { return false }
      guard group.rowCount > 0 else { continue }
      rows += group.rowCount
      for chunk in group.columns where columns.contains(chunk.path.first ?? "") {
        guard chunk.valueCount >= 0, chunk.uncompressedSize >= 0 else { return false }
        values += chunk.valueCount
        bytes += chunk.uncompressedSize
        if values > Int64(maxValues) || bytes > Self.maxBytes { return false }
      }
    }
    return true
  }

  /// The first `count` rows of each of `fields`, by name.
  private func rows(of fields: [ParquetSchemaNode], count: Int) throws(SpreadsheetFailure)
    -> [String: [ParquetValue]]
  {
    var rows: [String: [ParquetValue]] = [:]
    for field in fields { rows[field.name] = [] }
    guard !fields.isEmpty else { return rows }
    var read = 0
    for group in metadata.rowGroups where read < count {
      let needed = min(count - read, Int(clamping: group.rowCount))
      guard needed > 0 else { continue }
      for field in fields {
        let values = try groupRows(of: field, in: group, needed: needed)
        guard values.count >= needed else { throw .generic }
        rows[field.name, default: []] += values.prefix(needed)
      }
      read += needed
    }
    return rows
  }

  /// `field`'s values for the first `needed` rows of `group`.
  private func groupRows(of field: ParquetSchemaNode, in group: ParquetRowGroup, needed: Int)
    throws(SpreadsheetFailure) -> [ParquetValue]
  {
    let chunks = Dictionary(
      group.columns.map { ($0.path.joined(separator: "\u{1F}"), $0) },
      uniquingKeysWith: { first, _ in first })
    var data: [String: [ParquetValue]] = [:]
    do {
      for chain in field.leaves() {
        guard let column = ParquetLeafColumn(chain: chain), let chunk = chunks[column.node.key],
          !chunk.external
        else { throw ParquetPageFailure.malformed }
        let leaf = try ParquetPageReader(
          file: bytes, chunk: chunk, column: column, decompressLZO: decompressLZO
        )
        .read(rows: needed)
        data[column.node.key] = try ParquetAssembly.lists(leaf, path: column.repetitionPath)
      }
      try ParquetAssembly.nested(&data, field, depth: 0)
    } catch ParquetPageFailure.unsupportedEncoding(let name) {
      throw SpreadsheetFailure(
        message:
          "This file uses an encoding the preview can't read yet (\(name)). "
          + "Download it to open it.")
    } catch {
      throw .generic
    }
    return data[field.key] ?? []
  }
}

// MARK: - Schema & Metadata

/// A field's repetition in a Parquet schema.
nonisolated enum ParquetRepetition {
  case required
  case optional
  case repeated
}

/// A Parquet column's physical type.
nonisolated enum ParquetPhysicalType: Int64 {
  case boolean = 0
  case int32 = 1
  case int64 = 2
  case int96 = 3
  case float = 4
  case double = 5
  case byteArray = 6
  case fixedLengthByteArray = 7
}

/// What a column's values mean beyond their physical type: Parquet's converted and logical types
/// folded into what the preview shows differently.
nonisolated enum ParquetMeaning: Hashable {
  case plain
  case string
  case date
  /// A timestamp whose integers count this many units per millisecond.
  case timestamp(perMillisecond: Int64)
  case decimal(scale: Int)
  case unsigned
  case uuid
  case float16
  case list
  case map
}

/// One schema element and its children: a top-level field, a group inside one, or a leaf column.
nonisolated struct ParquetSchemaNode {
  let name: String
  let repetition: ParquetRepetition
  let physicalType: ParquetPhysicalType?
  let typeLength: Int
  let meaning: ParquetMeaning
  var children: [Self] = []
  /// The names from the top-level field down to this one.
  var path: [String] = []

  /// The node's place among the decoded columns.
  var key: String { path.joined(separator: "\u{1F}") }

  /// A `LIST`-annotated group of one repeated group (web `isListLike`).
  var isListLike: Bool {
    meaning == .list && children.count == 1 && children[0].children.count <= 1
      && children[0].repetition == .repeated
  }

  /// A `MAP`-annotated group of one repeated key and value group (web `isMapLike`).
  var isMapLike: Bool {
    guard meaning == .map, children.count == 1, children[0].repetition == .repeated,
      children[0].children.count == 2
    else { return false }
    return children[0].children.allSatisfy { $0.repetition != .repeated }
  }

  /// The leaf columns under this node, in schema order, each with the nodes leading to it.
  func leaves(from ancestors: [Self] = []) -> [[Self]] {
    let chain = ancestors + [self]
    return children.isEmpty ? [chain] : children.flatMap { $0.leaves(from: chain) }
  }
}

/// One column chunk's metadata.
nonisolated struct ParquetColumnChunk {
  let path: [String]
  let codec: Int64
  let valueCount: Int64
  let uncompressedSize: Int64
  let compressedSize: Int64
  /// Where its first page (a dictionary page when it has one) starts.
  let start: Int64
  /// The data is in another file.
  let external: Bool
}

/// One row group: its rows and its chunks, in schema leaf order.
nonisolated struct ParquetRowGroup {
  let rowCount: Int64
  let columns: [ParquetColumnChunk]
}

/// A Parquet file's footer.
nonisolated struct ParquetMetadata {
  let rowCount: Int64
  let rowGroups: [ParquetRowGroup]
  /// The top-level fields.
  let fields: [ParquetSchemaNode]

  static let codecNames = [
    "UNCOMPRESSED", "SNAPPY", "GZIP", "LZO", "BROTLI", "LZ4", "ZSTD", "LZ4_RAW",
  ]

  /// The footer decoded from its Thrift struct.
  /// - Parameter file: `FileMetaData`.
  /// - Throws: ``ThriftMalformed`` for a schema that doesn't nest as it says.
  init(_ file: ThriftStruct) throws(ThriftMalformed) {
    rowCount = file.int(3) ?? 0
    let elements = file.structures(2)
    guard let root = elements.first else { throw ThriftMalformed() }
    var index = 1
    var fields: [ParquetSchemaNode] = []
    let fieldCount = Int(root.int(5) ?? 0)
    guard fieldCount >= 0 else { throw ThriftMalformed() }
    for _ in 0..<fieldCount {
      fields.append(try Self.node(elements, at: &index, path: []))
    }
    self.fields = fields
    rowGroups = file.structures(4).map { group in
      ParquetRowGroup(
        rowCount: group.int(3) ?? 0,
        columns: group.structures(1).map(Self.chunk))
    }
  }

  private static func node(_ elements: [ThriftStruct], at index: inout Int, path: [String])
    throws(ThriftMalformed) -> ParquetSchemaNode
  {
    guard index < elements.count else { throw ThriftMalformed() }
    let element = elements[index]
    index += 1
    let name = element.string(4) ?? ""
    var node = ParquetSchemaNode(
      name: name,
      repetition: repetition(element.int(3)),
      physicalType: element.int(1).flatMap(ParquetPhysicalType.init(rawValue:)),
      typeLength: Int(element.int(2) ?? 0),
      meaning: meaning(element))
    node.path = path + [name]
    let childCount = Int(element.int(5) ?? 0)
    // Every child is a later element, so more children than elements left is malformed.
    guard childCount >= 0, childCount <= elements.count - index else { throw ThriftMalformed() }
    for _ in 0..<childCount {
      node.children.append(try Self.node(elements, at: &index, path: node.path))
    }
    return node
  }

  private static func repetition(_ value: Int64?) -> ParquetRepetition {
    switch value ?? 0 {
    case 1: .optional
    case 2: .repeated
    default: .required
    }
  }

  private static func chunk(_ chunk: ThriftStruct) -> ParquetColumnChunk {
    let meta = chunk.structure(3) ?? ThriftStruct()
    let dictionary = meta.int(11) ?? 0
    return ParquetColumnChunk(
      path: meta.list(3).compactMap {
        if case .binary(let bytes) = $0 { SpreadsheetText.utf8(bytes) } else { nil }
      },
      codec: meta.int(4) ?? -1, valueCount: meta.int(5) ?? -1,
      uncompressedSize: meta.int(6) ?? -1, compressedSize: meta.int(7) ?? -1,
      start: dictionary > 0 ? dictionary : meta.int(9) ?? -1,
      external: chunk.string(1) != nil)
  }

  /// What a schema element's values mean, from its logical type, else its converted type.
  private static func meaning(_ element: ThriftStruct) -> ParquetMeaning {
    if let logical = element.structure(10), let meaning = logicalMeaning(logical) {
      return meaning
    }
    let scale = Int(element.int(7) ?? 0)
    switch element.int(6) ?? -1 {
    case 0, 4, 19: return .string  // UTF8, ENUM, JSON
    case 1, 2: return .map  // MAP, MAP_KEY_VALUE
    case 3: return .list
    case 5: return .decimal(scale: scale)
    case 6: return .date
    case 9: return .timestamp(perMillisecond: 1)
    case 10: return .timestamp(perMillisecond: 1000)
    case 11, 12, 13, 14: return .unsigned  // UINT_8 to UINT_64
    default: return .plain
    }
  }

  private static func logicalMeaning(_ logical: ThriftStruct) -> ParquetMeaning? {
    switch logical.unionField ?? -1 {
    case 1, 4, 12: return .string  // STRING, ENUM, JSON
    case 2: return .map
    case 3: return .list
    case 5: return .decimal(scale: Int(logical.structure(5)?.int(1) ?? 0))
    case 6: return .date
    case 8:
      let unit = logical.structure(8)?.structure(2)?.unionField
      return .timestamp(perMillisecond: unit == 3 ? 1_000_000 : unit == 2 ? 1000 : 1)
    case 10:
      return logical.structure(10)?.flag(2, default: true) == false ? .unsigned : .plain
    case 14: return .uuid
    case 15: return .float16
    default: return nil
    }
  }
}

// MARK: - Page Reader

/// Why a column chunk's pages can't be read.
nonisolated enum ParquetPageFailure: Error {
  case malformed
  /// An encoding the preview doesn't decode, by name.
  case unsupportedEncoding(String)
}

/// One leaf column: its schema path and the levels its values nest in.
nonisolated struct ParquetLeafColumn {
  let node: ParquetSchemaNode
  /// The repetition of each node from the schema's root (required) to the leaf.
  let repetitionPath: [ParquetRepetition]
  let maxDefinition: Int
  let maxRepetition: Int

  /// The leaf at the end of `chain`, the nodes from a top-level field down.
  init?(chain: [ParquetSchemaNode]) {
    guard let leaf = chain.last, leaf.physicalType != nil else { return nil }
    node = leaf
    repetitionPath = [.required] + chain.map(\.repetition)
    maxDefinition = chain.count(where: { $0.repetition != .required })
    maxRepetition = chain.count(where: { $0.repetition == .repeated })
  }

  var converter: ParquetConverter {
    ParquetConverter(
      type: node.physicalType ?? .byteArray, meaning: node.meaning, typeLength: node.typeLength)
  }
}

/// Reads a column chunk's pages: dictionary, data pages v1 and v2, decompressed and decoded.
nonisolated struct ParquetPageReader {
  private static let encodingNames = [
    "PLAIN", "GROUP_VAR_INT", "PLAIN_DICTIONARY", "RLE", "BIT_PACKED", "DELTA_BINARY_PACKED",
    "DELTA_LENGTH_BYTE_ARRAY", "DELTA_BYTE_ARRAY", "RLE_DICTIONARY", "BYTE_STREAM_SPLIT",
  ]
  static func unsupported(_ encoding: Int64) -> ParquetPageFailure {
    .unsupportedEncoding(
      encodingNames.indices.contains(Int(encoding))
        ? encodingNames[Int(encoding)] : "encoding \(encoding)")
  }

  /// The most a page may decompress to.
  static let maxPageBytes = 64 * 1024 * 1024

  let file: [UInt8]
  let chunk: ParquetColumnChunk
  let column: ParquetLeafColumn
  let decompressLZO: ParquetLZODecoder?

  /// The chunk's levels and values, until `rows` rows are complete or the chunk ends.
  func read(rows: Int) throws(ParquetPageFailure) -> ParquetLeafData {
    let start = Int(clamping: chunk.start)
    let end = start + Int(clamping: chunk.compressedSize)
    guard start >= 4, chunk.compressedSize >= 0, end <= file.count else { throw .malformed }
    var data = ParquetLeafData()
    var dictionary: [ParquetValue] = []
    var position = start
    var valuesRead = 0
    while position < end, Int64(valuesRead) < chunk.valueCount, !complete(data, rows: rows) {
      var reader = ThriftReader(bytes: file, position: position)
      let header: ThriftStruct
      do {
        header = try reader.readStruct()
      } catch {
        throw .malformed
      }
      guard let size = header.int(3).map({ Int(clamping: $0) }), size >= 0,
        size <= end - reader.position
      else { throw .malformed }
      let page = file[reader.position..<(reader.position + size)]
      position = reader.position + size
      switch header.int(1) ?? -1 {
      case 2:
        dictionary = try dictionaryPage(page, header: header)
      case 0, 3:
        let count = try dataPage(page, header: header, dictionary: dictionary, into: &data)
        valuesRead += count
      default:
        continue
      }
    }
    return data
  }

  /// Whether the levels read hold `rows` complete rows: past them for repeated columns, whose
  /// last row may go on in the next page.
  private func complete(_ data: ParquetLeafData, rows: Int) -> Bool {
    if column.maxRepetition == 0 {
      return max(data.definitions.count, data.values.count) >= rows
    }
    return data.repetitions.count(where: { $0 == 0 }) > rows
  }

  private func dictionaryPage(_ page: ArraySlice<UInt8>, header: ThriftStruct)
    throws(ParquetPageFailure) -> [ParquetValue]
  {
    guard let dictionary = header.structure(7), let count = dictionary.int(1) else {
      throw .malformed
    }
    let body = try decompress(page, size: header.int(2))
    var cursor = ParquetCursor(body)
    return try plain(&cursor, count: Int(clamping: count))
  }

  /// Decodes a data page into `data`, returning how many values (nulls included) it held.
  private func dataPage(
    _ page: ArraySlice<UInt8>, header: ThriftStruct, dictionary: [ParquetValue],
    into data: inout ParquetLeafData
  ) throws(ParquetPageFailure) -> Int {
    let levels: PageLevels
    if let first = header.structure(5) {
      levels = try pageV1(page, header: header, page: first)
    } else if let second = header.structure(8) {
      levels = try pageV2(page, header: header, page: second)
    } else {
      throw .malformed
    }
    let present =
      column.maxDefinition > 0
      ? levels.definitions.count(where: { $0 == column.maxDefinition }) : levels.count
    let values = try decodeValues(
      levels.values, encoding: levels.encoding, count: present, dictionary: dictionary)
    data.definitions += levels.definitions
    data.repetitions += levels.repetitions
    data.values += values
    return levels.count
  }

  /// A data page's levels, and its values' encoding and bytes.
  private struct PageLevels {
    let count: Int
    let encoding: Int64
    let definitions: [Int]
    let repetitions: [Int]
    let values: ArraySlice<UInt8>
  }

  private func pageV1(_ bytes: ArraySlice<UInt8>, header: ThriftStruct, page: ThriftStruct)
    throws(ParquetPageFailure) -> PageLevels
  {
    let count = try valueCount(page.int(1))
    let body = try decompress(bytes, size: header.int(2))
    var cursor = ParquetCursor(body)
    let repetitions = try pageV1Levels(
      &cursor, encoding: page.int(4), max: column.maxRepetition, count: count)
    let definitions = try pageV1Levels(
      &cursor, encoding: page.int(3), max: column.maxDefinition, count: count)
    return PageLevels(
      count: count, encoding: page.int(2) ?? -1, definitions: definitions,
      repetitions: repetitions, values: cursor.rest)
  }

  private func pageV2(_ bytes: ArraySlice<UInt8>, header: ThriftStruct, page: ThriftStruct)
    throws(ParquetPageFailure) -> PageLevels
  {
    let count = try valueCount(page.int(1))
    var cursor = ParquetCursor(bytes)
    let repetitionBytes: ArraySlice<UInt8>
    let definitionBytes: ArraySlice<UInt8>
    do {
      repetitionBytes = try cursor.take(Int(clamping: page.int(6) ?? 0))
      definitionBytes = try cursor.take(Int(clamping: page.int(5) ?? 0))
    } catch {
      throw .malformed
    }
    let repetitions = try levels(repetitionBytes, max: column.maxRepetition, count: count)
    let definitions = try levels(definitionBytes, max: column.maxDefinition, count: count)
    let levelBytes = Int64(repetitionBytes.count + definitionBytes.count)
    // The levels are never compressed; the values are unless the page says otherwise.
    let values: ArraySlice<UInt8>
    if !page.flag(7, default: true) {
      values = cursor.rest
    } else {
      values = try decompress(cursor.rest, size: header.int(2).map { $0 - levelBytes })
    }
    return PageLevels(
      count: count, encoding: page.int(4) ?? -1, definitions: definitions,
      repetitions: repetitions, values: values)
  }

  /// Levels up to `max` in the RLE hybrid, without a length prefix.
  private func levels(_ bytes: ArraySlice<UInt8>, max: Int, count: Int)
    throws(ParquetPageFailure) -> [Int]
  {
    guard max > 0 else { return [] }
    do {
      return try ParquetEncodings.hybrid(bytes, bitWidth: Self.bitWidth(max), count: count)
    } catch {
      throw .malformed
    }
  }

  /// A page's value count, which can't pass the chunk's (the budget checked that).
  private func valueCount(_ count: Int64?) throws(ParquetPageFailure) -> Int {
    guard let count, count >= 0, count <= chunk.valueCount else { throw .malformed }
    return Int(count)
  }

  private func pageV1Levels(_ cursor: inout ParquetCursor, encoding: Int64?, max: Int, count: Int)
    throws(ParquetPageFailure) -> [Int]
  {
    guard max > 0 else { return [] }
    guard let encoding else { throw .malformed }
    switch encoding {
    case 3:
      let bytes: ArraySlice<UInt8>
      do {
        bytes = try cursor.take(Int(try cursor.number(bytes: 4)))
      } catch {
        throw .malformed
      }
      return try levels(bytes, max: max, count: count)
    case 4:
      do {
        return try ParquetEncodings.bitPackedLevels(&cursor, maximum: max, count: count)
      } catch {
        throw .malformed
      }
    default:
      throw Self.unsupported(encoding)
    }
  }

  /// Bits that hold every level up to `max`.
  static func bitWidth(_ max: Int) -> Int {
    max > 0 ? Int.bitWidth - max.leadingZeroBitCount : 0
  }

  private func decompress(_ page: ArraySlice<UInt8>, size: Int64?) throws(ParquetPageFailure)
    -> ArraySlice<UInt8>
  {
    guard let size, size >= 0, size <= Self.maxPageBytes else { throw .malformed }
    if chunk.codec == 0 { return page }
    do {
      let output = try decodeBlock(page, size: Int(size))
      guard output.count == Int(size) else { throw ParquetPageFailure.malformed }
      return output[...]
    } catch {
      throw .malformed
    }
  }

  private func decodeBlock(_ page: ArraySlice<UInt8>, size: Int) throws -> [UInt8] {
    switch chunk.codec {
    case 1: return try Snappy.decompress(page, limit: size)
    case 2: return try Decompression.gunzip(page, limit: size)
    case 3:
      guard let bytes = decompressLZO?(Data(page), UInt64(size)) else {
        throw ParquetPageFailure.malformed
      }
      return Array(bytes)
    case 4: return try Decompression.decode(page, size: size, format: .brotli)
    case 5: return try Decompression.hadoopLZ4(page, size: size)
    case 6: return try Decompression.zstandard(page, size: size)
    case 7: return try Decompression.decode(page, size: size, format: .lz4)
    default: throw ParquetPageFailure.malformed
    }
  }
}

// MARK: - Value Decoding

nonisolated extension ParquetPageReader {
  // A data page's present values in `encoding`.
  // swiftlint:disable:next cyclomatic_complexity
  func decodeValues(
    _ bytes: ArraySlice<UInt8>, encoding: Int64, count: Int, dictionary: [ParquetValue]
  ) throws(ParquetPageFailure) -> [ParquetValue] {
    let converter = column.converter
    var cursor = ParquetCursor(bytes)
    do {
      switch encoding {
      case 0:
        return try plain(&cursor, count: count)
      case 2, 8:
        return try dictionaryValues(bytes, count: count, dictionary: dictionary)
      case 3 where converter.type == .boolean:
        let length = Int(try cursor.number(bytes: 4))
        return try ParquetEncodings.hybrid(try cursor.take(length), bitWidth: 1, count: count)
          .map { converter.value($0 == 1) }
      case 5:
        let integers = try ParquetEncodings.deltaBinaryPacked(&cursor)
        guard integers.count >= count else { throw ParquetMalformed() }
        return integers.prefix(count).map {
          converter.type == .int32
            ? converter.value(Int32(truncatingIfNeeded: $0)) : converter.value($0)
        }
      case 6:
        return try ParquetEncodings.deltaLengthByteArray(&cursor).prefix(count).map {
          converter.value($0)
        }
      case 7:
        return try ParquetEncodings.deltaByteArray(&cursor).prefix(count).map {
          converter.value($0)
        }
      case 9:
        return try streamSplit(bytes, count: count)
      default:
        throw Self.unsupported(encoding)
      }
    } catch let failure as ParquetPageFailure {
      throw failure
    } catch {
      throw .malformed
    }
  }

  private func dictionaryValues(_ bytes: ArraySlice<UInt8>, count: Int, dictionary: [ParquetValue])
    throws(ParquetMalformed) -> [ParquetValue]
  {
    guard count > 0 else { return [] }
    guard let width = bytes.first else { throw ParquetMalformed() }
    let indices = try ParquetEncodings.hybrid(bytes.dropFirst(), bitWidth: Int(width), count: count)
    return try indices.map { (index: Int) throws(ParquetMalformed) -> ParquetValue in
      guard dictionary.indices.contains(index) else { throw ParquetMalformed() }
      return dictionary[index]
    }
  }

  /// `BYTE_STREAM_SPLIT` values, each reassembled and read as `PLAIN`.
  private func streamSplit(_ bytes: ArraySlice<UInt8>, count: Int) throws(ParquetPageFailure)
    -> [ParquetValue]
  {
    let width: Int =
      switch column.converter.type {
      case .int32, .float: 4
      case .int64, .double: 8
      case .fixedLengthByteArray: column.node.typeLength
      default: 0
      }
    do {
      let values = try ParquetEncodings.byteStreamSplit(bytes, width: width, count: count)
      var cursor = ParquetCursor(ArraySlice(values.flatMap(\.self)))
      return try plain(&cursor, count: count)
    } catch {
      throw .malformed
    }
  }

  /// `count` `PLAIN` values of the column's type.
  func plain(_ cursor: inout ParquetCursor, count: Int) throws(ParquetPageFailure)
    -> [ParquetValue]
  {
    let converter = column.converter
    // Every value takes at least a byte (a bit for booleans), so a count past them is malformed.
    let smallest = converter.type == .boolean ? 0 : 1
    guard count >= 0, count * smallest <= cursor.remaining else { throw .malformed }
    var values: [ParquetValue] = []
    values.reserveCapacity(count)
    do {
      if converter.type == .boolean {
        let bits = try cursor.take((count + 7) / 8)
        return ParquetEncodings.unpack(bits, bitWidth: 1, count: count).map {
          converter.value($0 == 1)
        }
      }
      for _ in 0..<count { values.append(try plainValue(&cursor, converter: converter)) }
    } catch {
      throw .malformed
    }
    return values
  }

  private func plainValue(_ cursor: inout ParquetCursor, converter: ParquetConverter)
    throws(ParquetMalformed) -> ParquetValue
  {
    switch converter.type {
    case .boolean:
      return converter.value((try cursor.take(1).first ?? 0) & 1 == 1)
    case .int32:
      return converter.value(Int32(truncatingIfNeeded: try cursor.number(bytes: 4)))
    case .int64:
      return converter.value(Int64(bitPattern: try cursor.number(bytes: 8)))
    case .int96:
      return converter.value(try cursor.take(12))
    case .float:
      return converter.value(Float(bitPattern: UInt32(try cursor.number(bytes: 4))))
    case .double:
      return converter.value(Double(bitPattern: try cursor.number(bytes: 8)))
    case .byteArray:
      return converter.value(try cursor.take(Int(try cursor.number(bytes: 4))))
    case .fixedLengthByteArray:
      return converter.value(try cursor.take(converter.typeLength))
    }
  }
}

// MARK: - Encodings

/// A page Parquet's encodings can't decode: malformed, or past its own bounds.
nonisolated struct ParquetMalformed: Error {}

/// Reads little-endian numbers and varints from a page's bytes.
nonisolated struct ParquetCursor {
  let bytes: ArraySlice<UInt8>
  private(set) var position: Int

  init(_ bytes: ArraySlice<UInt8>) {
    self.bytes = bytes
    position = bytes.startIndex
  }

  var remaining: Int { bytes.endIndex - position }
  var rest: ArraySlice<UInt8> { bytes[position...] }

  mutating func take(_ count: Int) throws(ParquetMalformed) -> ArraySlice<UInt8> {
    guard count >= 0, count <= remaining else { throw ParquetMalformed() }
    defer { position += count }
    return bytes[position..<(position + count)]
  }

  /// A little-endian unsigned number of `count` bytes (at most eight).
  mutating func number(bytes count: Int) throws(ParquetMalformed) -> UInt64 {
    try take(count).reversed().reduce(into: UInt64(0)) { $0 = $0 << 8 | UInt64($1) }
  }

  mutating func varint() throws(ParquetMalformed) -> UInt64 {
    var value: UInt64 = 0
    for shift in stride(from: UInt64(0), to: 64, by: 7) {
      let next = try take(1).first ?? 0
      value |= UInt64(next & 0x7F) << shift
      if next & 0x80 == 0 { return value }
    }
    throw ParquetMalformed()
  }

  mutating func zigzag() throws(ParquetMalformed) -> Int64 {
    let value = try varint()
    return Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1)
  }
}

/// Parquet's value and level encodings.
nonisolated enum ParquetEncodings {
  /// Legacy v1 levels start at the high bit and pad only the last byte. No length prefix.
  static func bitPackedLevels(_ cursor: inout ParquetCursor, maximum: Int, count: Int)
    throws(ParquetMalformed) -> [Int]
  {
    let width = ParquetPageReader.bitWidth(maximum)
    guard width > 0, count >= 0, count <= (Int.max - 7) / width else { throw ParquetMalformed() }
    let bytes = try cursor.take((count * width + 7) / 8)
    var result: [Int] = []
    result.reserveCapacity(count)
    var bit = 0
    for _ in 0..<count {
      var level = 0
      for _ in 0..<width {
        let byte = bytes[bytes.startIndex + bit / 8]
        level = (level << 1) | Int((byte >> (7 - bit % 8)) & 1)
        bit += 1
      }
      guard level <= maximum else { throw ParquetMalformed() }
      result.append(level)
    }
    return result
  }

  /// The RLE and bit-packed hybrid (levels, dictionary indices and booleans).
  /// - Parameters:
  ///   - bytes: The encoded runs, without a length prefix.
  ///   - bitWidth: Bits per value.
  ///   - count: Values to read.
  /// - Returns: The values.
  /// - Throws: ``ParquetMalformed`` when the runs end early.
  static func hybrid(_ bytes: ArraySlice<UInt8>, bitWidth: Int, count: Int) throws(ParquetMalformed)
    -> [Int]
  {
    guard (0...32).contains(bitWidth) else { throw ParquetMalformed() }
    var cursor = ParquetCursor(bytes)
    var values: [Int] = []
    values.reserveCapacity(count)
    while values.count < count {
      let header = try cursor.varint()
      let left = count - values.count
      if header & 1 == 1 {
        let groups = Int(clamping: header >> 1)
        let packed = try cursor.take(
          min(min(groups, cursor.remaining) * bitWidth, cursor.remaining))
        values += unpack(
          packed, bitWidth: bitWidth, count: groups >= left ? left : min(groups * 8, left))
      } else {
        let run = Int(clamping: header >> 1)
        let value = Int(try cursor.number(bytes: (bitWidth + 7) / 8))
        values += repeatElement(value, count: min(run, left))
      }
    }
    return values
  }

  /// `count` values of `bitWidth` bits, packed from the lowest bit up.
  static func unpack(_ bytes: ArraySlice<UInt8>, bitWidth: Int, count: Int) -> [Int] {
    guard bitWidth > 0 else { return Array(repeating: 0, count: count) }
    var values: [Int] = []
    values.reserveCapacity(count)
    var bit = 0
    let mask = (1 << bitWidth) - 1
    for _ in 0..<count {
      var value = 0
      var taken = 0
      while taken < bitWidth {
        let index = bytes.startIndex + (bit + taken) / 8
        guard index < bytes.endIndex else { break }
        let offset = (bit + taken) % 8
        let available = min(8 - offset, bitWidth - taken)
        value |= (Int(bytes[index]) >> offset & ((1 << available) - 1)) << taken
        taken += available
      }
      values.append(value & mask)
      bit += bitWidth
    }
    return values
  }

  /// `DELTA_BINARY_PACKED` integers, and where they end.
  static func deltaBinaryPacked(_ cursor: inout ParquetCursor) throws(ParquetMalformed) -> [Int64] {
    let blockSize = Int(clamping: try cursor.varint())
    let miniblocks = Int(clamping: try cursor.varint())
    let total = Int(clamping: try cursor.varint())
    var value = try cursor.zigzag()
    guard miniblocks > 0, blockSize > 0, blockSize.isMultiple(of: miniblocks), total <= 1 << 30
    else { throw ParquetMalformed() }
    let perMiniblock = blockSize / miniblocks
    var values: [Int64] = total > 0 ? [value] : []
    while values.count < total {
      let minDelta = try cursor.zigzag()
      let widths = try cursor.take(miniblocks)
      for width in widths {
        // Miniblocks past the last value store no data, only their width.
        guard values.count < total else { break }
        guard width <= 64 else { throw ParquetMalformed() }
        let packed = try cursor.take(perMiniblock * Int(width) / 8)
        for delta in unpack64(packed, bitWidth: Int(width), count: perMiniblock)
        where values.count < total {
          value = value &+ minDelta &+ Int64(bitPattern: delta)
          values.append(value)
        }
      }
    }
    return values
  }

  /// Like ``unpack(_:bitWidth:count:)`` for widths up to 64 bits.
  private static func unpack64(_ bytes: ArraySlice<UInt8>, bitWidth: Int, count: Int) -> [UInt64] {
    guard bitWidth > 0 else { return Array(repeating: 0, count: count) }
    var values: [UInt64] = []
    values.reserveCapacity(count)
    var bit = 0
    for _ in 0..<count {
      var value: UInt64 = 0
      for offset in 0..<min(bitWidth, 64) {
        let index = bytes.startIndex + (bit + offset) / 8
        guard index < bytes.endIndex else { break }
        let set = UInt64(bytes[index] >> UInt8((bit + offset) % 8)) & 1
        value |= set << UInt64(offset)
      }
      values.append(value)
      bit += bitWidth
    }
    return values
  }

  /// `DELTA_LENGTH_BYTE_ARRAY` values: their lengths, then their bytes back to back.
  static func deltaLengthByteArray(_ cursor: inout ParquetCursor) throws(ParquetMalformed)
    -> [ArraySlice<UInt8>]
  {
    let lengths = try deltaBinaryPacked(&cursor)
    var values: [ArraySlice<UInt8>] = []
    values.reserveCapacity(lengths.count)
    for length in lengths { values.append(try cursor.take(Int(clamping: length))) }
    return values
  }

  /// `DELTA_BYTE_ARRAY` values: each shares a prefix with the one before it.
  static func deltaByteArray(_ cursor: inout ParquetCursor) throws(ParquetMalformed)
    -> [ArraySlice<UInt8>]
  {
    let prefixes = try deltaBinaryPacked(&cursor)
    let suffixes = try deltaLengthByteArray(&cursor)
    guard prefixes.count == suffixes.count else { throw ParquetMalformed() }
    var previous: [UInt8] = []
    var values: [ArraySlice<UInt8>] = []
    values.reserveCapacity(suffixes.count)
    for (prefix, suffix) in zip(prefixes, suffixes) {
      guard prefix >= 0, prefix <= previous.count else { throw ParquetMalformed() }
      previous = Array(previous.prefix(Int(prefix))) + suffix
      values.append(previous[...])
    }
    return values
  }

  /// `BYTE_STREAM_SPLIT` values of `width` bytes: byte `k` of every value, then byte `k + 1`.
  static func byteStreamSplit(_ bytes: ArraySlice<UInt8>, width: Int, count: Int)
    throws(ParquetMalformed) -> [ArraySlice<UInt8>]
  {
    guard width > 0, width * count <= bytes.count else { throw ParquetMalformed() }
    let base = bytes.startIndex
    return (0..<count).map { index in
      ArraySlice((0..<width).map { stream in bytes[base + stream * count + index] })
    }
  }
}
