import CryptoKit
public import Foundation
import Network
import OSLog
public import OmnigentCoreFFI
import OmnigentPlatform
import Synchronization

/// Loopback HTTP/SSE/WebSocket bridge that serves the Omnigent web SPA to an
/// embedded `WKWebView` while routing every upstream request through `ClientCore`.
public final class LocalWebAppBridge: Sendable {
  /// Upstream transports shared with `ClientCore` so cookies, proxies, and paired relays match.
  public struct Transports: Sendable {
    public let http: URLSessionHttpTransport
    public let eventStreams: URLSessionEventStreamTransport
    public let webSockets: URLSessionWebSocketTransport
    public init(
      http: URLSessionHttpTransport = .init(),
      eventStreams: URLSessionEventStreamTransport = .init(),
      webSockets: URLSessionWebSocketTransport = .init()
    ) {
      (self.http, self.eventStreams, self.webSockets) = (http, eventStreams, webSockets)
    }
  }

  public enum BridgeError: LocalizedError, Sendable {
    case listenerFailed(String)
    case stopped
    public var errorDescription: String? {
      switch self {
      case .listenerFailed(let message): "Local web bridge failed to start: \(message)"
      case .stopped: "Local web bridge was stopped."
      }
    }
  }

  private struct State {
    var listener: NWListener?
    var port: UInt16?
    var stopped = false
    var startTask: Task<URL, any Error>?
    var aliveTask: Task<Bool, any Error>?
    var connections: [ObjectIdentifier: (NWConnection, Task<Void, Never>?)] = [:]
  }

  private static let queue = DispatchQueue(label: "ai.omnigent.local-web-bridge", qos: .userInitiated)
  private static let logger = Logger(subsystem: "ai.omnigent", category: "web-bridge")
  private static let maxHeaderBytes = 64 * 1024
  private static let maxBodyBytes = 64 * 1024 * 1024
  private static let maxConnections = 64
  private static let bridgeCookieName = "__omnigent_bridge"
  private static let bridgeBootstrapPath = "/__omnigent_bridge"
  private static let websocketGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

  private let core: ClientCore
  private let transports: Transports
  private let bundledWebRoot: URL?
  private let secret: String
  private let state = Mutex(State())

  /// Resolves an optional local static `WebUI` directory from env override or main app bundle.
  public static func defaultBundledWebRoot() -> URL? {
    if let env = ProcessInfo.processInfo.environment["OMNIGENT_WEB_UI_DIST"], !env.isEmpty {
      let url = URL(fileURLWithPath: env, isDirectory: true)
      if FileManager.default.fileExists(atPath: url.appendingPathComponent("index.html").path) {
        return url.standardizedFileURL
      }
    }
    if let bundled = Bundle.main.url(forResource: "WebUI", withExtension: nil),
      FileManager.default.fileExists(atPath: bundled.appendingPathComponent("index.html").path)
    {
      return bundled.standardizedFileURL
    }
    return nil
  }

