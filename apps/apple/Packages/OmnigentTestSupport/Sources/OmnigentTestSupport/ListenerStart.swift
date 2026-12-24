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

/// Starts a loopback TCP listener on an ephemeral port and waits until it is ready.
enum ListenerStart {
  static func startLoopback(
    queueLabel: String,
    configure: (NWParameters) -> Void = { _ in },
    onConnection: @escaping @Sendable (ConnectionBox, DispatchQueue) -> Void
  ) async throws -> (listener: NWListener, port: UInt16) {
    let parameters = NWParameters.tcp
    parameters.acceptLocalOnly = true
    parameters.requiredInterfaceType = .loopback
    configure(parameters)
    let listener = try NWListener(using: parameters, on: .any)
    let queue = DispatchQueue(label: queueLabel)
    // Network.framework rejects a listener started without a connection handler.
    listener.newConnectionHandler = { connection in
      onConnection(ConnectionBox(connection), queue)
    }
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      let resumed = Mutex(false)
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          guard resumeOnce(resumed) else { return }
          guard let port = listener.port?.rawValue else {
            continuation.resume(throwing: TestServerError.noPort)
            return
          }
          continuation.resume(returning: port)
        case .failed(let error):
          guard resumeOnce(resumed) else { return }
          continuation.resume(throwing: error)
        default:
          return
        }
      }
      listener.start(queue: queue)
    }
    return (listener, port)
  }
}

private func resumeOnce(_ flag: borrowing Mutex<Bool>) -> Bool {
  flag.withLock { resumed -> Bool in
    let first = !resumed
    resumed = true
    return first
  }
}

/// Owns one accepted connection. `NWConnection` is not `Sendable`, but this wrapper only calls
/// its thread-safe `start`, `receive`, `send`, and `cancel`, and each connection is used by a
/// single serving task.
final class ConnectionBox: @unchecked Sendable {
  let connection: NWConnection

  init(_ connection: NWConnection) {
    self.connection = connection
  }

  /// The next bytes received. Empty when the peer closed the connection.
  func receive() async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
        content, _, _, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: content ?? Data())
        }
      }
    }
  }

  /// Sends `data` and waits until it has been handed to the network.
  func send(
    _ data: Data,
    context: NWConnection.ContentContext = .defaultMessage
  ) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      connection.send(
        content: data,
        contentContext: context,
        isComplete: true,
        completion: .contentProcessed { error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume()
          }
        })
    }
  }
}
