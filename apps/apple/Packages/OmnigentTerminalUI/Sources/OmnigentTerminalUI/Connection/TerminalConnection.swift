/// A terminal grid size in character cells.
public struct TerminalGridSize: Hashable, Sendable, CustomStringConvertible {
  /// Columns.
  public let columns: Int
  /// Rows.
  public let rows: Int
  /// A grid size. Both dimensions must be at least 1.
  public init?(columns: Int, rows: Int) {
    guard columns > 0, rows > 0 else { return nil }
    (self.columns, self.rows) = (columns, rows)
  }
  /// A readable description.
  public var description: String { "\(columns)x\(rows)" }
}

/// Why an attach closed without an error. Mirrors the core's `ClosedReason`.
public enum TerminalCloseReason: Hashable, Sendable { case terminalEnded(reason: String), detached(reason: String), serverClosed(code: Int, reason: String), stopped }

/// A failure that stops the attach until it is started again.
public struct TerminalFailure: Hashable, Sendable, Error, CustomStringConvertible {
  /// What went wrong, for the user.
  public let message: String
  /// The user must sign in again.
  public let requiresSignIn: Bool
  /// A failure.
  public init(message: String, requiresSignIn: Bool = false) {
    (self.message, self.requiresSignIn) = (message, requiresSignIn)
  }
  /// A readable description.
  public var description: String { message }
}

/// The attach state the terminal view shows. Mirrors the core's `AttachState`.
public enum TerminalConnectionState: Hashable, Sendable {
  case idle, connecting, attached(readOnly: Bool), reconnecting(failures: Int, retryInMilliseconds: Int, reason: String), closed(TerminalCloseReason), failed(TerminalFailure)
  /// Whether keystrokes reach the terminal in this state.
  public var acceptsInput: Bool { if case .attached(let readOnly) = self { !readOnly } else { false } }
}

/// One item for the renderer, in order.
public enum TerminalOutput: Hashable, Sendable {
  case bytes([UInt8]), resetScreen, clipboardWrite(String)
  static let deliveryLimit = 512 * 1024
  @MainActor static func deliver(_ output: AsyncStream<Self>, pause: () async -> Void, render: (Self) -> Void) async {
    var remaining = deliveryLimit
    for await item in output {
      guard !Task.isCancelled else { return }
      guard case .bytes(let bytes) = item else {
        render(item)
        continue
      }
      var unread = bytes[...]
      repeat {
        let count = min(deliveryLimit, unread.count)
        if count > remaining {
          await pause()
          guard !Task.isCancelled else { return }
          remaining = deliveryLimit
        }
        render(count == bytes.count ? item : .bytes(Array(unread.prefix(count))))
        remaining -= count
        unread = unread.dropFirst(count)
      } while !unread.isEmpty
    }
  }
}

/// The I/O surface of one attached terminal: either a session shell or the session's harness TUI.
@MainActor public protocol TerminalConnection: AnyObject {
  var output: AsyncStream<TerminalOutput> { get }
  var states: AsyncStream<TerminalConnectionState> { get }
  var state: TerminalConnectionState { get }
  func send(_ bytes: [UInt8])
  func resize(_ size: TerminalGridSize)
  func start()
  func stop()
  func foreground()
}
