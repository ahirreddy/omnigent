import Foundation
import Network
import OmnigentCoreFFI
import Synchronization

/// One native transport request on its own TLS connection to the selected Mac.
final class PhoneWorkspaceExchange: Sendable {
  private let request: PairedWorkspaceRequest
  private let body: Data?
  private let channel: PairedWorkspaceConnection
  private let isActive: @Sendable () -> Bool
  private let remove: @Sendable () -> Void

  init(
    request: PairedWorkspaceRequest, body: Data?, channel: PairedWorkspaceConnection,
    isActive: @escaping @Sendable () -> Bool, remove: @escaping @Sendable () -> Void
  ) {
    self.request = request
    self.body = body
    self.channel = channel
    self.isActive = isActive
    self.remove = remove
  }

  func cancel() {
    remove()
    channel.cancel()
  }

  func checkActive() throws {
    try Task.checkCancellation()
    guard isActive() else { throw CancellationError() }
  }

  func start(progress: (@Sendable (Double) -> Void)? = nil) async throws {
    try checkActive()
    let connection = try await channel.open()
    try checkActive()
    try await PairedWorkspaceChannel.write(
      request, to: connection,
      limit: PairedWorkspaceChannel.transportLimit)
    guard let body, !body.isEmpty else { return }
    var offset = body.startIndex
    while offset < body.endIndex {
      let next = min(offset + PairedWorkspaceChannel.chunkLimit, body.endIndex)
      try await write(.bytes(body.subdata(in: offset..<next)))
      offset = next
      progress?(Double(offset - body.startIndex) / Double(body.count))
    }
    try await write(.finished)
  }

  func write(_ frame: PairedTransportFrame) async throws {
    try checkActive()
    try await PairedWorkspaceChannel.write(
      frame, to: channel.connection, limit: PairedWorkspaceChannel.transportLimit)
  }

  func read(limit: Int = PairedWorkspaceChannel.transportLimit) async throws -> PairedTransportFrame
  {
    try checkActive()
    let frame: PairedTransportFrame
    do {
      frame = try await PairedWorkspaceChannel.read(
        PairedTransportFrame.self, from: channel.connection, limit: limit)
    } catch {
      try checkActive()
      throw error
    }
    try checkActive()
    if case .failure(let message) = frame { throw TransportError.Other(message: message) }
    return frame
  }

  static var unexpectedFrame: TransportError {
    .Other(message: "The Mac sent an unexpected workspace transport frame.")
  }

  private func response() async throws -> (UInt16, [HttpHeader]) {
    guard
      case .response(let status, let headers) = try await read(
        limit: PairedWorkspaceChannel.requestLimit),
      (100...599).contains(status)
    else { throw Self.unexpectedFrame }
    return (status, headers.map(\.httpHeader))
  }

  private func readBody(_ receive: (Data) throws -> Void) async throws {
    while true {
      switch try await read(limit: PairedWorkspaceChannel.requestLimit) {
      case .bytes(let bytes) where (1...PairedWorkspaceChannel.chunkLimit).contains(bytes.count):
        try receive(bytes)
      case .finished: return
      default: throw Self.unexpectedFrame
      }
    }
  }

  func http(held: Bool, progress: (@Sendable (Double) -> Void)?) async throws(TransportError)
    -> HttpResponse
  {
    let interval = Duration.seconds(held ? URLSessionHttpTransport.heldRequestTimeout : 30)
    let deadline = Mutex<ContinuousClock.Instant?>(.now + interval)
    let activity: @Sendable () -> Void = {
      deadline.withLock { if $0 != nil { $0 = .now + interval } }
    }
    let timeout = Task { await enforce(deadline) }
    defer {
      timeout.cancel()
      cancel()
    }
    do {
      return try await withTaskCancellationHandler {
        try await start { fraction in
          activity()
          progress?(fraction)
        }
        let (status, headers) = try await response()
        activity()
        var body = Data()
        try await readBody { bytes in
          activity()
          guard bytes.count <= PairedWorkspaceChannel.httpBodyLimit - body.count else {
            throw PairedWorkspaceChannel.ChannelError.size
          }
          body.append(bytes)
        }
        try checkActive()
        return HttpResponse(status: status, headers: headers, body: body)
      } onCancel: {
        self.cancel()
      }
    } catch {
      if deadline.withLock({ $0 == nil }) {
        throw .Timeout(message: "The Mac workspace request timed out.")
      }
      if Task.isCancelled || !isActive() { throw .Cancelled }
      throw TransportErrorMapping.map(error)
    }
  }

  private func enforce(_ deadline: borrowing Mutex<ContinuousClock.Instant?>) async {
    while let next = deadline.withLock({ $0 }) {
      do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
      let expired = deadline.withLock { deadline in
        guard let due = deadline, due <= .now else { return false }
        deadline = nil
        return true
      }
      if expired {
        channel.cancel()
        return
      }
    }
  }

  func stream(to sink: any ByteSinkReceiving) async throws {
    try await start()
    let (status, headers) = try await response()
    sink.response(status: status, headers: headers)
    try await readBody { sink.chunk(bytes: $0) }
  }
}

/// The reader awaits one frame at a time and delivers it before admitting the next.
final class PhoneWorkspaceStream: StreamHandle, Sendable {
  private let reader: Task<Void, Never>
  private let exchange: PhoneWorkspaceExchange

  init(exchange: PhoneWorkspaceExchange, sink: any ByteSinkReceiving) {
    self.exchange = exchange
    reader = Task {
      defer { exchange.cancel() }
      do {
        try await exchange.stream(to: sink)
        if !Task.isCancelled { sink.finish(failure: nil) }
      } catch {
        if !Task.isCancelled {
          sink.finish(failure: TransportErrorMapping.connectionFailure(from: error))
        }
      }
    }
  }

  func cancel() {
    reader.cancel()
    exchange.cancel()
  }

  deinit { cancel() }
}