  public init(
    core: ClientCore,
    transports: Transports = .init(),
    bundledWebRoot: URL? = LocalWebAppBridge.defaultBundledWebRoot()
  ) {
    self.core = core
    self.transports = transports
    self.bundledWebRoot = bundledWebRoot?.standardizedFileURL
    var rng = SystemRandomNumberGenerator()
    secret = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &rng) }.lowerHexString
  }

  deinit { stop() }

  /// Loopback origin URL (`http://127.0.0.1:<port>`) once started.
  public var originURL: URL? {
    state.withLock { $0.port }.flatMap { URL(string: "http://127.0.0.1:\($0)") }
  }

  /// Starts the loopback listener on `127.0.0.1:0` and returns its origin URL.
  public func start() async throws -> URL {
    let existingOrTask = try state.withLock { s -> (URL?, Task<URL, any Error>?) in
      guard !s.stopped else { throw BridgeError.stopped }
      if let port = s.port, let url = URL(string: "http://127.0.0.1:\(port)") {
        return (url, nil)
      }
      if let existing = s.startTask { return (nil, existing) }
      let created = Task { [weak self] () throws -> URL in
        guard let self else { throw BridgeError.stopped }
        defer { self.state.withLock { $0.startTask = nil } }
        return try await self.startListener()
      }
      s.startTask = created
      return (nil, created)
    }
    if let existing = existingOrTask.0 { return existing }
    guard let task = existingOrTask.1 else { throw BridgeError.stopped }
    return try await task.value
  }

  /// Verifies the loopback listener is alive and restarts it on a fresh port if iOS reclaimed it.
  /// Returns `true` if the listener was restarted (port changed), `false` if still healthy.
  public func ensureAlive() async throws -> Bool {
    let task = try state.withLock { s -> Task<Bool, any Error> in
      guard !s.stopped else { throw BridgeError.stopped }
      if let existing = s.aliveTask { return existing }
      let created = Task { [weak self] () throws -> Bool in
        guard let self else { throw BridgeError.stopped }
        defer { self.state.withLock { $0.aliveTask = nil } }
        return try await self.performEnsureAlive()
      }
      s.aliveTask = created
      return created
    }
    return try await task.value
  }

  private func performEnsureAlive() async throws -> Bool {
    let current = state.withLock {
      s -> (stopped: Bool, listener: NWListener?, port: UInt16?, startTask: Task<URL, any Error>?) in
      (s.stopped, s.listener, s.port, s.startTask)
    }
    guard !current.stopped else { throw BridgeError.stopped }
    if let starting = current.startTask {
      _ = try await starting.value
      return true
    }
    if let listener = current.listener, let port = current.port,
      await Self.probeLoopback(port: port)
    {
      let stillHealthy = state.withLock { !$0.stopped && $0.listener === listener && $0.port == port }
      if stillHealthy { return false }
    }
    tearDownListenerAndConnections()
    _ = try await start()
    return true
  }

  private func startListener() async throws -> URL {
    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    let listener: NWListener
    do { listener = try NWListener(using: params) } catch {
      throw BridgeError.listenerFailed(error.localizedDescription)
    }

    let waiter = StartWaiter()
    let port: UInt16 = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard waiter.install(continuation) else { return }

        let installed = state.withLock { s -> Bool in
          guard !s.stopped else { return false }
          s.listener = listener
          return true
        }
        guard installed else {
          listener.cancel()
          waiter.finish(.failure(BridgeError.stopped))
          return
        }

        listener.stateUpdateHandler = { [weak self, weak listener] newState in
          guard let listener else { return }
          switch newState {
          case .ready:
            if let port = listener.port?.rawValue {
              self?.state.withLock { if $0.listener === listener { $0.port = port } }
              waiter.finish(.success(port))
            } else {
              self?.clearDeadListener(listener)
              waiter.finish(.failure(BridgeError.listenerFailed("Listener became ready without a port.")))
            }
          case .failed(let error):
            Self.logger.notice("Loopback bridge listener failed: \(error.localizedDescription, privacy: .public)")
            self?.clearDeadListener(listener)
            waiter.finish(.failure(BridgeError.listenerFailed(error.localizedDescription)))
          case .cancelled:
            self?.clearDeadListener(listener)
            waiter.finish(.failure(BridgeError.stopped))
          default:
            break
          }
        }
        listener.newConnectionHandler = { [weak self] connection in
          self?.accept(connection)
        }
        listener.start(queue: Self.queue)
      }
    } onCancel: {
      self.clearDeadListener(listener)
      waiter.finish(.failure(BridgeError.stopped))
    }

    guard let url = URL(string: "http://127.0.0.1:\(port)") else {
      throw BridgeError.listenerFailed("Invalid loopback port \(port).")
    }
    return url
  }

  private func clearDeadListener(_ listener: NWListener) {
    let cleared = state.withLock { s -> Bool in
      guard s.listener === listener else { return false }
      s.listener = nil
      s.port = nil
      return true
    }
    if cleared {
      listener.newConnectionHandler = nil
      listener.stateUpdateHandler = nil
      listener.cancel()
    }
  }

  private func tearDownListenerAndConnections() {
    let torn = state.withLock { s -> (NWListener?, [(NWConnection, Task<Void, Never>?)]) in
      s.port = nil
      let listener = exchange(&s.listener, nil)
      let active = Array(exchange(&s.connections, [:]).values)
      return (listener, active)
    }
    Self.cancelListener(torn.0, connections: torn.1)
  }

  private static func cancelListener(
    _ listener: NWListener?,
    connections: [(NWConnection, Task<Void, Never>?)]
  ) {
    listener?.newConnectionHandler = nil
    listener?.stateUpdateHandler = nil
    listener?.cancel()
    for (connection, task) in connections {
      connection.stateUpdateHandler = nil
      task?.cancel()
      connection.forceCancel()
    }
  }

  private static func probeLoopback(port: UInt16) async -> Bool {
    guard let nwPort = NWEndpoint.Port(rawValue: port) else { return false }
    let connection = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
    let waiter = ProbeWaiter()
    let finish: @Sendable (Bool) -> Void = { alive in
      guard waiter.resolve(alive) else { return }
      connection.stateUpdateHandler = nil
      connection.cancel()
    }
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard waiter.wait(continuation) else { return }
        connection.stateUpdateHandler = { state in
          switch state {
          case .ready: finish(true)
          case .waiting, .failed, .cancelled: finish(false)
          default: break
          }
        }
        Self.queue.asyncAfter(deadline: .now() + .milliseconds(1500)) { finish(false) }
        connection.start(queue: Self.queue)
      }
    } onCancel: {
      finish(false)
    }
  }

  /// Builds the one-time cookie bootstrap URL that sets the loopback auth cookie and redirects to `nextPath`.
  public func bootstrapURL(nextPath: String) -> URL? {
    guard let port = state.withLock({ $0.port }) else { return nil }
    let safePath = nextPath.hasPrefix("/") && !nextPath.hasPrefix("//") ? nextPath : "/"
    var components = URLComponents()
    components.scheme = "http"
    components.host = "127.0.0.1"
    components.port = Int(port)
    components.path = Self.bridgeBootstrapPath
    components.queryItems = [
      URLQueryItem(name: "token", value: secret),
      URLQueryItem(name: "next", value: safePath),
    ]
    return components.url
  }

  /// Checks whether a local bundle or the connected server serves the Omnigent React SPA shell.
  public func probeSPA(mountPath: String = "") async -> Bool {
    if bundledWebRoot != nil { return true }
    let path = mountPath.isEmpty ? "/" : mountPath
    do {
      let req = try core.prepareEmbeddedWebRequest(
        kind: .http,
        method: "GET",
        pathAndQuery: path,
        headers: [HttpHeader(name: "Accept", value: "text/html")],
        body: nil
      )
      let response = try await transports.http.send(request: req)
      guard (200..<300).contains(response.status) else { return false }
      let contentType = response.headers.first { $0.name.lowercased() == "content-type" }?.value.lowercased() ?? ""
      guard contentType.contains("text/html") else { return false }
      let html = String(decoding: response.body.prefix(16_384), as: UTF8.self)
      return html.contains("id=\"root\"") || html.contains("id='root'")
    } catch {
      Self.logger.debug("SPA probe failed: \(error.localizedDescription, privacy: .public)")
      return false
    }
  }

  /// Stops the listener and cancels every active proxy connection.
  public func stop() {
    let torn = state.withLock {
      s -> (
        NWListener?, [(NWConnection, Task<Void, Never>?)], Task<URL, any Error>?,
        Task<Bool, any Error>?
      ) in
      s.stopped = true
      s.port = nil
      let listener = exchange(&s.listener, nil)
      let active = Array(exchange(&s.connections, [:]).values)
      let startTask = exchange(&s.startTask, nil)
      let aliveTask = exchange(&s.aliveTask, nil)
      return (listener, active, startTask, aliveTask)
    }
    torn.2?.cancel()
    torn.3?.cancel()
    Self.cancelListener(torn.0, connections: torn.1)
  }

  private func accept(_ connection: NWConnection) {
    let id = ObjectIdentifier(connection)
    let accepted = state.withLock { s -> Bool in
      guard !s.stopped, s.connections.count < Self.maxConnections else { return false }
      s.connections[id] = (connection, nil)
      return true
    }
    guard accepted else {
      connection.forceCancel()
      return
    }
    // Start the connection and wait until it is ready before invoking receive().
    connection.stateUpdateHandler = { [weak self] newState in
      guard let self else {
        connection.stateUpdateHandler = nil
        connection.forceCancel()
        return
      }
      switch newState {
      case .ready:
        connection.stateUpdateHandler = nil
        let stillAccepted = self.state.withLock { !$0.stopped && $0.connections[id] != nil }
        guard stillAccepted else {
          connection.forceCancel()
          return
        }
        let task = Task { [weak self] in
          defer {
            connection.cancel()
            self?.state.withLock { _ = $0.connections.removeValue(forKey: id) }
          }
          await self?.handleConnection(connection)
        }
        let installed = self.state.withLock { s -> Bool in
          guard !s.stopped, s.connections[id] != nil else { return false }
          s.connections[id] = (connection, task)
          return true
        }
        if !installed {
          task.cancel()
          connection.forceCancel()
        }
      case .failed(let error):
        Self.logger.notice("Loopback bridge connection failed: \(error.localizedDescription, privacy: .public)")
        connection.stateUpdateHandler = nil
        self.state.withLock { _ = $0.connections.removeValue(forKey: id) }
        connection.cancel()
      case .cancelled:
        connection.stateUpdateHandler = nil
        self.state.withLock { _ = $0.connections.removeValue(forKey: id) }
        connection.cancel()
      default:
        break
      }
    }
    connection.start(queue: Self.queue)
  }

  private func handleConnection(_ connection: NWConnection) async {
    let reader = ConnectionReader(connection: connection)
    let writer = ConnectionWriter(connection: connection)
    let expectedOrigin = state.withLock { $0.port }.map { "http://127.0.0.1:\($0)" }

    while !Task.isCancelled {
      guard let request = try? await readRequest(from: reader) else { return }
      let closeAfter = request.wantsClose

      if let origin = request.header("origin")?.lowercased(), origin != "null",
        let expectedOrigin, origin != expectedOrigin
      {
        try? await sendSimpleResponse(writer, status: 403, body: "Forbidden origin", close: true)
        return
      }

      if request.pathOnly == Self.bridgeBootstrapPath {
        await handleBootstrap(request, writer: writer)
        if closeAfter { return }
        continue
      }

      guard hasValidAuthCookie(request) else {
        try? await sendSimpleResponse(writer, status: 403, body: "Unauthorized", close: true)
        return
      }

      if request.isWebSocketUpgrade {
        await handleWebSocket(request, connection: connection, reader: reader, writer: writer)
        return
      }

      if let root = bundledWebRoot, (request.method == "GET" || request.method == "HEAD"),
        !Self.isUpstreamAPIPath(request.pathOnly)
      {
        await handleBundledStatic(request, root: root, writer: writer, close: closeAfter)
        if closeAfter { return }
        continue
      }

      if request.wantsEventStream {
        await handleEventStream(request, connection: connection, reader: reader, writer: writer)
        return
      }

      let keepOpen = await handleHTTP(request, writer: writer, close: closeAfter)
      if !keepOpen || closeAfter { return }
    }
  }

  private func handleBootstrap(_ request: ParsedRequest, writer: ConnectionWriter) async {
    let components = URLComponents(string: "http://127.0.0.1\(request.target)")
    let token = components?.queryItems?.first { $0.name == "token" }?.value ?? ""
    let next = components?.queryItems?.first { $0.name == "next" }?.value ?? "/"
    guard Self.constantTimeEqual(token, secret),
      next.hasPrefix("/"), !next.hasPrefix("//"),
      !next.contains("\r"), !next.contains("\n")
    else {
      try? await sendSimpleResponse(writer, status: 403, body: "Invalid token", close: true)
      return
    }
    let head =
      "HTTP/1.1 302 Found\r\n"
      + "Location: \(next)\r\n"
      + "Set-Cookie: \(Self.bridgeCookieName)=\(secret); Path=/; HttpOnly; SameSite=Lax\r\n"
      + "Cache-Control: no-store\r\n"
      + "Content-Length: 0\r\n"
      + "Connection: keep-alive\r\n\r\n"
    try? await writer.send(Data(head.utf8))
  }

  private func handleBundledStatic(
    _ request: ParsedRequest,
    root: URL,
    writer: ConnectionWriter,
    close: Bool
  ) async {
    let cleanPath = request.pathOnly.removingPercentEncoding ?? request.pathOnly
    let relative = cleanPath.hasPrefix("/") ? String(cleanPath.dropFirst()) : cleanPath
    var candidate = relative.isEmpty ? root.appendingPathComponent("index.html") : root.appendingPathComponent(relative)
    candidate = candidate.standardizedFileURL
    let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
    guard candidate.path.hasPrefix(rootPrefix) else {
      try? await sendSimpleResponse(writer, status: 403, body: "Forbidden", close: close)
      return
    }
    let isDirectory = (try? candidate.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory
    var served = candidate
    if isDirectory == nil || isDirectory == true {
      let ext = candidate.pathExtension.lowercased()
      let isStaticAsset =
        request.pathOnly.hasPrefix("/assets/") || Self.staticAssetExtensions.contains(ext)
      if !isStaticAsset {
        served = root.appendingPathComponent("index.html")
      } else {
        try? await sendSimpleResponse(writer, status: 404, body: "Not found", close: close)
        return
      }
    }
    guard var data = try? Data(contentsOf: served) else {
      try? await sendSimpleResponse(writer, status: 404, body: "Not found", close: close)
      return
    }
    if served.lastPathComponent == "index.html", let html = String(data: data, encoding: .utf8) {
      let rewritten = Self.rewriteBundledIndexHTML(html)
      data = Data(rewritten.utf8)
    }
    let mime = Self.mimeType(for: served.pathExtension.lowercased())
    let cacheControl =
      served.lastPathComponent == "index.html" ? "no-cache" : "public, max-age=31536000, immutable"
    let connectionHeader = close ? "close" : "keep-alive"
    let head =
      "HTTP/1.1 200 OK\r\n"
      + "Content-Type: \(mime)\r\n"
      + "Cache-Control: \(cacheControl)\r\n"
      + "Content-Length: \(data.count)\r\n"
      + "Connection: \(connectionHeader)\r\n\r\n"
    if request.method == "HEAD" {
      try? await writer.send(Data(head.utf8))
    } else {
      var payload = Data(head.utf8)
      payload.append(data)
      try? await writer.send(payload)
    }
  }

  private func handleHTTP(_ request: ParsedRequest, writer: ConnectionWriter, close: Bool) async -> Bool {
    do {
      let authorized = try core.prepareEmbeddedWebRequest(
        kind: .http,
        method: request.method,
        pathAndQuery: request.target,
        headers: request.httpHeaders,
        body: request.body
      )
      var response = try await transports.http.send(request: authorized)
      if response.status == 400, Self.isWrongReplica(response.body) {
        let keylessHeaders = authorized.headers.filter {
          $0.name.lowercased() != "x-databricks-omnigent-slice-key"
        }
        if keylessHeaders.count != authorized.headers.count {
          let retryRequest = HttpRequest(
            method: authorized.method, url: authorized.url, headers: keylessHeaders,
            body: authorized.body)
          response = try await transports.http.send(request: retryRequest)
        }
      }
      let omitBody = request.method == "HEAD" || response.status == 204 || response.status == 304
      let bodyData = omitBody ? Data() : response.body
      var headerLines = "HTTP/1.1 \(response.status) \(Self.reasonPhrase(for: response.status))\r\n"
      for header in response.headers where !Self.strippedResponseHeaders.contains(header.name.lowercased()) {
        let value = header.value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        headerLines += "\(header.name): \(value)\r\n"
      }
      headerLines += "Content-Length: \(omitBody ? 0 : bodyData.count)\r\n"
      headerLines += "Connection: \(close ? "close" : "keep-alive")\r\n\r\n"
      var packet = Data(headerLines.utf8)
      if !bodyData.isEmpty { packet.append(bodyData) }
      try await writer.send(packet)
      return !close
    } catch {
      let status: UInt16 = Self.statusForCoreError(error)
      try? await sendSimpleResponse(writer, status: status, body: error.localizedDescription, close: true)
      return false
    }
  }

  private func handleEventStream(
    _ request: ParsedRequest,
    connection: NWConnection,
    reader: ConnectionReader,
    writer: ConnectionWriter
  ) async {
    let authorized: HttpRequest
    do {
      authorized = try core.prepareEmbeddedWebRequest(
        kind: .eventStream,
        method: request.method,
        pathAndQuery: request.target,
        headers: request.httpHeaders,
        body: request.body
      )
    } catch {
      try? await sendSimpleResponse(writer, status: Self.statusForCoreError(error), body: error.localizedDescription, close: true)
      return
    }

    let sink = BridgeEventStreamSink()
    let handle: any StreamHandle
    do {
      handle = try transports.eventStreams.startStream(request: authorized, sink: sink)
    } catch {
      try? await sendSimpleResponse(writer, status: 502, body: error.localizedDescription, close: true)
      return
    }

    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        var sentHead = false
        for await event in sink.events {
          switch event {
          case .response(let status, let headers):
            sentHead = true
            var head = "HTTP/1.1 \(status) \(Self.reasonPhrase(for: status))\r\n"
            for header in headers where !Self.strippedResponseHeaders.contains(header.name.lowercased()) {
              let value = header.value.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
              head += "\(header.name): \(value)\r\n"
            }
            head += "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            guard (try? await writer.send(Data(head.utf8))) != nil else { return }
          case .chunk(let data):
            guard sentHead, !data.isEmpty else { continue }
            var frame = Data("\(String(data.count, radix: 16))\r\n".utf8)
            frame.append(data)
            frame.append(Data("\r\n".utf8))
            guard (try? await writer.send(frame)) != nil else { return }
          case .finished(let failure):
            if sentHead {
              try? await writer.send(Data("0\r\n\r\n".utf8))
            } else {
              let message = failure.map { String(describing: $0) } ?? "Upstream event stream ended."
              try? await self.sendSimpleResponse(writer, status: 502, body: message, close: true)
            }
            return
          }
        }
        if !sentHead, !Task.isCancelled {
          try? await self.sendSimpleResponse(
            writer, status: 502, body: "Upstream event stream ended.", close: true)
        }
      }
      group.addTask {
        // Watch for client disconnect so upstream SSE cancels promptly.
        await reader.waitForEOF()
      }
      _ = await group.next()
      group.cancelAll()
      sink.stop()
      handle.cancel()
      connection.cancel()
    }
  }

  private func handleWebSocket(
    _ request: ParsedRequest,
    connection: NWConnection,
    reader: ConnectionReader,
    writer: ConnectionWriter
  ) async {
    guard let key = request.header("sec-websocket-key")?.trimmingCharacters(in: .whitespaces), !key.isEmpty else {
      try? await sendSimpleResponse(writer, status: 400, body: "Missing Sec-WebSocket-Key", close: true)
      return
    }
    let authorized: HttpRequest
    do {
      authorized = try core.prepareEmbeddedWebRequest(
        kind: .webSocket,
        method: "GET",
        pathAndQuery: request.target,
        headers: request.httpHeaders,
        body: nil
      )
    } catch {
      try? await sendSimpleResponse(writer, status: Self.statusForCoreError(error), body: error.localizedDescription, close: true)
      return
    }

    let sink = BridgeWebSocketSink()
    let socket: any WebSocketHandle
    do {
      socket = try transports.webSockets.startSocket(request: authorized, sink: sink)
    } catch {
      try? await sendSimpleResponse(writer, status: 502, body: error.localizedDescription, close: true)
      return
    }

    switch await sink.waitForOpen() {
    case .opened:
      let digest = Insecure.SHA1.hash(data: Data((key + Self.websocketGUID).utf8))
      let accept = Data(digest).base64EncodedString()
      let handshake =
        "HTTP/1.1 101 Switching Protocols\r\n"
        + "Upgrade: websocket\r\n"
        + "Connection: Upgrade\r\n"
        + "Sec-WebSocket-Accept: \(accept)\r\n\r\n"
      guard (try? await writer.send(Data(handshake.utf8))) != nil else {
        socket.close(code: 1001, reason: "")
        return
      }
    case .ended(let end):
      let status: UInt16 = if case .handshakeRejected(let code) = end { code } else { 502 }
      try? await sendSimpleResponse(writer, status: status, body: "WebSocket rejected", close: true)
      return
    }

    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for await event in sink.events {
          switch event {
          case .message(let msg):
            let encoded: Data
            switch msg {
            case .text(let text): encoded = Self.encodeWebSocketFrame(opcode: 0x1, payload: Data(text.utf8))
            case .binary(let bytes): encoded = Self.encodeWebSocketFrame(opcode: 0x2, payload: bytes)
            }
            guard (try? await writer.send(encoded)) != nil else { return }
          case .ended(let end):
            var payload = Data()
            if case .closed(let code, let reason) = end {
              payload.append(UInt8((code >> 8) & 0xFF))
              payload.append(UInt8(code & 0xFF))
              payload.append(Data(reason.utf8.prefix(123)))
            }
            try? await writer.send(Self.encodeWebSocketFrame(opcode: 0x8, payload: payload))
            return
          }
        }
      }
      group.addTask {
        func sendMessage(opcode: UInt8, payload: Data) async -> Bool {
          if opcode == 0x1 {
            let text = String(decoding: payload, as: UTF8.self)
            return (try? await socket.sendText(text: text)) != nil
          }
          return (try? await socket.sendBinary(bytes: payload)) != nil
        }
        var fragmentOpcode: UInt8 = 0
        var fragmentBuffer = Data()
        while !Task.isCancelled {
          guard let frame = try? await Self.readWebSocketFrame(from: reader) else { return }
          switch frame.opcode {
          case 0x9:  // Ping -> Pong
            try? await writer.send(Self.encodeWebSocketFrame(opcode: 0xA, payload: frame.payload))
          case 0xA:  // Pong
            break
          case 0x8:  // Close
            let code: UInt16
            let reason: String
            if frame.payload.count >= 2 {
              code = (UInt16(frame.payload[0]) << 8) | UInt16(frame.payload[1])
              reason = String(decoding: frame.payload.dropFirst(2), as: UTF8.self)
            } else {
              (code, reason) = (1000, "")
            }
            socket.close(code: code, reason: reason)
            return
          case 0x1, 0x2:
            if frame.fin {
              guard await sendMessage(opcode: frame.opcode, payload: frame.payload) else { return }
            } else {
              fragmentOpcode = frame.opcode
              fragmentBuffer = frame.payload
            }
          case 0x0:  // Continuation
            guard fragmentOpcode != 0 else { return }
            fragmentBuffer.append(frame.payload)
            guard fragmentBuffer.count <= URLSessionWebSocketTransport.maximumMessageSize else { return }
            if frame.fin {
              let full = exchange(&fragmentBuffer, Data())
              let op = exchange(&fragmentOpcode, 0)
              guard await sendMessage(opcode: op, payload: full) else { return }
            }
          default:
            return
          }
        }
      }
      _ = await group.next()
      group.cancelAll()
      sink.stop()
      socket.close(code: 1001, reason: "")
      connection.cancel()
    }
  }

  private func hasValidAuthCookie(_ request: ParsedRequest) -> Bool {
    for header in request.headers where header.name.lowercased() == "cookie" {
      for part in header.value.split(separator: ";") {
        let trimmed = part.trimmingCharacters(in: .whitespaces)
        guard let eq = trimmed.firstIndex(of: "=") else { continue }
        let name = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
        let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        if name == Self.bridgeCookieName, Self.constantTimeEqual(value, secret) {
          return true
        }
      }
    }
    return false
  }

  private func readRequest(from reader: ConnectionReader) async throws -> ParsedRequest {
    let headData = try await reader.readUntil(Data("\r\n\r\n".utf8), maxLength: Self.maxHeaderBytes)
    guard let headText = String(data: headData, encoding: .utf8) else { throw BridgeError.stopped }
    let lines = headText.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { throw BridgeError.stopped }
    let parts = requestLine.split(separator: " ", maxSplits: 2)
    guard parts.count == 3 else { throw BridgeError.stopped }
    let method = String(parts[0]).uppercased()
    let target = String(parts[1])
    let version = String(parts[2])

    var headers: [(name: String, value: String)] = []
    for line in lines.dropFirst() where !line.isEmpty {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].trimmingCharacters(in: .whitespaces)
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers.append((name, value))
    }

    let isChunked = headers.contains {
      $0.name.lowercased() == "transfer-encoding" && $0.value.lowercased().contains("chunked")
    }
    let body: Data?
    if isChunked {
      body = try await readChunkedBody(from: reader)
    } else if let lengthHeader = headers.first(where: { $0.name.lowercased() == "content-length" })?.value,
      let length = Int(lengthHeader), length > 0
    {
      guard length <= Self.maxBodyBytes else { throw BridgeError.stopped }
      body = try await reader.readExact(length)
    } else {
      body = nil
    }

    return ParsedRequest(method: method, target: target, version: version, headers: headers, body: body)
  }

  private func readChunkedBody(from reader: ConnectionReader) async throws -> Data {
    var result = Data()
    while true {
      let lineData = try await reader.readUntil(Data("\r\n".utf8), maxLength: 1024)
      guard let line = String(data: lineData, encoding: .ascii) else { throw BridgeError.stopped }
      let hex = line.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
      guard let size = Int(hex, radix: 16), size >= 0, result.count + size <= Self.maxBodyBytes else {
        throw BridgeError.stopped
      }
      if size == 0 {
        _ = try await reader.readExact(2)  // trailing CRLF
        return result
      }
      result.append(try await reader.readExact(size))
      _ = try await reader.readExact(2)  // chunk CRLF
    }
  }

  private func sendSimpleResponse(
    _ writer: ConnectionWriter,
    status: UInt16,
    body: String,
    close: Bool
  ) async throws {
    let data = Data(body.utf8)
    let head =
      "HTTP/1.1 \(status) \(Self.reasonPhrase(for: status))\r\n"
      + "Content-Type: text/plain; charset=utf-8\r\n"
      + "Content-Length: \(data.count)\r\n"
      + "Connection: \(close ? "close" : "keep-alive")\r\n\r\n"
    var packet = Data(head.utf8)
    packet.append(data)
    try await writer.send(packet)
  }

  private struct WebSocketFrame {
    let fin: Bool
    let opcode: UInt8
    let payload: Data
  }

  private static func readWebSocketFrame(from reader: ConnectionReader) async throws -> WebSocketFrame {
    let header = try await reader.readExact(2)
    let b0 = header[header.startIndex]
    let b1 = header[header.startIndex + 1]
    let fin = (b0 & 0x80) != 0
    let opcode = b0 & 0x0F
    let masked = (b1 & 0x80) != 0
    var length = Int(b1 & 0x7F)
    if length == 126 {
      let ext = try await reader.readExact(2)
      length = (Int(ext[ext.startIndex]) << 8) | Int(ext[ext.startIndex + 1])
    } else if length == 127 {
      let ext = try await reader.readExact(8)
      var total: UInt64 = 0
      for byte in ext { total = (total << 8) | UInt64(byte) }
      guard total <= UInt64(URLSessionWebSocketTransport.maximumMessageSize), let exact = Int(exactly: total) else {
        throw BridgeError.stopped
      }
      length = exact
    }
    guard length <= URLSessionWebSocketTransport.maximumMessageSize else { throw BridgeError.stopped }
    let mask = masked ? Array(try await reader.readExact(4)) : []
    var payload = length > 0 ? Array(try await reader.readExact(length)) : []
    if masked {
      for idx in payload.indices {
        payload[idx] ^= mask[idx & 3]
      }
    }
    return WebSocketFrame(fin: fin, opcode: opcode, payload: Data(payload))
  }

  private static func encodeWebSocketFrame(opcode: UInt8, payload: Data) -> Data {
    var out = Data()
    out.reserveCapacity(payload.count + 10)
    out.append(0x80 | (opcode & 0x0F))
    let count = payload.count
    if count < 126 {
      out.append(UInt8(count))
    } else if count <= Int(UInt16.max) {
      out.append(126)
      out.append(UInt8((count >> 8) & 0xFF))
      out.append(UInt8(count & 0xFF))
    } else {
      out.append(127)
      let len64 = UInt64(count)
      for shift in stride(from: 56, through: 0, by: -8) {
        out.append(UInt8((len64 >> shift) & 0xFF))
      }
    }
    out.append(payload)
    return out
  }

  private static let strippedResponseHeaders: Set<String> = [
    "transfer-encoding", "content-encoding", "content-length", "connection",
    "keep-alive", "set-cookie", "strict-transport-security", "content-security-policy",
  ]

  private static let staticAssetExtensions: Set<String> = [
    "js", "mjs", "css", "map", "svg", "png", "jpg", "jpeg", "gif", "webp", "ico",
    "woff", "woff2", "ttf", "otf", "wasm", "json", "txt", "xml", "webmanifest",
  ]

  private static func rewriteBundledIndexHTML(_ html: String) -> String {
    var rewritten = html.replacingOccurrences(of: "=\"./", with: "=\"/")
    if let range = rewritten.range(of: "<base[^>]*>", options: .regularExpression) {
      rewritten.removeSubrange(range)
    }
    return rewritten
  }

  private static func isWrongReplica(_ body: Data) -> Bool {
    guard !body.isEmpty,
      let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    else { return false }
    if let error = json["error"] as? [String: Any], error["code"] as? String == "wrong_replica" {
      return true
    }
    return json["code"] as? String == "wrong_replica"
  }

  private static func isUpstreamAPIPath(_ path: String) -> Bool {
    path == "/health" || path == "/v1" || path.hasPrefix("/v1/")
      || path == "/api" || path.hasPrefix("/api/")
      || path == "/auth" || path.hasPrefix("/auth/")
      || path.hasPrefix("/.well-known/")
  }

  private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
    let a = Array(lhs.utf8)
    let b = Array(rhs.utf8)
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for idx in a.indices { diff |= a[idx] ^ b[idx] }
    return diff == 0
  }

  private static func statusForCoreError(_ error: any Error) -> UInt16 {
    guard let coreError = error as? CoreError else { return 502 }
    switch coreError {
    case .Session(.forbidden, _, _, _, _): return 403
    case .Session(.notConnected, _, _, _, _): return 503
    default: return 502
    }
  }

  private static func mimeType(for ext: String) -> String {
    switch ext {
    case "html": "text/html; charset=utf-8"
    case "js", "mjs": "application/javascript; charset=utf-8"
    case "css": "text/css; charset=utf-8"
    case "json", "map": "application/json; charset=utf-8"
    case "svg": "image/svg+xml"
    case "png": "image/png"
    case "jpg", "jpeg": "image/jpeg"
    case "webp": "image/webp"
    case "ico": "image/x-icon"
    case "woff": "font/woff"
    case "woff2": "font/woff2"
    case "wasm": "application/wasm"
    default: "application/octet-stream"
    }
  }

  private static func reasonPhrase(for status: UInt16) -> String {
    switch status {
    case 101: "Switching Protocols"
    case 200: "OK"
    case 201: "Created"
    case 202: "Accepted"
    case 204: "No Content"
    case 302: "Found"
    case 304: "Not Modified"
    case 400: "Bad Request"
    case 401: "Unauthorized"
    case 403: "Forbidden"
    case 404: "Not Found"
    case 409: "Conflict"
    case 422: "Unprocessable Entity"
    case 429: "Too Many Requests"
    case 500: "Internal Server Error"
    case 502: "Bad Gateway"
    case 503: "Service Unavailable"
    default: "Status"
    }
  }
}

