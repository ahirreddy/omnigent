import Compression
import libzstd

// MARK: - Decompression

/// Why a deflate stream wasn't inflated.
nonisolated enum DecompressionFailure: Error {
  /// It inflates past the limit it was given.
  case tooLarge
  /// Its gzip or zlib header is missing or broken.
  case malformed
}

/// The decompressors the spreadsheet readers use: raw deflate (zip parts), gzip, Snappy, LZ4 and
/// Brotli, and Zstandard (Parquet pages).
nonisolated enum Decompression {
  /// A block format whose page declares its decoded size, decoded by the Compression framework.
  enum Block {
    /// A raw LZ4 block (Parquet's `LZ4_RAW`).
    case lz4
    /// A Brotli stream (Parquet's `BROTLI`).
    case brotli

    fileprivate var algorithm: compression_algorithm {
      switch self {
      case .lz4: COMPRESSION_LZ4_RAW
      case .brotli: COMPRESSION_BROTLI
      }
    }
  }

  /// The bytes of `input`, which must decode to exactly `size` bytes.
  /// - Parameters:
  ///   - input: The compressed block.
  ///   - size: The size the page declares.
  ///   - format: The block's format.
  /// - Returns: The decoded bytes.
  /// - Throws: ``DecompressionFailure/malformed`` when the block decodes to another size.
  static func decode(_ input: ArraySlice<UInt8>, size: Int, format: Block)
    throws(DecompressionFailure) -> [UInt8]
  {
    guard size > 0 else { return [] }
    // One spare byte: a block holding more than it declares fills it and fails.
    var output = [UInt8](repeating: 0, count: size + 1)
    let written = output.withUnsafeMutableBufferPointer { destination in
      input.withUnsafeBufferPointer { source -> Int in
        guard let target = destination.baseAddress, let origin = source.baseAddress else {
          return 0
        }
        return unsafe compression_decode_buffer(
          target, destination.count, origin, source.count, nil, format.algorithm)
      }
    }
    guard written == size else { throw .malformed }
    output.removeLast()
    return output
  }

  /// Decodes a Zstandard frame into the page's bounded, prevalidated output size.
  static func zstandard(_ input: ArraySlice<UInt8>, size: Int) throws(DecompressionFailure)
    -> [UInt8]
  {
    guard size >= 0, !input.isEmpty else { throw .malformed }
    var output = [UInt8](repeating: 0, count: size)
    let written = output.withUnsafeMutableBytes { destination in
      input.withUnsafeBytes { source in
        unsafe ZSTD_decompress(
          destination.baseAddress, destination.count, source.baseAddress, source.count)
      }
    }
    guard ZSTD_isError(written) == 0, written == size else { throw .malformed }
    return output
  }

  /// Parquet's older `LZ4` pages: Hadoop's frames (each block after its decoded and encoded
  /// sizes, big-endian), else one raw block, as Arrow reads them.
  /// - Parameters:
  ///   - input: The page.
  ///   - size: The size the page declares.
  /// - Returns: The decoded bytes.
  /// - Throws: ``DecompressionFailure/malformed`` when neither reading fits.
  static func hadoopLZ4(_ input: ArraySlice<UInt8>, size: Int) throws(DecompressionFailure)
    -> [UInt8]
  {
    do {
      return try hadoopFrames(input, size: size)
    } catch {
      return try decode(input, size: size, format: .lz4)
    }
  }

  private static func hadoopFrames(_ input: ArraySlice<UInt8>, size: Int)
    throws(DecompressionFailure) -> [UInt8]
  {
    var output: [UInt8] = []
    var position = input.startIndex
    let bigEndian = { (start: Int) -> Int in
      input[start..<(start + 4)].reduce(0) { $0 << 8 | Int($1) }
    }
    while position < input.endIndex {
      guard input.endIndex - position >= 8 else { throw .malformed }
      let decoded = bigEndian(position)
      let encoded = bigEndian(position + 4)
      position += 8
      guard encoded <= input.endIndex - position, decoded <= size - output.count else {
        throw .malformed
      }
      output.append(
        contentsOf: try decode(input[position..<(position + encoded)], size: decoded, format: .lz4))
      position += encoded
    }
    guard output.count == size else { throw .malformed }
    return output
  }

  /// The output of the raw deflate stream `input`, at most `limit` bytes.
  /// - Parameters:
  ///   - input: The deflate stream; anything after its end is ignored.
  ///   - limit: The most bytes it may inflate to.
  ///   - expected: The size the container declares, where to start the output buffer.
  /// - Returns: The inflated bytes.
  /// - Throws: ``DecompressionFailure/tooLarge`` past `limit`.
  static func inflate(_ input: ArraySlice<UInt8>, limit: Int, expected: Int = 0)
    throws(DecompressionFailure) -> [UInt8]
  {
    guard limit >= 0 else { throw .tooLarge }
    guard !input.isEmpty else { return [] }
    // A declared size can understate; the buffer grows until the output fits or passes the limit.
    var capacity = min(max(expected, 64 * 1024), limit) + 1
    while true {
      var output = [UInt8](repeating: 0, count: capacity)
      let written = decode(input, into: &output)
      if written < capacity {
        output.removeSubrange(written...)
        return output
      }
      guard capacity <= limit else { throw .tooLarge }
      capacity = min(capacity * 4, limit + 1)
    }
  }

  /// A gzip member's (or zlib stream's) inflated bytes, at most `limit`.
  /// - Parameters:
  ///   - input: The compressed bytes.
  ///   - limit: The most bytes it may inflate to.
  /// - Returns: The inflated bytes.
  /// - Throws: ``DecompressionFailure`` past `limit` or without a gzip or zlib header.
  static func gunzip(_ input: ArraySlice<UInt8>, limit: Int) throws(DecompressionFailure)
    -> [UInt8]
  {
    guard let start = deflateStart(input) else { throw .malformed }
    return try inflate(input[start...], limit: limit, expected: limit)
  }

  /// Where the deflate stream starts after a gzip or zlib header.
  private static func deflateStart(_ input: ArraySlice<UInt8>) -> Int? {
    let base = input.startIndex
    let byte = { (offset: Int) -> Int? in
      input.indices.contains(base + offset) ? Int(input[base + offset]) : nil
    }
    // zlib: a deflate method byte whose header checksums.
    if let first = byte(0), let second = byte(1), first & 0x0F == 8,
      (first << 8 | second).isMultiple(of: 31)
    {
      return base + 2
    }
    guard byte(0) == 0x1F, byte(1) == 0x8B, byte(2) == 8, let flags = byte(3) else { return nil }
    var offset = 10
    if flags & 0x04 != 0 {
      guard let low = byte(offset), let high = byte(offset + 1) else { return nil }
      offset += 2 + (low | high << 8)
    }
    // The name and the comment end in a zero byte.
    for flag in [0x08, 0x10] where flags & flag != 0 {
      while let value = byte(offset), value != 0 { offset += 1 }
      offset += 1
    }
    if flags & 0x02 != 0 { offset += 2 }
    return base + offset <= input.endIndex ? base + offset : nil
  }

  /// Inflates `input` into `output`, returning the bytes written (all of `output` when the
  /// stream holds more).
  private static func decode(_ input: ArraySlice<UInt8>, into output: inout [UInt8]) -> Int {
    output.withUnsafeMutableBufferPointer { destination in
      input.withUnsafeBufferPointer { source in
        guard let target = destination.baseAddress, let origin = source.baseAddress else {
          return 0
        }
        return unsafe compression_decode_buffer(
          target, destination.count, origin, source.count, nil, COMPRESSION_ZLIB)
      }
    }
  }
}

