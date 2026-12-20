#if os(macOS)
  import Foundation
  import Network
  import OmnigentCoreFFI
  import Synchronization

  /// One authenticated phone connection owns one upstream request, stream or socket.
  @MainActor struct MacWorkspaceExchange {
    let client: NWConnection
    let serverURL: URL
    let workspace: MacPhoneRelay.Workspace
    let target: PhoneRelayTarget

    private func check() throws {
      try Task.checkCancellation()
      guard workspace.available() else { throw RelayError.signedOut }
      guard try target.gatewayIsCurrent() else { throw RelayError.gatewayChanged }
    }

    func serve() async {
      let deadline = Task {
        try await Task.sleep(for: .seconds(30))
        client.forceCancel()
      }
      defer { deadline.cancel() }
      do {
        let request = try await PairedWorkspaceChannel.read(
          PairedWorkspaceRequest.self, from: client, limit: PairedWorkspaceChannel.requestLimit)
        try check()
        switch request {
        case .sandboxChrome(let sessionID):
          guard let sandbox = workspace.sandbox else {
            try await write(.rejected(status: 403))
            return
          }
          deadline.cancel()
          let frames = MacWorkspaceFrames(requiresFileScope: false)
          let socket = sandbox.chrome.start(
            sessionID: sessionID, accountID: sandbox.accountID, sink: frames)
          try await pump(kind: .socket, stream: nil, socket: socket, frames: frames, held: false)
        case .transport(let command):
          do {
            try await run(command, received: { deadline.cancel() })
          } catch {
            try check()
            try await write(.failure("The Mac could not complete this workspace request."))
          }
        default:
          let reply = await workspace.handle(request)
          try check()
          try await PairedWorkspaceChannel.write(
            reply, to: client, limit: PairedWorkspaceChannel.replyLimit)
        }
      } catch {
        // An invalid frame, closed channel or policy change terminates this peer.
        client.forceCancel()
      }
    }

    private func run(_ command: PairedTransportRequest, received: () -> Void) async throws {
      guard let authorize = workspace.authorize else { throw RelayError.signedOut }
      var request = try command.unsignedRequest(serverURL: serverURL)
      if let length = command.bodyLength, length > 0 { request.body = try await readBody(length) }
      try check()
      let authorized: HttpRequest
      do {
        authorized = try await authorize(command.kind, request)
      } catch CoreError.Session(.forbidden, _, _, false, false) {
        try check()
        if command.kind == .socket {
          try await write(.rejected(status: 403))
        } else {
          try await write(.response(status: 403, headers: []))
          try check()
          try await write(.finished)
        }
        return
      }
      try check()
      received()
      let frames = MacWorkspaceFrames(requiresFileScope: command.readsWorkspaceFiles(on: serverURL))
      let stream: (any StreamHandle)?
      let socket: (any WebSocketHandle)?
      switch command.kind {
      case .http, .events:
        stream = try URLSessionEventStreamTransport().startStream(request: authorized, sink: frames)
        socket = nil
      case .socket:
        stream = nil
        socket = try URLSessionWebSocketTransport().startSocket(request: authorized, sink: frames)
      }
      let held = URLSessionHttpTransport.isHeldForTheUser(authorized)
      try await pump(kind: command.kind, stream: stream, socket: socket, frames: frames, held: held)
    }

    private func readBody(_ length: Int) async throws -> Data {
      var data = Data()
      while data.count < length {
        let part = try await PairedWorkspaceChannel.read(
          PairedTransportFrame.self, from: client, limit: PairedWorkspaceChannel.requestLimit)
        try check()
        guard case .bytes(let bytes) = part, !bytes.isEmpty,
          bytes.count <= min(length - data.count, PairedWorkspaceChannel.chunkLimit)
        else { throw PairedTransportError.invalidFrame }
        data.append(bytes)
      }
      guard
        case .finished = try await PairedWorkspaceChannel.read(
          PairedTransportFrame.self, from: client, limit: PairedWorkspaceChannel.requestLimit)
      else { throw PairedTransportError.invalidFrame }
      return data
    }

    private func pump(
      kind: PairedTransportRequest.Kind, stream: (any StreamHandle)?,
      socket: (any WebSocketHandle)?,
      frames: MacWorkspaceFrames, held: Bool
    ) async throws {
      let opening = Task {
        let seconds = held ? URLSessionHttpTransport.heldRequestTimeout : 30
        try await Task.sleep(for: .seconds(seconds))
        client.forceCancel()
      }
      defer { opening.cancel() }
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask { try await forwardUpstream(frames, kind: kind, opening: opening) }
        group.addTask { try await receiveFromPhone(socket) }
        defer {
          // Wake either direction, including an idle peer receive after the upstream finishes.
          group.cancelAll()
          frames.stop()
          stream?.cancel()
          socket?.close(code: 1001, reason: "")
          client.cancel()
        }
        try await group.next()
      }
    }

    private func forwardUpstream(
      _ frames: MacWorkspaceFrames, kind: PairedTransportRequest.Kind,
      opening: Task<Void, any Error>
    ) async throws {
      var bodySize = 0
      for await frame in frames.stream {
        try check()
        if kind != .http { opening.cancel() }
        if kind == .http, case .bytes(let bytes) = frame {
          bodySize += bytes.count
          guard bodySize <= PairedWorkspaceChannel.httpBodyLimit else {
            try await write(.failure("The reply exceeds the shared workspace size limit."))
            return
          }
        }
        try await write(frame)
        frames.acceptNext()
      }
    }

    func write(_ frame: PairedTransportFrame) async throws {
      let deadline = Task {
        try await Task.sleep(for: .seconds(30))
        client.forceCancel()
      }
      defer { deadline.cancel() }
      try await PairedWorkspaceChannel.write(
        frame, to: client, limit: PairedWorkspaceChannel.transportLimit)
    }

    private func receiveFromPhone(_ socket: (any WebSocketHandle)?) async throws {
      while true {
        let frame = try await PairedWorkspaceChannel.read(
          PairedTransportFrame.self, from: client,
          limit: socket == nil ? 1 : PairedWorkspaceChannel.transportLimit)
        try check()
        guard let socket else { throw PairedTransportError.invalidFrame }
        switch frame {
        case .text(let text):
          guard text.value.utf8.count <= URLSessionWebSocketTransport.maximumMessageSize else {
            throw PairedWorkspaceChannel.ChannelError.size
          }
          try await socket.sendText(text: text.value)
        case .binary(let bytes):
          guard bytes.count <= URLSessionWebSocketTransport.maximumMessageSize else {
            throw PairedWorkspaceChannel.ChannelError.size
          }
          try await socket.sendBinary(bytes: bytes)
        case .closed(let code, let reason):
          guard
            [1000, 1001, 1002, 1003, 1007, 1008, 1009, 1010, 1011, 1012, 1013, 1014].contains(code)
              || (3000...4999).contains(code), reason.utf8.count <= 123
          else {
            throw PairedTransportError.invalidFrame
          }
          socket.close(code: code, reason: reason)
          return
        default: throw PairedTransportError.invalidFrame
        }
      }
    }
  }

  /// URLSession invokes each sink on its own serial delegate queue. Let it deliver one frame
  /// at a time so a slow phone cannot accumulate a queue of video frames or file contents.
  private final class MacWorkspaceFrames: ByteSinkReceiving, MessageSinkReceiving, Sendable {
    let stream: AsyncStream<PairedTransportFrame>
    private let continuation: AsyncStream<PairedTransportFrame>.Continuation
    private let credit = DispatchSemaphore(value: 1)
    private let stopped = Mutex(false)
    private let requiresFileScope: Bool

    init(requiresFileScope: Bool) {
      self.requiresFileScope = requiresFileScope
      (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(1))
    }

    func stop() {
      stopped.withLock { $0 = true }
      continuation.finish()
      credit.signal()
    }

    func acceptNext() { credit.signal() }

    private func put(_ frame: PairedTransportFrame) {
      guard !stopped.withLock({ $0 }) else { return }
      credit.wait()
      guard !stopped.withLock({ $0 }) else { return }
      continuation.yield(frame)
    }

    func response(status: UInt16, headers: [HttpHeader]) {
      if requiresFileScope, (200..<300).contains(status),
        headers.filter({ $0.name.lowercased() == "x-omnigent-file-scope" }).map(\.value) != [
          "workspace"
        ]
      {
        put(.failure("The server could not confirm that the file is inside this workspace."))
        stop()
        return
      }
      put(.response(status: status, headers: PairedTransportHeader.response(headers)))
    }

    func chunk(bytes: Data) {
      var offset = bytes.startIndex
      while offset < bytes.endIndex, !stopped.withLock({ $0 }) {
        let end = min(bytes.endIndex, offset + PairedWorkspaceChannel.chunkLimit)
        put(.bytes(bytes.subdata(in: offset..<end)))
        offset = end
      }
    }

    func finish(failure: ConnectionFailure?) {
      put(failure.map { .failure(Self.message(for: $0)) } ?? .finished)
      continuation.finish()
    }

    func opened() { put(.opened) }

    func message(message: SocketMessage) {
      switch message {
      case .text(let text): put(.text(text))
      case .binary(let bytes): put(.binary(bytes))
      }
    }

    func ended(end: SocketEnd) {
      switch end {
      case .closed(let code, let reason): put(.closed(code: code, reason: reason))
      case .handshakeRejected(let status): put(.rejected(status: status))
      case .failed(let failure): put(.failure(Self.message(for: failure)))
      }
      continuation.finish()
    }

    private static func message(for failure: ConnectionFailure) -> String {
      switch failure {
      case .authenticationRequired: "The server requires the Mac to sign in again."
      case .timeout: "The shared workspace request timed out."
      case .tls: "The Mac could not establish a secure connection to this server."
      case .offline: "The Mac lost its connection to the shared workspace."
      case .cancelled: "The shared workspace request was cancelled."
      case .other: "The shared workspace connection failed."
      }
    }
  }
#endif