private final class StartWaiter: Sendable {
  private enum State {
    case idle, done
    case waiting(CheckedContinuation<UInt16, any Error>)
    case ready(Result<UInt16, any Error>)
  }

  private let state = Mutex(State.idle)

  func install(_ continuation: CheckedContinuation<UInt16, any Error>) -> Bool {
    let early = state.withLock { current -> Result<UInt16, any Error>? in
      if case .ready(let result) = exchange(&current, .waiting(continuation)) {
        current = .done
        return result
      }
      return nil
    }
    if let early {
      continuation.resume(with: early)
      return false
    }
    return true
  }

  func finish(_ result: Result<UInt16, any Error>) {
    let continuation = state.withLock { current -> CheckedContinuation<UInt16, any Error>? in
      switch current {
      case .idle:
        current = .ready(result)
        return nil
      case .waiting(let cont):
        current = .done
        return cont
      case .ready, .done:
        return nil
      }
    }
    continuation?.resume(with: result)
  }
}

private final class ProbeWaiter: Sendable {
  private enum State {
    case idle, done
    case waiting(CheckedContinuation<Bool, Never>)
    case ready(Bool)
  }

  private let state = Mutex(State.idle)

  func wait(_ continuation: CheckedContinuation<Bool, Never>) -> Bool {
    let early = state.withLock { current -> Bool? in
      if case .ready(let value) = exchange(&current, .waiting(continuation)) {
        current = .done
        return value
      }
      return nil
    }
    if let early {
      continuation.resume(returning: early)
      return false
    }
    return true
  }

