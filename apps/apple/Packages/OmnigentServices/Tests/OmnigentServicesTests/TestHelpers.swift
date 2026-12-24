import Foundation
import Network
import OmnigentCoreFFI
import OmnigentTestSupport
import Synchronization
import Testing

@testable import OmnigentServices

func testURL(_ raw: String) throws -> URL { try #require(URL(string: raw)) }
func httpReq(
  _ method: String = "GET", _ url: String, headers: [HttpHeader] = [], body: Data? = nil
) -> HttpRequest { HttpRequest(method: method, url: url, headers: headers, body: body) }
func withDefaults(_ body: (UserDefaults) async throws -> Void) async throws {
  let suite = "omnigent-svc-\(UUID().uuidString)"
  let defs = try #require(UserDefaults(suiteName: suite))
  defer { defs.removePersistentDomain(forName: suite) }
  try await body(defs)
}
@discardableResult
func eventually(timeout: Duration = .seconds(5), _ cond: @Sendable () -> Bool) async -> Bool {
  let end = ContinuousClock.now + timeout
  while ContinuousClock.now < end {
    if cond() { return true }
    guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { break }
  }
  return cond()
}
func sendNW(_ data: Data, to conn: NWConnection) async throws {
  try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
    conn.send(
      content: data,
      completion: .contentProcessed { err in
        if let err { cont.resume(throwing: err) } else { cont.resume() }
      })
  }
}
final class RecordingByteSink: ByteSinkReceiving, Sendable {
  enum Event: Sendable, Equatable {
    case response(status: UInt16, headers: [HttpHeader])
    case chunk(Data)
    case finish(ConnectionFailure?)
  }
  private let events = Mutex<[Event]>([])
  var snapshot: [Event] { events.withLock { $0 } }
  var body: Data {
    snapshot.reduce(into: Data()) { out, evt in if case .chunk(let val) = evt { out.append(val) } }
  }
  func response(status: UInt16, headers: [HttpHeader]) {
    events.withLock { $0.append(.response(status: status, headers: headers)) }
  }
  func chunk(bytes: Data) { events.withLock { $0.append(.chunk(bytes)) } }
  func finish(failure: ConnectionFailure?) { events.withLock { $0.append(.finish(failure)) } }
}
final class RecordingMessageSink: MessageSinkReceiving, Sendable {
  enum Event: Sendable, Equatable {
    case opened
    case message(SocketMessage)
    case ended(SocketEnd)
  }
  private let events = Mutex<[Event]>([])
  var snapshot: [Event] { events.withLock { $0 } }
  func opened() { events.withLock { $0.append(.opened) } }
  func message(message: SocketMessage) { events.withLock { $0.append(.message(message)) } }
  func ended(end: SocketEnd) { events.withLock { $0.append(.ended(end)) } }
}