/// A Snappy block's bytes (the raw format Parquet pages use).
nonisolated enum Snappy {
  /// A malformed block.
  struct Malformed: Error {}

  /// The block `input` decompressed.
  /// - Parameters:
  ///   - input: The block.
  ///   - limit: The most bytes it may hold.
  /// - Returns: The bytes.
  /// - Throws: ``Malformed`` for a broken block or one past `limit`.
  static func decompress(_ input: ArraySlice<UInt8>, limit: Int) throws(Malformed) -> [UInt8] {
    var reader = SnappyCursor(input: input)
    let length = try reader.varint()
    guard length <= limit else { throw Malformed() }
    var output: [UInt8] = []
    output.reserveCapacity(length)
    while !reader.atEnd {
      let tag = Int(try reader.byte())
      if tag & 3 == 0 {
        try reader.literal(tag: tag, into: &output)
      } else {
        let (count, offset) = try reader.copy(tag: tag)
        guard offset > 0, offset <= output.count, output.count + count <= length else {
          throw Malformed()
        }
        // A copy may overlap what it writes, so bytes go one at a time.
        let start = output.count - offset
        for index in 0..<count { output.append(output[start + index]) }
      }
      guard output.count <= length else { throw Malformed() }
    }
    guard output.count == length else { throw Malformed() }
    return output
  }
}

