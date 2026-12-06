#if os(macOS)
  import Foundation

  /// Checks the TLS server name before the Mac forwards bytes to a potentially shared HTTPS address.
  enum PhoneRelayClientHello {
    enum Result: Equatable {
      case readThrough(Int)
      case allowed, denied
    }

    static func inspect(_ data: Data, hostname: String) -> Result {
      let bytes = Array(data)
      var offset = 0
      var handshake = [UInt8]()
      // A normal ClientHello spans one or two records. Bound both storage and parsing work.
      for _ in 0..<32 {
        guard bytes.count >= offset + 5 else { return .readThrough(offset + 5) }
        let length = Int(bytes[offset + 3]) * 256 + Int(bytes[offset + 4])
        guard bytes[offset] == 22, bytes[offset + 1] == 3, bytes[offset + 2] <= 3,
          (1...16_384).contains(length), handshake.count + length <= 65_535
        else { return .denied }
        let end = offset + 5 + length
        guard bytes.count >= end else { return .readThrough(end) }
        handshake.append(contentsOf: bytes[(offset + 5)..<end])
        offset = end
        guard handshake.first == 1 else { return .denied }
        if handshake.count < 4 { continue }
        let size = 4 + Int(handshake[1]) * 65_536 + Int(handshake[2]) * 256 + Int(handshake[3])
        guard size <= 65_535, handshake.count <= size else { return .denied }
        if handshake.count == size {
          return matches(handshake.dropFirst(4), hostname: hostname) ? .allowed : .denied
        }
      }
      return .denied
    }

    private static func matches(_ body: ArraySlice<UInt8>, hostname: String) -> Bool {
      var fields = body.dropFirst(34)  // legacy version and random
      guard vector(&fields, width: 1) != nil, vector(&fields, width: 2) != nil,
        vector(&fields, width: 1) != nil, var extensions = vector(&fields, width: 2),
        fields.isEmpty
      else { return false }
      var found = false
      while !extensions.isEmpty {
        guard let type = number(&extensions, width: 2),
          var value = vector(&extensions, width: 2)
        else { return false }
        if type == 0 {
          guard !found, var names = vector(&value, width: 2), value.isEmpty,
            names.popFirst() == 0, let name = vector(&names, width: 2), names.isEmpty,
            String(bytes: name, encoding: .ascii)?.lowercased() == hostname
          else { return false }
          found = true
        }
      }
      return found
    }

    private static func number(_ bytes: inout ArraySlice<UInt8>, width: Int) -> Int? {
      guard bytes.count >= width else { return nil }
      let value = bytes.prefix(width).reduce(0) { $0 * 256 + Int($1) }
      bytes = bytes.dropFirst(width)
      return value
    }

    private static func vector(_ bytes: inout ArraySlice<UInt8>, width: Int) -> ArraySlice<UInt8>? {
      guard let size = number(&bytes, width: width), bytes.count >= size else { return nil }
      let value = bytes.prefix(size)
      bytes = bytes.dropFirst(size)
      return value
    }
  }
#endif