  func resolve(_ value: Bool) -> Bool {
    let outcome = state.withLock { current -> (won: Bool, continuation: CheckedContinuation<Bool, Never>?) in
      switch current {
      case .idle:
        current = .ready(value)
        return (true, nil)
      case .waiting(let continuation):
        current = .done
        return (true, continuation)
      case .ready, .done:
        return (false, nil)
      }
    }
    outcome.continuation?.resume(returning: value)
    return outcome.won
  }
}

private struct ParsedRequest {
  let method: String
  let target: String
  let version: String
  let headers: [(name: String, value: String)]
  let body: Data?

  var pathOnly: String {
    target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
  }

  func header(_ lowercasedName: String) -> String? {
    headers.first { $0.name.lowercased() == lowercasedName }?.value
  }

  var wantsClose: Bool {
    let conn = header("connection")?.lowercased() ?? ""
    if conn.contains("close") { return true }
    return version == "HTTP/1.0" && !conn.contains("keep-alive")
  }

  var isWebSocketUpgrade: Bool {
    header("upgrade")?.lowercased() == "websocket"
  }

  var wantsEventStream: Bool {
    (header("accept")?.lowercased().contains("text/event-stream") ?? false)
      || pathOnly.hasSuffix("/stream")
  }

  var httpHeaders: [HttpHeader] {
    headers.map { HttpHeader(name: $0.name, value: $0.value) }
  }
}