/// Reads a Snappy block's elements.
nonisolated private struct SnappyCursor {
  let input: ArraySlice<UInt8>
  var position: Int

  init(input: ArraySlice<UInt8>) {
    self.input = input
    position = input.startIndex
  }

  var atEnd: Bool { position >= input.endIndex }

  mutating func byte() throws(Snappy.Malformed) -> UInt8 {
    guard position < input.endIndex else { throw Snappy.Malformed() }
    defer { position += 1 }
    return input[position]
  }

  mutating func varint() throws(Snappy.Malformed) -> Int {
    var value = 0
    for shift in stride(from: 0, to: 35, by: 7) {
      let next = try byte()
      value |= Int(next & 0x7F) << shift
      if next & 0x80 == 0 { return value }
    }
    throw Snappy.Malformed()
  }

  /// A little-endian number of `count` bytes.
  mutating func number(bytes count: Int) throws(Snappy.Malformed) -> Int {
    var value = 0
    for index in 0..<count { value |= Int(try byte()) << (8 * index) }
    return value
  }

  mutating func literal(tag: Int, into output: inout [UInt8]) throws(Snappy.Malformed) {
    var length = tag >> 2
    if length >= 60 { length = try number(bytes: length - 59) }
    length += 1
    guard length <= input.endIndex - position else { throw Snappy.Malformed() }
    output.append(contentsOf: input[position..<(position + length)])
    position += length
  }

  /// A copy's length and how far back it starts.
  mutating func copy(tag: Int) throws(Snappy.Malformed) -> (Int, Int) {
    switch tag & 3 {
    case 1:
      let length = 4 + ((tag >> 2) & 7)
      return (length, (tag >> 5) << 8 | Int(try byte()))
    case 2:
      return ((tag >> 2) + 1, try number(bytes: 2))
    default:
      return ((tag >> 2) + 1, try number(bytes: 4))
    }
  }
}

// MARK: - Thrift Compact Protocol

/// Malformed or unsupported Thrift data.
nonisolated struct ThriftMalformed: Error {}

/// A value read with Thrift's compact protocol, which Parquet's footer and page headers use.
nonisolated enum ThriftValue {
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case binary(ArraySlice<UInt8>)
  case list([Self])
  case structure(ThriftStruct)
  /// A map's entries; Parquet's structures read here hold none, so only their count is kept.
  case map(Int)
}

/// A Thrift struct's fields by id.
nonisolated struct ThriftStruct {
  var fields: [Int16: ThriftValue] = [:]

  func int(_ id: Int16) -> Int64? {
    if case .int(let value) = fields[id] { value } else { nil }
  }

  /// A boolean field, or `fallback` when it isn't set.
  func flag(_ id: Int16, default fallback: Bool) -> Bool {
    if case .bool(let value) = fields[id] { value } else { fallback }
  }

  func string(_ id: Int16) -> String? {
    if case .binary(let bytes) = fields[id] { SpreadsheetText.utf8(bytes) } else { nil }
  }

  func structure(_ id: Int16) -> Self? {
    if case .structure(let value) = fields[id] { value } else { nil }
  }

  func list(_ id: Int16) -> [ThriftValue] {
    if case .list(let values) = fields[id] { values } else { [] }
  }

  func structures(_ id: Int16) -> [Self] {
    list(id).compactMap { if case .structure(let value) = $0 { value } else { nil } }
  }

  /// The id of a union's set field, for example a logical type's.
  var unionField: Int16? { fields.keys.min() }
}

