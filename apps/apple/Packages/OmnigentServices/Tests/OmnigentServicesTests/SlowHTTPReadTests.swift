import Foundation
import Testing

@testable import OmnigentServices

@Suite("Slow HTTP reads") struct SlowHTTPReadTests {
  @Test func routeFamilies() throws {
    let examples: [(String, SlowHTTPRead.Route)] = [
      ("/v1/sessions?limit=50&after=cursor", .sessionList),
      ("/mounted/v1/sessions?project=private%2Fname", .sidebar),
      ("/v1/sessions?pinned=true", .sidebar),
      ("/v1/sessions/projects", .sidebar),
      ("/v1/projects/order", .sidebar),
      ("/mounted/v1/sidebar?folder=example", .sidebar),
      ("/mounted/v1/sessions/example?include_items=false", .sessionMetadata),
      ("/mounted/v1/sessions/example%2Fchild/items?after=cursor", .sessionHistory),
      ("/v1/sessions?search_query=private", .other),
      ("/v1/sessions/example/items/message/images/0", .other),
      ("/v1/sessions//items", .other),
      ("/v1/me?path=/v1/sessions", .other),
      ("/sessions/example/items", .other),
    ]
    for (path, expected) in examples {
      let url = try #require(URL(string: "https://example.test\(path)"))
      #expect(SlowHTTPRead.route(for: url) == expected)
    }
  }

  @Test func unavailablePhaseDiffersFromAnImmediateResponse() {
    let sent = Date(timeIntervalSinceReferenceDate: 1)
    #expect(SlowHTTPRead.milliseconds(from: sent, to: sent.addingTimeInterval(0.375)) == 375)
    #expect(SlowHTTPRead.milliseconds(from: sent, to: sent) == 0)
    #expect(SlowHTTPRead.milliseconds(from: sent, to: nil) == -1)
    #expect(SlowHTTPRead.milliseconds(from: nil, to: sent) == -1)
    #expect(SlowHTTPRead.milliseconds(from: sent, to: sent.addingTimeInterval(-1)) == -1)
  }

  @Test func completedAndInterruptedReads() {
    #expect(SlowHTTPRead.outcome(status: 200, error: nil) == .response)
    #expect(SlowHTTPRead.outcome(status: 304, error: nil) == .response)
    #expect(SlowHTTPRead.outcome(status: 503, error: nil) == .httpError)
    #expect(SlowHTTPRead.outcome(status: nil, error: nil) == .failed)
    #expect(SlowHTTPRead.outcome(status: nil, error: URLError(.timedOut)) == .failed)
    #expect(SlowHTTPRead.outcome(status: 200, error: URLError(.cancelled)) == .cancelled)
  }
}
