public import Foundation
public import SwiftUI

/// SSH setup available to a desktop edition with an interactive local terminal.
public struct SSHHostConnector: Sendable {
  /// Runs the connection for the selected server and reports its confirmed host ID.
  public var connect:
    @MainActor @Sendable (String, URL, @escaping @MainActor (SSHHostResult) -> Void) throws ->
      SSHHostTerminal

  /// The verified host list and grant controls for this server.
  public var management: @MainActor @Sendable (URL) -> AnyView

  /// Creates the platform connector.
  public init(
    management: @escaping @MainActor @Sendable (URL) -> AnyView,
    connect:
      @escaping @MainActor @Sendable (String, URL, @escaping @MainActor (SSHHostResult) -> Void)
      throws -> SSHHostTerminal
  ) {
    self.management = management
    self.connect = connect
  }
}

/// Result of a connection completed in the host manager.
public enum SSHHostResult: Sendable {
  /// The machine registered; the server-specific identity is present when verified.
  case connected(String?)
  /// Why a connection failed.
  case failure(String)
}

/// An inline terminal with explicit cancellation when the sheet closes.
public struct SSHHostTerminal {
  /// The terminal surface.
  public var content: AnyView
  /// Ends the SSH connection and any pending sign-in.
  public var cancel: @MainActor () -> Void
  /// Creates a terminal for one connection.
  public init(content: AnyView, cancel: @escaping @MainActor () -> Void) {
    self.content = content
    self.cancel = cancel
  }
}

extension EnvironmentValues {
  /// The desktop edition’s generic SSH connector.
  @Entry public var sshHostConnector: SSHHostConnector?
}

struct SSHHostSection: View {
  let server: URL
  let connector: SSHHostConnector
  let connected: ((String) -> Void)?
  @State private var destination = ""
  @State private var confirm = false
  @State private var message: String?
  @State private var terminal: SSHHostTerminal?
  @State private var operation: UUID?
  @State private var finished = false

  var body: some View {
    Section("Connect over SSH") {
      if let terminal {
        terminal.content.frame(minHeight: 280)
        Button(finished ? "Close Terminal" : "Cancel Connection") { cancel() }
      } else {
        TextField("SSH alias or user@host", text: $destination)
          .onSubmit { if !destination.isEmpty { confirm = true } }
        Button("Connect over SSH…") { confirm = true }.disabled(
          destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if let message { Text(message).foregroundStyle(.secondary) }
    }
    .confirmationDialog("Connect \(destination) to this server?", isPresented: $confirm) {
      Button("Connect") { start() }
    } message: {
      Text(
        "Omnigent will sign in to \(server.absoluteString) on this machine and start a background host. SSH will prompt for a new host key or credentials in the terminal."
      )
    }
    .onDisappear { cancel() }
  }

  private func start() {
    cancel()
    let id = UUID()
    operation = id
    message = nil
    do {
      terminal = try connector.connect(destination, server) { result in
        guard operation == id else { return }
        finished = true
        switch result {
        case .connected(let host):
          if let host {
            message = "Host connected."
            connected?(host)
          } else {
            message = "Host started. Select it from the server’s Host menu once it appears."
          }
        case .failure(let detail): message = detail
        }
      }
    } catch {
      message = error.localizedDescription
      operation = nil
    }
  }

  private func cancel() {
    operation = nil
    terminal?.cancel()
    terminal = nil
    finished = false
  }
}