private actor ConnectionWriter {
  private let connection: NWConnection
  init(connection: NWConnection) { self.connection = connection }
  func send(_ data: Data) async throws {
    try await connection.sendAsync(data)
  }
}

private actor ConnectionReader {
  private let connection: NWConnection
  private var buffer = Data()

  init(connection: NWConnection) { self.connection = connection }

  func readUntil(_ delimiter: Data, maxLength: Int) async throws -> Data {
    while true {
      if let range = buffer.range(of: delimiter) {
        let slice = Data(buffer[..<range.lowerBound])
        buffer.removeSubrange(..<range.upperBound)
        return slice
      }
      if buffer.count >= maxLength { throw LocalWebAppBridge.BridgeError.stopped }
      let chunk = try await connection.receiveChunk(
        maximumLength: min(16_384, maxLength - buffer.count + delimiter.count),
        onEOF: LocalWebAppBridge.BridgeError.stopped
      )
      buffer.append(chunk)
    }
  }

  func readExact(_ count: Int) async throws -> Data {
    guard count > 0 else { return Data() }
    while buffer.count < count {
      let chunk = try await connection.receiveChunk(
        maximumLength: max(4096, min(65_536, count - buffer.count)),
        onEOF: LocalWebAppBridge.BridgeError.stopped
      )
      buffer.append(chunk)
    }
    let slice = Data(buffer.prefix(count))
    buffer.removeFirst(count)
    return slice
  }

  func waitForEOF() async {
    while !Task.isCancelled {
      do {
        _ = try await connection.receiveChunk(
          maximumLength: 1024,
          onEOF: LocalWebAppBridge.BridgeError.stopped
        )
      } catch { return }
    }
  }
}

