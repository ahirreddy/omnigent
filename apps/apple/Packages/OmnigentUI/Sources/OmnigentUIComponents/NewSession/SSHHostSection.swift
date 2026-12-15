public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// SSH setup available to a desktop edition with an interactive local terminal.
public struct SSHHostConnector: Sendable {
  /// Runs the connection for the selected server and reports its confirmed host ID.
  public var connect:
    @MainActor @Sendable (String, URL, @escaping @MainActor (SSHHostResult) -> Void) throws ->
      SSHHostTerminal

  /// The verified host list and grant controls for this server.
  public var management: @MainActor @Sendable (URL) -> NativeView

  /// Creates the platform connector.
  public init(
    management: @escaping @MainActor @Sendable (URL) -> NativeView,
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
  public var content: NativeView
  /// Ends the SSH connection and any pending sign-in.
  public var cancel: @MainActor () -> Void
  /// Creates a terminal for one connection.
  public init(content: NativeView, cancel: @escaping @MainActor () -> Void) {
    self.content = content
    self.cancel = cancel
  }
}

extension NativeViewContext {
  /// The desktop edition’s generic SSH connector.
  public var sshHostConnector: SSHHostConnector? {
    get { self[SshHostConnectorOption.self] }
    set { self[SshHostConnectorOption.self] = newValue }
  }

  private enum SshHostConnectorOption: NativeContextKey {
    static let defaultValue: SSHHostConnector? = nil
  }
}

struct SSHHostSection {
  let server: URL
  let connector: SSHHostConnector
  let connected: ((String) -> Void)?

  func makeView(in context: NativeViewContext) -> NativeView {
    HostConnection(self, in: context)
  }
}

private final class HostConnection: NativeSlot {
  private let configuration: SSHHostSection
  private let context: NativeViewContext
  private let destination = NativeValue.local("")
  private let terminalSlot = NativeSlot(frame: .zero)
  private let status = NativeSlot(frame: .zero)
  private var terminal: SSHHostTerminal?
  private var operation: UUID?
  private let finished = NativeValue.local(false)

  init(_ configuration: SSHHostSection, in context: NativeViewContext) {
    self.configuration = configuration
    self.context = context
    super.init(frame: .zero)
    let form = context.formSection("Connect over SSH", views: [terminalSlot, status])
    content = form
    showInput()
    attachmentDidChange = { [weak self] attached in
      if !attached { self?.cancel() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func showInput() {
    let input = ContentField("SSH alias or user@host", text: destination, in: context)
    let button = ContentAction("Connect over SSH…", in: context) { [weak self] in
      self?.requestConnection()
    }
    input.onSubmit = button.invoke
    let action = ObservedContent(
      reading: { [destination] in
        !destination.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      },
      render: { [context] enabled in
        button.isEnabled = enabled && context.isEnabled
        return button
      })
    terminalSlot.content = NativeStack(
      .vertical, spacing: Theme.Spacing.small, views: [input, action])
  }

  private func requestConnection() {
    let host = destination.value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !host.isEmpty, context.isEnabled, operation == nil else { return }
    let message =
      "Omnigent will sign in to \(configuration.server.absoluteString) on this machine and start a background host. "
      + "SSH will prompt for a new host key or credentials in the terminal."
    context.confirm(
      "Connect \(host) to this server?", message: message, accept: "Connect",
      action: { [weak self] in
        self?.start(host)
      })
  }

  private func start(_ host: String) {
    let id = UUID()
    operation = id
    status.content = nil
    do {
      let connector = configuration.connector
      let connection = try connector.connect(host, configuration.server) { [weak self] result in
        guard let self, operation == id else { return }
        finished.value = true
        switch result {
        case .connected(let name):
          if let name {
            status.content = context.formDetail("Host connected.")
            configuration.connected?(name)
          } else {
            status.content = context.formDetail(
              "Host started. Select it from the server’s Host menu once it appears.")
          }
        case .failure(let detail): status.content = context.formDetail(detail)
        }
      }
      guard operation == id else {
        connection.cancel()
        return
      }
      terminal = connection
      let stop = ObservedContent(
        reading: { [finished] in finished.value },
        render: { [weak self, context] ended in
          ContentAction(
            ended ? "Close Terminal" : "Cancel Connection", in: context,
            action: { [weak self] in
              self?.cancel()
              self?.showInput()
            })
        })
      terminalSlot.content = NativeStack(
        .vertical, spacing: Theme.Spacing.medium,
        views: [
          SizedContent(connection.content, height: 280), stop,
        ])
    } catch {
      status.content = context.formDetail(error.localizedDescription)
      operation = nil
    }
  }

  private func cancel() {
    operation = nil
    terminal?.cancel()
    terminal = nil
    finished.value = false
  }
}
