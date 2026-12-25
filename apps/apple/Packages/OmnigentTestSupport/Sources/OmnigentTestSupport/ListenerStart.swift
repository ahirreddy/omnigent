import Foundation
import Network
import Synchronization

/// Failures of the test servers themselves.
public enum TestServerError: Error, Sendable {
  /// The listener became ready without reporting a port.
  case noPort
  /// The server could not write to a connection.
  case sendFailed(String)
}
enum ListenerStart {
  static func startLoopback(
    queueLabel: String, configure: (NWParameters) -> Void = { _ in },
    onConnection: @escaping @Sendable (ConnectionBox, DispatchQueue) -> Void
  ) async throws -> (listener: NWListener, port: UInt16) {
    let parameters = NWParameters.tcp
    (parameters.acceptLocalOnly, parameters.requiredInterfaceType) = (true, .loopback)
    configure(parameters)
    let listener = try NWListener(using: parameters, on: .any)
    let queue = DispatchQueue(label: queueLabel)
    listener.newConnectionHandler = { onConnection(ConnectionBox($0), queue) }
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      let resumed = Mutex(false)
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          guard resumeOnce(resumed) else { return }
          if let port = listener.port?.rawValue {
            continuation.resume(returning: port)
          } else {
            continuation.resume(throwing: TestServerError.noPort)
          }
        case .failed(let error):
          guard resumeOnce(resumed) else { return }
          continuation.resume(throwing: error)
        default: return
        }
      }
      listener.start(queue: queue)
    }
    return (listener, port)
  }
}
private func resumeOnce(_ flag: borrowing Mutex<Bool>) -> Bool {
  flag.withLock { resumed -> Bool in
    defer { resumed = true }
    return !resumed
  }
}
final class ConnectionBox: @unchecked Sendable {
  let connection: NWConnection
  init(_ connection: NWConnection) { self.connection = connection }
  func receive() async throws -> Data {
    try await withCheckedThrowingContinuation { cont in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, err in
        if let err { cont.resume(throwing: err) } else { cont.resume(returning: data ?? Data()) }
      }
    }
  }
  func send(_ data: Data, context: NWConnection.ContentContext = .defaultMessage) async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
      connection.send(
        content: data, contentContext: context, isComplete: true,
        completion: .contentProcessed { err in
          if let err { cont.resume(throwing: err) } else { cont.resume() }
        })
    }
  }
}
