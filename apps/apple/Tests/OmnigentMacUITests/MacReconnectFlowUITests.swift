import Foundation
import Network
import XCTest

/// The server going away under an open session and coming back: warnings show while disconnected,
/// "Reconnected" appears once restored, and every warning clears.
final class MacReconnectFlowUITests: XCTestCase {
  private static let warnings = [
    "connection.reconnecting", "connection.unreachable", "connection.issue",
    "composer-connection", "session-list-error", "sidebar-offline",
  ]

  override func setUp() {
    super.setUp()
    continueAfterFailure = false
  }

  override func tearDown() {
    continueAfterFailure = true
    super.tearDown()
  }

  @MainActor
  func testWarningsClearAndReconnectedShowsWhenTheServerComesBack() throws {
    let local = MacLiveUITestSupport(self)
    let session = try local.fixtureSession()
    let proxy = try MacFlowProxy(to: local.server)
    try proxy.start()
    addTeardownBlock { proxy.stop() }
    let live = MacLiveUITestSupport(self, server: proxy.server)
    let app = live.launch()
    defer { app.terminate() }
    live.open(session, in: app)
    let back = live.element("connection.reconnected", in: app)
    XCTAssertFalse(back.appears(within: 3), "the first connect said Reconnected")

    proxy.stop()
    XCTAssertTrue(
      live.element("connection.reconnecting", in: app).appears(within: 20),
      "no warning once the server went away\n\(app.debugDescription)")
    live.shot(app, "reconnect-disconnected")

    try proxy.start()
    XCTAssertTrue(back.appears(within: 20), "no Reconnected once the server came back")
    live.shot(app, "reconnect-reconnected")
    XCTAssertTrue(back.disappears(within: 10), "Reconnected stayed")
    for warning in Self.warnings {
      XCTAssertTrue(
        live.element(warning, in: app).disappears(within: 10), "\(warning) outlived the reconnect")
    }
    XCTAssertTrue(live.element("transcript-\(session)", in: app).exists, "the session closed")
  }
}

/// A loopback TCP relay in front of the local server so the reconnect test can cut and restore
/// the app's connection without stopping the server.
final class MacFlowProxy: @unchecked Sendable {
  enum ProxyError: Error, CustomStringConvertible {
    case badServer(String)
    case notListening(String)

    var description: String {
      switch self {
      case .badServer(let server): "\(server) has no host and port to relay to"
      case .notListening(let why): "the relay could not listen: \(why)"
      }
    }
  }

  private let queue = DispatchQueue(label: "ai.omnigent.uitest.proxy")
  private let target: NWEndpoint
  private var listener: NWListener?
  private var relays: [Relay] = []
  private var port: NWEndpoint.Port = .any

  init(to server: String) throws {
    guard let url = URL(string: server), let host = url.host(), let port = url.port,
      let targetPort = NWEndpoint.Port(rawValue: UInt16(port))
    else { throw ProxyError.badServer(server) }
    target = .hostPort(host: NWEndpoint.Host(host), port: targetPort)
  }

  var server: String { "http://127.0.0.1:\(queue.sync { port.rawValue })" }

  func start() throws {
    let parameters = NWParameters.tcp
    parameters.allowLocalEndpointReuse = true
    parameters.requiredInterfaceType = .loopback
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: queue.sync { port })
    let listener = try NWListener(using: parameters)
    let started = StartOutcome()
    listener.stateUpdateHandler = { state in
      switch state {
      case .ready: started.finish(nil)
      case .failed(let error): started.finish("\(error)")
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] inbound in self?.relay(inbound) }
    listener.start(queue: queue)
    if let failure = started.wait() {
      listener.cancel()
      throw ProxyError.notListening(failure)
    }
    queue.sync {
      self.listener = listener
      if let bound = listener.port { port = bound }
    }
  }

  func stop() {
    queue.sync {
      listener?.cancel()
      listener = nil
      for relay in relays { relay.cancel() }
      relays.removeAll()
    }
  }

  private func relay(_ inbound: NWConnection) {
    let relay = Relay(inbound: inbound, outbound: NWConnection(to: target, using: .tcp))
    relays.append(relay)
    relay.start(on: queue)
  }
}

private final class StartOutcome: @unchecked Sendable {
  private let done = DispatchSemaphore(value: 0)
  private var failure: String?
  private var finished = false

  func finish(_ failure: String?) {
    guard !finished else { return }
    finished = true
    self.failure = failure
    done.signal()
  }

  func wait() -> String? {
    guard done.wait(timeout: .now() + 10) == .success else { return "no answer in 10 seconds" }
    return failure
  }
}

private final class Relay: @unchecked Sendable {
  private enum Direction: Sendable {
    case toServer, toApp
  }

  private let inbound: NWConnection
  private let outbound: NWConnection

  init(inbound: NWConnection, outbound: NWConnection) {
    self.inbound = inbound
    self.outbound = outbound
  }

  func start(on queue: DispatchQueue) {
    inbound.start(queue: queue)
    outbound.start(queue: queue)
    pipe(.toServer)
    pipe(.toApp)
  }

  func cancel() {
    inbound.cancel()
    outbound.cancel()
  }

  private func ends(_ direction: Direction) -> (source: NWConnection, sink: NWConnection) {
    direction == .toServer ? (inbound, outbound) : (outbound, inbound)
  }

  private func pipe(_ direction: Direction) {
    let source = ends(direction).source
    source.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, ended, error in
      self.forward(data, ending: ended || error != nil, direction)
    }
  }

  private func forward(_ data: Data?, ending: Bool, _ direction: Direction) {
    guard let data, !data.isEmpty else {
      if ending { cancel() }
      return
    }
    ends(direction).sink.send(
      content: data,
      completion: .contentProcessed { sendError in
        if sendError != nil || ending {
          self.cancel()
        } else {
          self.pipe(direction)
        }
      })
  }
}