private final class BridgeEventStreamSink: ByteSinkReceiving, Sendable {
  enum Event: Sendable {
    case response(UInt16, [HttpHeader])
    case chunk(Data)
    case finished(ConnectionFailure?)
  }

  let events: AsyncStream<Event>
  private let continuation: AsyncStream<Event>.Continuation
  private let stopped = Mutex(false)

  init() {
    (events, continuation) = AsyncStream.makeStream()
  }

  func stop() {
    stopped.withLock { $0 = true }
    continuation.finish()
  }

  func response(status: UInt16, headers: [HttpHeader]) {
    if !stopped.withLock({ $0 }) { continuation.yield(.response(status, headers)) }
  }

  func chunk(bytes: Data) {
    if !stopped.withLock({ $0 }) { continuation.yield(.chunk(bytes)) }
  }

  func finish(failure: ConnectionFailure?) {
    if !stopped.withLock({ $0 }) { continuation.yield(.finished(failure)) }
    continuation.finish()
  }
}

private final class BridgeWebSocketSink: MessageSinkReceiving, Sendable {
  enum Event: Sendable {
    case message(SocketMessage)
    case ended(SocketEnd)
  }

  enum OpenOutcome: Sendable {
    case opened
    case ended(SocketEnd)
  }

  private struct OpenState {
    var stopped = false
    var outcome: OpenOutcome?
    var waiter: CheckedContinuation<OpenOutcome, Never>?
  }