/// Reads Thrift compact-protocol structs from bytes.
nonisolated struct ThriftReader {
  private let bytes: [UInt8]
  /// Where the next value starts.
  private(set) var position: Int

  init(bytes: [UInt8], position: Int) {
    self.bytes = bytes
    self.position = position
  }

  /// The struct at ``position``, which moves past it.
  mutating func readStruct() throws(ThriftMalformed) -> ThriftStruct {
    try structure(depth: 0)
  }

  private mutating func structure(depth: Int) throws(ThriftMalformed) -> ThriftStruct {
    guard depth < 32 else { throw ThriftMalformed() }
    var result = ThriftStruct()
    var fieldID: Int16 = 0
    while true {
      let header = try byte()
      if header == 0 { return result }
      let delta = Int16(header >> 4)
      fieldID = delta == 0 ? Int16(truncatingIfNeeded: zigzag(try varint())) : fieldID &+ delta
      let type = header & 0x0F
      switch type {
      case 1: result.fields[fieldID] = .bool(true)
      case 2: result.fields[fieldID] = .bool(false)
      default: result.fields[fieldID] = try value(type: type, depth: depth)
      }
    }
  }

  private mutating func value(type: UInt8, depth: Int) throws(ThriftMalformed) -> ThriftValue {
    switch type {
    case 1, 2: return .bool(try byte() == 1)
    case 3: return .int(Int64(Int8(bitPattern: try byte())))
    case 4, 5, 6: return .int(zigzag(try varint()))
    case 7: return .double(Double(bitPattern: try fixed64()))
    case 8: return .binary(try binary())
    case 9, 10: return .list(try list(depth: depth))
    case 11: return .map(try skipMap(depth: depth))
    case 12: return .structure(try structure(depth: depth + 1))
    default: throw ThriftMalformed()
    }
  }

  private mutating func list(depth: Int) throws(ThriftMalformed) -> [ThriftValue] {
    let header = try byte()
    let shortCount = Int(header >> 4)
    let count = shortCount == 15 ? Int(try varint()) : shortCount
    // Every element takes at least a byte, so a count past the bytes left is malformed.
    guard count >= 0, count <= bytes.count - position else { throw ThriftMalformed() }
    var values: [ThriftValue] = []
    values.reserveCapacity(count)
    for _ in 0..<count { values.append(try value(type: header & 0x0F, depth: depth + 1)) }
    return values
  }

  private mutating func skipMap(depth: Int) throws(ThriftMalformed) -> Int {
    let count = Int(try varint())
    guard count >= 0, count <= bytes.count - position else { throw ThriftMalformed() }
    guard count > 0 else { return 0 }
    let types = try byte()
    for _ in 0..<count {
      _ = try value(type: types >> 4, depth: depth + 1)
      _ = try value(type: types & 0x0F, depth: depth + 1)
    }
    return count
  }

  private mutating func binary() throws(ThriftMalformed) -> ArraySlice<UInt8> {
    let length = try varint()
    guard length <= UInt64(bytes.count - position) else { throw ThriftMalformed() }
    let end = position + Int(length)
    defer { position = end }
    return bytes[position..<end]
  }

  private mutating func byte() throws(ThriftMalformed) -> UInt8 {
    guard position < bytes.count else { throw ThriftMalformed() }
    defer { position += 1 }
    return bytes[position]
  }

  private mutating func varint() throws(ThriftMalformed) -> UInt64 {
    var value: UInt64 = 0
    for shift in stride(from: UInt64(0), to: 64, by: 7) {
      let next = try byte()
      value |= UInt64(next & 0x7F) << shift
      if next & 0x80 == 0 { return value }
    }
    throw ThriftMalformed()
  }

  private mutating func fixed64() throws(ThriftMalformed) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(try byte()) << (8 * UInt64(index)) }
    return value
  }

  private func zigzag(_ value: UInt64) -> Int64 {
    Int64(bitPattern: value >> 1) ^ -Int64(bitPattern: value & 1)
  }
}
