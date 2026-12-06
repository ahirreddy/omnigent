#if os(macOS)
  import Foundation
  import Testing

  @testable import OmnigentServices

  enum RelayHelloFixture {
    static func handshake(for name: String) -> [UInt8] {
      func vector(_ contents: [UInt8]) -> [UInt8] {
        [UInt8(contents.count >> 8), UInt8(truncatingIfNeeded: contents.count)] + contents
      }
      let names = vector([0] + vector(Array(name.utf8)))
      let extensions = vector([0, 0] + vector(names))
      let fixed = [3, 3] as [UInt8] + [UInt8](repeating: 0, count: 32)
      let body = fixed + [0, 0, 2, 0x13, 1, 1, 0] + extensions
      return [1, 0] + vector(body)
    }

    static func record(_ bytes: [UInt8]) -> Data {
      Data([22, 3, 1, UInt8(bytes.count >> 8), UInt8(truncatingIfNeeded: bytes.count)] + bytes)
    }
  }

  @Suite struct PhoneRelayClientHelloTests {
    @Test func acceptsFragmentedServerNameAndPreservesPipelinedBytes() {
      let message = RelayHelloFixture.handshake(for: "SERVER.example")
      let first = RelayHelloFixture.record(Array(message.prefix(20)))
      let rest = RelayHelloFixture.record(Array(message.dropFirst(20)))
      let host = "server.example"
      #expect(PhoneRelayClientHello.inspect(first.prefix(3), hostname: host) == .readThrough(5))
      #expect(
        PhoneRelayClientHello.inspect(first.prefix(5), hostname: host) == .readThrough(first.count))
      #expect(PhoneRelayClientHello.inspect(first, hostname: host) == .readThrough(first.count + 5))
      #expect(PhoneRelayClientHello.inspect(first + rest + Data([23]), hostname: host) == .allowed)
    }

    @Test func rejectsAnUnrelatedNameAndMalformedOrOversizedRecords() {
      let message = RelayHelloFixture.handshake(for: "another.example")
      for bytes in [
        RelayHelloFixture.record(message), Data("plain text".utf8),
        Data([22, 3, 3, 0xff, 0xff]), RelayHelloFixture.record([1, 0xff, 0xff, 0xff]),
        RelayHelloFixture.record([1, 0, 0, 2, 3, 3]),
      ] {
        #expect(PhoneRelayClientHello.inspect(bytes, hostname: "server.example") == .denied)
      }
    }
  }
#endif
