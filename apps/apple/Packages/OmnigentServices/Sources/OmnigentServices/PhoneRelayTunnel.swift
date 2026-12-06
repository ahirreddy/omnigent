#if os(macOS)
  import Foundation
  import Network

  /// One authenticated CONNECT session. Network.framework applies backpressure in each direction.
  @MainActor final class PhoneRelayTunnel {
    private static let queue = DispatchQueue(label: "ai.omnigent.phone-relay", qos: .utility)
    private static let maxHead = 8192
    private let client: NWConnection
    private let target: PhoneRelayTarget
    private let onRoute: @MainActor (RelayError?) -> Void
    private let onStop: @MainActor () -> Void
    private var upstream: NWConnection?
    private var deadline: Task<Void, Never>?
    private var head = Data()
    private var sentConnectResponse = false
    private var stopped = false
    private var finishedDirections = 0

    init(
      client: NWConnection, target: PhoneRelayTarget,
      onRoute: @escaping @MainActor (RelayError?) -> Void,
      onStop: @escaping @MainActor () -> Void
    ) {
      self.client = client
      self.target = target
      self.onRoute = onRoute
      self.onStop = onStop
    }

    func start() {
      deadline = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        guard let self else { return }
        if upstream != nil, !sentConnectResponse { onRoute(connectionError) }
        stop()
      }
      client.stateUpdateHandler = { [weak self] state in
        switch state {
        case .failed, .waiting, .cancelled: Task { @MainActor in self?.stop() }
        default: break
        }
      }
      client.start(queue: Self.queue)
      readHead()
    }

    func stop(gracefully: Bool = false) {
      guard !stopped else { return }
      stopped = true
      deadline?.cancel()
      deadline = nil
      if gracefully { client.cancel() } else { client.forceCancel() }
      upstream?.forceCancel()
      onStop()
    }

    private func readHead() {
      let remaining = Self.maxHead - head.count
      client.receive(
        minimumIncompleteLength: 1, maximumLength: remaining,
        completion: { [weak self] data, _, eof, error in
          Task { @MainActor in
            guard let self, !self.stopped else { return }
            guard error == nil, let data, !data.isEmpty else {
              self.stop()
              return
            }
            let searchStart = max(0, self.head.count - 3)
            self.head.append(data)
            if let separator = self.head.range(
              of: Data("\r\n\r\n".utf8), in: searchStart..<self.head.count)
            {
              guard self.target.permits(head: self.head[..<separator.lowerBound]) else {
                self.reject("403 Forbidden")
                return
              }
              let earlyBytes = Data(self.head[separator.upperBound...])
              self.head = Data()
              self.connect(earlyBytes, eof: eof)
            } else if self.head.count == Self.maxHead || eof {
              self.reject("400 Bad Request")
            } else {
              self.readHead()
            }
          }
        })
    }

    private func reject(_ status: String) {
      upstream?.forceCancel()
      upstream = nil
      client.send(
        content: Data("HTTP/1.1 \(status)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8),
        contentContext: .finalMessage, isComplete: true,
        completion: .contentProcessed { [weak self] error in
          Task { @MainActor in self?.stop(gracefully: error == nil) }
        })
    }

    private func connect(_ earlyBytes: Data, eof: Bool) {
      let remote = target.connection()
      upstream = remote
      remote.stateUpdateHandler = { [weak self, weak remote] state in
        Task { @MainActor in
          guard let self, let remote, self.upstream === remote, !self.stopped else { return }
          await self.upstreamChanged(state, remote: remote, earlyBytes: earlyBytes, eof: eof)
        }
      }
      remote.start(queue: Self.queue)
    }

    private func upstreamChanged(
      _ state: NWConnection.State, remote: NWConnection, earlyBytes: Data, eof: Bool
    ) async {
      switch state {
      case .ready:
        await self.acceptUpstream(remote, earlyBytes: earlyBytes, eof: eof)
      case .waiting:
        // Network.framework can resume a pending connection within the handshake deadline.
        if self.deadline == nil { self.stop() }
      case .failed:
        self.onRoute(connectionError)
        if self.sentConnectResponse { self.stop() } else { self.reject("502 Bad Gateway") }
      default: break
      }
    }

    private var connectionError: RelayError {
      target.gateway == nil ? .serverUnreachable : .gatewayDenied
    }

    private func acceptUpstream(_ remote: NWConnection, earlyBytes: Data, eof: Bool) async {
      do {
        if target.gateway != nil {
          try await PhoneRelayGateway.open(remote, authority: target.authority)
        }
        guard !stopped, upstream === remote else { return }
        guard try target.gatewayIsCurrent() else { throw RelayError.gatewayChanged }
      } catch {
        guard !stopped, upstream === remote else { return }
        onRoute(error as? RelayError ?? connectionError)
        reject("502 Bad Gateway")
        return
      }
      onRoute(nil)
      beginForwarding(remote, earlyBytes: earlyBytes, eof: eof)
    }

    private func beginForwarding(_ remote: NWConnection, earlyBytes: Data, eof: Bool) {
      sentConnectResponse = true
      client.send(
        content: Data("HTTP/1.1 200 Connection Established\r\n\r\n".utf8),
        completion: .contentProcessed { [weak self] error in
          Task { @MainActor in
            guard let self, !self.stopped else { return }
            guard error == nil else {
              self.stop()
              return
            }
            self.verifyServerName(earlyBytes, eof: eof, remote: remote)
          }
        })
    }

    private func verifyServerName(_ bytes: Data, eof: Bool, remote: NWConnection) {
      switch PhoneRelayClientHello.inspect(bytes, hostname: target.hostname) {
      case .denied:
        stop()
      case .allowed:
        startCopying(bytes, eof: eof, remote: remote)
      case .readThrough(let count):
        guard !eof else {
          stop()
          return
        }
        let remaining = count - bytes.count
        client.receive(
          minimumIncompleteLength: remaining, maximumLength: remaining,
          completion: { [weak self] more, _, ended, error in
            Task { @MainActor in
              guard let self, !self.stopped else { return }
              guard error == nil, let more, !more.isEmpty else {
                self.stop()
                return
              }
              self.verifyServerName(bytes + more, eof: ended, remote: remote)
            }
          })
      }
    }

    private func startCopying(_ bytes: Data, eof: Bool, remote: NWConnection) {
      let client = self.client
      let finished: @Sendable (Bool) -> Void = { [weak self] succeeded in
        Task { @MainActor in
          guard let self, !self.stopped else { return }
          self.finishedDirections += 1
          if !succeeded || self.finishedDirections == 2 { self.stop(gracefully: succeeded) }
        }
      }
      Self.copy(from: remote, to: client, finished: finished)
      Self.forward(bytes, eof: eof, from: client, to: remote, finished: finished)
      deadline?.cancel()
      deadline = nil
    }

    private nonisolated static func copy(
      from source: NWConnection, to destination: NWConnection,
      finished: @escaping @Sendable (Bool) -> Void
    ) {
      source.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { data, _, eof, error in
        guard error == nil, eof || data?.isEmpty == false else {
          finished(false)
          return
        }
        forward(data, eof: eof, from: source, to: destination, finished: finished)
      }
    }

    private nonisolated static func forward(
      _ data: Data?, eof: Bool, from source: NWConnection,
      to destination: NWConnection, finished: @escaping @Sendable (Bool) -> Void
    ) {
      destination.send(
        content: data, contentContext: eof ? .finalMessage : .defaultMessage, isComplete: true,
        completion: .contentProcessed { error in
          if error != nil {
            finished(false)
          } else if eof {
            finished(true)
          } else {
            copy(from: source, to: destination, finished: finished)
          }
        })
    }
  }
#endif
