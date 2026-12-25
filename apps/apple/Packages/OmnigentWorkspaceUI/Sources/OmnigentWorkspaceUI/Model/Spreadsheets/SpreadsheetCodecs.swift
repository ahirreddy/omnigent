import Compression
import libzstd

nonisolated enum DecompressionFailure: Error { case tooLarge, malformed }
nonisolated enum Decompression {
  enum Block { case lz4, brotli }
  static func decode(_ input: ArraySlice<UInt8>, size: Int, format: Block) throws(DecompressionFailure) -> [UInt8] {
    guard size > 0 else { return [] }
    var output = [UInt8](repeating: 0, count: size + 1)
    guard decodeBuffer(input, into: &output, algorithm: format == .lz4 ? COMPRESSION_LZ4_RAW : COMPRESSION_BROTLI) == size else { throw .malformed }
    output.removeLast()
    return output
  }
  static func zstandard(_ input: ArraySlice<UInt8>, size: Int) throws(DecompressionFailure) -> [UInt8] {
    guard size >= 0, !input.isEmpty else { throw .malformed }
    var output = [UInt8](repeating: 0, count: size)
    let written = output.withUnsafeMutableBytes { dest in input.withUnsafeBytes { src in unsafe ZSTD_decompress(dest.baseAddress, dest.count, src.baseAddress, src.count) } }
    guard ZSTD_isError(written) == 0, written == size else { throw .malformed }
    return output
  }
  static func hadoopLZ4(_ input: ArraySlice<UInt8>, size: Int) throws(DecompressionFailure) -> [UInt8] {
    do throws(DecompressionFailure) {
      var (output, position) = ([UInt8](), input.startIndex)
      let bigEndian = { (start: Int) in input[start..<(start + 4)].reduce(0) { $0 << 8 | Int($1) } }
      while position < input.endIndex {
        guard input.endIndex - position >= 8 else { throw .malformed }
        let (decoded, encoded) = (bigEndian(position), bigEndian(position + 4))
        position += 8
        guard encoded <= input.endIndex - position, decoded <= size - output.count else { throw .malformed }
        output += try decode(input[position..<(position + encoded)], size: decoded, format: .lz4)
        position += encoded
      }
      guard output.count == size else { throw .malformed }
      return output
    } catch { return try decode(input, size: size, format: .lz4) }
  }
  static func inflate(_ input: ArraySlice<UInt8>, limit: Int, expected: Int = 0) throws(DecompressionFailure) -> [UInt8] {
    guard limit >= 0 else { throw .tooLarge }
    guard !input.isEmpty else { return [] }
    var capacity = min(max(expected, 64 * 1024), limit) + 1
    while true {
      var output = [UInt8](repeating: 0, count: capacity)
      let written = decodeBuffer(input, into: &output, algorithm: COMPRESSION_ZLIB)
      if written < capacity {
        output.removeSubrange(written...)
        return output
      }
      guard capacity <= limit else { throw .tooLarge }
      capacity = min(capacity * 4, limit + 1)
    }
  }
  static func gunzip(_ input: ArraySlice<UInt8>, limit: Int) throws(DecompressionFailure) -> [UInt8] {
    guard let start = deflateStart(input) else { throw .malformed }
    return try inflate(input[start...], limit: limit, expected: limit)
  }
  private static func deflateStart(_ input: ArraySlice<UInt8>) -> Int? {
    let base = input.startIndex
    let byte = { (offset: Int) -> Int? in input.indices.contains(base + offset) ? Int(input[base + offset]) : nil }
    if let first = byte(0), let second = byte(1), first & 0x0F == 8, (first << 8 | second).isMultiple(of: 31) { return base + 2 }
    guard byte(0) == 0x1F, byte(1) == 0x8B, byte(2) == 8, let flags = byte(3) else { return nil }
    var offset = 10
    if flags & 0x04 != 0 {
      guard let low = byte(offset), let high = byte(offset + 1) else { return nil }
      offset += 2 + (low | high << 8)
    }
    for flag in [0x08, 0x10] where flags & flag != 0 {
      while let value = byte(offset), value != 0 { offset += 1 }
      offset += 1
    }
    if flags & 0x02 != 0 { offset += 2 }
    return base + offset <= input.endIndex ? base + offset : nil
  }
  private static func decodeBuffer(_ input: ArraySlice<UInt8>, into output: inout [UInt8], algorithm: compression_algorithm) -> Int {
    output.withUnsafeMutableBufferPointer { dest in
      input.withUnsafeBufferPointer { src in
        guard let target = dest.baseAddress, let origin = src.baseAddress else { return 0 }
        return unsafe compression_decode_buffer(target, dest.count, origin, src.count, nil, algorithm)
      }
    }
  }
}
nonisolated enum Snappy {
  struct Malformed: Error {}
  static func decompress(_ input: ArraySlice<UInt8>, limit: Int) throws(Malformed) -> [UInt8] {
    var cursor = ParquetCursor(input)
    do {
      let (start, rawLength) = (cursor.position, try cursor.varint())
      guard cursor.position - start <= 5, rawLength <= UInt64(limit) else { throw Malformed() }
      let length = Int(rawLength)
      var output: [UInt8] = []
      output.reserveCapacity(length)
      while cursor.remaining > 0 {
        try step(&cursor, into: &output, limit: length)
        guard output.count <= length else { throw Malformed() }
      }
      guard output.count == length else { throw Malformed() }
      return output
    } catch { throw Malformed() }
  }
  private static func step(_ cursor: inout ParquetCursor, into output: inout [UInt8], limit: Int) throws {
    let tag = Int(try cursor.byte())
    if tag & 3 == 0 {
      let rawCount = tag >> 2
      output += try cursor.take((rawCount >= 60 ? Int(try cursor.number(bytes: rawCount - 59)) : rawCount) + 1)
      return
    }
    let (count, offset): (Int, Int) = switch tag & 3 {
      case 1: (4 + ((tag >> 2) & 7), (tag >> 5) << 8 | Int(try cursor.byte()))
      case 2: ((tag >> 2) + 1, Int(try cursor.number(bytes: 2)))
      default: ((tag >> 2) + 1, Int(try cursor.number(bytes: 4)))
      }
    guard offset > 0, offset <= output.count, output.count + count <= limit else { throw Malformed() }
    let copyStart = output.count - offset
    for index in 0..<count { output.append(output[copyStart + index]) }
  }
}
nonisolated struct ThriftMalformed: Error {}
nonisolated enum ThriftValue {
  case bool(Bool), int(Int64), double(Double), binary(ArraySlice<UInt8>), list([Self]), structure(ThriftStruct), map(Int)
}
nonisolated struct ThriftStruct {
  var fields: [Int16: ThriftValue] = [:]
  var unionField: Int16? { fields.keys.min() }
  func int(_ id: Int16) -> Int64? { if case .int(let value) = fields[id] { value } else { nil } }
  func flag(_ id: Int16, default fallback: Bool) -> Bool { if case .bool(let value) = fields[id] { value } else { fallback } }
  func string(_ id: Int16) -> String? { if case .binary(let bytes) = fields[id] { SpreadsheetText.utf8(bytes) } else { nil } }
  func structure(_ id: Int16) -> Self? { if case .structure(let value) = fields[id] { value } else { nil } }
  func list(_ id: Int16) -> [ThriftValue] { if case .list(let values) = fields[id] { values } else { [] } }
  func structures(_ id: Int16) -> [Self] { list(id).compactMap { if case .structure(let value) = $0 { value } else { nil } } }
}
nonisolated struct ThriftReader {
  private var cursor: ParquetCursor
  var position: Int { cursor.position }
  init(bytes: [UInt8], position: Int) { cursor = ParquetCursor(bytes[position...]) }
  mutating func readStruct() throws(ThriftMalformed) -> ThriftStruct {
    do { return try structure(depth: 0) } catch { throw ThriftMalformed() }
  }
  private mutating func structure(depth: Int) throws -> ThriftStruct {
    guard depth < 32 else { throw ThriftMalformed() }
    var (result, fieldID) = (ThriftStruct(), Int16(0))
    while true {
      let header = try cursor.byte()
      if header == 0 { return result }
      let (delta, type) = (Int16(header >> 4), header & 0x0F)
      fieldID = delta == 0 ? Int16(truncatingIfNeeded: try cursor.zigzag()) : fieldID &+ delta
      result.fields[fieldID] = type == 1 ? .bool(true) : type == 2 ? .bool(false) : try value(type: type, depth: depth)
    }
  }
  private mutating func value(type: UInt8, depth: Int) throws -> ThriftValue {
    switch type {
    case 1, 2: return .bool(try cursor.byte() == 1)
    case 3: return .int(Int64(Int8(bitPattern: try cursor.byte())))
    case 4, 5, 6: return .int(try cursor.zigzag())
    case 7: return .double(Double(bitPattern: try cursor.number(bytes: 8)))
    case 8:
      let length = try cursor.varint()
      guard length <= UInt64(cursor.remaining) else { throw ThriftMalformed() }
      return .binary(try cursor.take(Int(length)))
    case 9, 10: return .list(try readList(depth: depth))
    case 11: return .map(try skipMap(depth: depth))
    case 12: return .structure(try structure(depth: depth + 1))
    default: throw ThriftMalformed()
    }
  }
  private mutating func readList(depth: Int) throws -> [ThriftValue] {
    let header = try cursor.byte()
    let rawCount = (header >> 4) == 15 ? try cursor.varint() : UInt64(header >> 4)
    guard rawCount <= UInt64(cursor.remaining) else { throw ThriftMalformed() }
    return try (0..<Int(rawCount)).map { _ in try value(type: header & 0x0F, depth: depth + 1) }
  }
  private mutating func skipMap(depth: Int) throws -> Int {
    let rawCount = try cursor.varint()
    guard rawCount <= UInt64(cursor.remaining) else { throw ThriftMalformed() }
    guard rawCount > 0 else { return 0 }
    let (count, types) = (Int(rawCount), try cursor.byte())
    for _ in 0..<count {
      _ = try value(type: types >> 4, depth: depth + 1)
      _ = try value(type: types & 0x0F, depth: depth + 1)
    }
    return count
  }
}
