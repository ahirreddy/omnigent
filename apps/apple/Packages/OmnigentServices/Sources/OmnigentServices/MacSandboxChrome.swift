#if os(macOS)
  import Darwin
  public import Foundation
  public import OmnigentCoreFFI
  import OmnigentPlatform
  import Synchronization

  /// Launches a private Chrome viewer through the Mac user’s sandbox CLI.
  public final class MacSandboxChrome: SandboxChromeTransport {
    /// The provider that the local executable can manage.
    public var provider: String { executable.lastPathComponent }

    let executable: URL
    let resolve: @Sendable (String, String) async throws -> String?

    init(executable: URL, resolve: @escaping @Sendable (String, String) async throws -> String?) {
      self.executable = executable
      self.resolve = resolve
    }

    /// Available to the standalone Mac build when the local CLI is installed.
    public static func installed(core: ClientCore) -> Self? {
      guard let executable = MacSandboxCLI.executable else { return nil }
      return Self(executable: executable) { sessionID, accountID in
        try await core.sandboxChromeHost(
          sessionId: sessionID, accountId: accountID, provider: executable.lastPathComponent)
      }
    }

    /// The shared driver sends only Chrome viewer messages, never workspace headers.
    public func openSandboxChrome(sessionId: String, accountId: String, sink: MessageSink)
      throws(TransportError) -> any WebSocketHandle
    {
      start(sessionID: sessionId, accountID: accountId, sink: sink)
    }

    func start(sessionID: String, accountID: String, sink: any MessageSinkReceiving)
      -> any WebSocketHandle
    {
      let socket = SandboxChromeSocket()
      Task {
        do {
          guard let name = try await resolve(sessionID, accountID) else {
            socket.end(4462, sink: sink)
            return
          }
          DispatchQueue.global(qos: .userInitiated).async { [executable] in
            socket.run(executable: executable, name: name, sink: sink)
          }
        } catch {
          socket.end(4462, sink: sink)
        }
      }
      return socket
    }
  }

  /// Only the reader calls the sink. It may block on the phone relay's one-frame credit.
  private final class SandboxChromeSocket: WebSocketHandle {
    private struct State {
      var stopped = false
      var process: Process?
      var input: FileHandle?
    }

    private struct Status: Decodable {
      let name: String
      let state: String
    }

    private let state = Mutex(State())
    private let writer = DispatchQueue(label: "ai.omnigent.sandbox.input", qos: .userInitiated)

    // The script is a separate argument to a fixed command, never shell-interpolated.
    private static let command = #"""
      runner=$(readlink -f "$(command -v omnigent)") || exit 1
      exec "$(dirname "$runner")/python3" -I -B -c "$1"
      """#

    func run(executable: URL, name: String, sink: any MessageSinkReceiving) {
      var failure: UInt16 = 4461
      do {
        guard try active(executable, name: name) else {
          end(4462, sink: sink)
          return
        }
        failure = 4460
        guard let url = Bundle.module.url(forResource: "sandbox_chrome", withExtension: "py") else {
          end(failure, sink: sink)
          return
        }
        let script = try String(contentsOf: url, encoding: .utf8)
        failure = 4463
        let input = Pipe()
        let output = Pipe()
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
          end(failure, sink: sink)
          return
        }
        let process = try launch(
          executable, ["ssh", "--quiet", name, "--", "sh", "-c", Self.command, "chrome", script],
          input: input, output: output)
        let deadline = timeout(process, seconds: 25)
        defer { deadline.cancel() }
        var opened = false
        while !state.withLock({ $0.stopped }) {
          let frame = try SandboxChromeFrame.read(from: output.fileHandleForReading)
          if case .closed(let code) = frame {
            end(code, sink: sink)
            return
          }
          if !opened {
            deadline.cancel()
            opened = true
            sink.opened()
            failure = 1006
          }
          if case .message(let message) = frame { sink.message(message: message) }
        }
      } catch {
        end(failure, sink: sink)
      }
    }

    /// Never wake a stopped sandbox to open a browser.
    private func active(_ executable: URL, name: String) throws -> Bool {
      let output = Pipe()
      let process = try launch(
        executable, ["status", "--quiet", name, "--json"], input: nil, output: output)
      let deadline = timeout(process, seconds: 10)
      defer { deadline.cancel() }
      let data = try output.fileHandleForReading.readToEnd() ?? Data()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw TransportError.Offline(message: "Sandbox status failed.")
      }
      let host = try MacSandboxCLI.decodeStatus(Status.self, from: data, executable: executable)
      return host.name == name && host.state == "ACTIVE"
    }

    private func launch(_ executable: URL, _ arguments: [String], input: Pipe?, output: Pipe)
      throws -> Process
    {
      let process = Process()
      process.executableURL = executable
      process.arguments = arguments
      process.standardOutput = output
      process.standardError = FileHandle.nullDevice
      if let input {
        process.standardInput = input
      } else {
        process.standardInput = FileHandle.nullDevice
      }
      guard !state.withLock({ $0.stopped }) else { throw CancellationError() }
      try process.run()
      let cancelled = state.withLock { state in
        if state.stopped { return true }
        state.process = process
        state.input = input?.fileHandleForWriting
        return false
      }
      if cancelled {
        if process.isRunning { process.terminate() }
        throw CancellationError()
      }
      return process
    }

    private func timeout(_ process: Process, seconds: Int) -> DispatchWorkItem {
      let deadline = DispatchWorkItem {
        if process.isRunning { process.terminate() }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds), execute: deadline)
      return deadline
    }

    func end(_ code: UInt16, sink: any MessageSinkReceiving) {
      if stop() { sink.ended(end: .closed(code: code, reason: "")) }
    }

    func close(code: UInt16, reason: String) { _ = stop() }

    private func stop() -> Bool {
      let previous = state.withLock { state -> State in
        let previous = state
        state = State(stopped: true)
        return previous
      }
      if let process = previous.process {
        writer.async {
          do { try previous.input?.close() } catch {
            // The peer may already have closed its end.
            if process.isRunning { process.terminate() }
          }
        }
        _ = timeout(process, seconds: previous.input == nil ? 0 : 2)
      }
      return !previous.stopped
    }

    func sendText(text: String) async throws(TransportError) {
      let bytes = try SandboxChromeFrame.control(text)
      let sent = await withCheckedContinuation { continuation in
        writer.async { [self] in
          guard let input = state.withLock({ $0.input }) else {
            continuation.resume(returning: false)
            return
          }
          do {
            try input.write(contentsOf: bytes)
            continuation.resume(returning: true)
          } catch {
            continuation.resume(returning: false)
          }
        }
      }
      guard sent else { throw .Offline(message: "The sandbox viewer disconnected.") }
    }

    func sendBinary(bytes: Data) throws(TransportError) {
      throw .Other(message: "Chrome accepts text controls only.")
    }
  }

  /// SSH carries length-prefixed viewer messages. No base64 encoding on the video path.
  enum SandboxChromeFrame {
    case message(SocketMessage)
    case closed(UInt16)

    private static let invalid = TransportError.Other(message: "Invalid sandbox viewer frame.")

    static func control(_ text: String) throws(TransportError) -> Data {
      let length = text.utf8.count
      guard length > 0, length <= 1024 * 1024 else { throw invalid }
      var bytes = Data(capacity: 4 + length)
      for shift in [24, 16, 8, 0] { bytes.append(UInt8(truncatingIfNeeded: length >> shift)) }
      bytes.append(contentsOf: text.utf8)
      return bytes
    }

    static func read(from output: FileHandle) throws -> Self {
      let header = try read(5, from: output)
      let length = header.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
      guard length > 0, length <= URLSessionWebSocketTransport.maximumMessageSize else {
        throw invalid
      }
      switch header.first {
      case 84:
        let bytes = try read(length, from: output)
        guard let text = String(data: bytes, encoding: .utf8) else { throw invalid }
        return .message(.text(text: text))
      case 66: return .message(.binary(bytes: try read(length, from: output)))
      case 67 where length == 2:
        let bytes = try read(length, from: output)
        return .closed(bytes.reduce(0) { ($0 << 8) | UInt16($1) })
      default: throw invalid
      }
    }

    private static func read(_ length: Int, from output: FileHandle) throws -> Data {
      guard var data = try output.read(upToCount: length), !data.isEmpty else { throw invalid }
      if data.count == length { return data }
      data.reserveCapacity(length)
      while data.count < length {
        guard let next = try output.read(upToCount: length - data.count), !next.isEmpty else {
          throw invalid
        }
        data.append(next)
      }
      return data
    }
  }
#endif
