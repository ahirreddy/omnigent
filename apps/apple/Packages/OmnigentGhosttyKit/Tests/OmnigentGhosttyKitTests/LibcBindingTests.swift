import Darwin
import OmnigentGhosttyKit
import Testing

@Suite("GhosttyKit link and libc bindings")
struct LibcBindingTests {
  @Test func versionAndMemsetTruncatesFill() {
    // Keeps libghostty linked; C memset(p, -1, n) must fill n bytes with 0xFF, not 0xFFFEFEFE.
    #expect(GhosttyBuildInfo.version.contains("omnigent."))
    for len in [1, 3, 4, 7, 8, 12, 15, 16, 31, 32, 33, 64, 200, 20_000] {
      var buf = [UInt8](repeating: 0xAA, count: len + 2)
      buf[1...len].withUnsafeMutableBytes { _ = unsafe memset($0.baseAddress, -1, $0.count) }
      #expect(buf.first == 0xAA && buf.last == 0xAA && buf[1...len].allSatisfy { $0 == 0xFF })
    }
  }
}