  let events: AsyncStream<Event>
  private let continuation: AsyncStream<Event>.Continuation
  private let state = Mutex(OpenState())

  init() {
    (events, continuation) = AsyncStream.makeStream()
  }

  func waitForOpen() async -> OpenOutcome {
    await withCheckedContinuation { cont in
      let immediate = state.withLock { s -> OpenOutcome? in
        if let outcome = s.outcome { return outcome }
        if s.stopped { return .ended(.closed(code: 1001, reason: "")) }
        s.waiter = cont
        return nil
      }
      if let immediate { cont.resume(returning: immediate) }
    }
  }

  func stop() {
    let waiter = state.withLock { s -> CheckedContinuation<OpenOutcome, Never>? in
      s.stopped = true
      if s.outcome == nil { s.outcome = .ended(.closed(code: 1001, reason: "")) }
      return exchange(&s.waiter, nil)
    }
    waiter?.resume(returning: .ended(.closed(code: 1001, reason: "")))
    continuation.finish()
  }

  func opened() {
    let waiter = state.withLock { s -> CheckedContinuation<OpenOutcome, Never>? in
      guard s.outcome == nil else { return nil }
      s.outcome = .opened
      return exchange(&s.waiter, nil)
    }
    waiter?.resume(returning: .opened)
  }

  func message(message: SocketMessage) {
    if !state.withLock({ $0.stopped }) { continuation.yield(.message(message)) }
  }

  func ended(end: SocketEnd) {
    let (stopped, waiter) = state.withLock { s -> (Bool, CheckedContinuation<OpenOutcome, Never>?) in
      if s.outcome == nil { s.outcome = .ended(end) }
      return (s.stopped, exchange(&s.waiter, nil))
    }
    waiter?.resume(returning: .ended(end))
    if !stopped { continuation.yield(.ended(end)) }
    continuation.finish()
  }
}
