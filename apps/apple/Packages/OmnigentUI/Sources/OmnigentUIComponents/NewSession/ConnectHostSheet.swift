public import Foundation
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Connects a host to this server and manages locally provisioned machines.
public struct ConnectHostSheet {
  fileprivate let serverURL: String
  fileprivate let useThisMachine: (@MainActor () async -> String?)?
  fileprivate let sshConnected: ((String) -> Void)?
  fileprivate let close: @MainActor () -> Void

  /// Creates a sheet for this server. Supplying a local action enables “Use This Mac”.
  public init(
    serverURL: String, useThisMachine: (@MainActor () async -> String?)? = nil,
    sshConnected: ((String) -> Void)? = nil, close: @escaping @MainActor () -> Void
  ) {
    self.serverURL = serverURL
    self.useThisMachine = useThisMachine
    self.sshConnected = sshConnected
    self.close = close
  }

  /// Builds the connection form and its host management controls.
  public func makeView(in context: NativeViewContext) -> NativeView {
    HostManager(self, in: context)
  }

  static func shellQuoted(_ value: String) -> String {
    let safe = value.allSatisfy { $0.isLetter || $0.isNumber || "-_./:@%+=,".contains($0) }
    return safe ? value : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}

private final class HostManager: NativeSlot {
  private let model: ConnectHostSheet
  private let context: NativeViewContext
  private let sheetID = UUID()
  private let ownership = NativeObservation()
  private let status = NativeSlot(frame: .zero)
  private let connecting = NativeValue.local(false)
  private var selected: RemoteHostTerminal?
  private var provider: RemoteHostProvider?
  private var source: RemoteHostProviderSource? { context.remoteHostProviderSource }

  init(_ model: ConnectHostSheet, in context: NativeViewContext) {
    self.model = model
    self.context = context
    super.init(frame: .zero)
    identify("connect-host-sheet")
    presentForm()
    attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if !attached { releaseTerminal() }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  private func appendLocalConnection(to stack: NativeStack) {
    if let useThisMachine = model.useThisMachine {
      let connect = ContentAction("Use This Mac", in: context) { [weak self] in
        guard let self, !connecting.value else { return }
        connecting.value = true
        Task { [weak self] in
          let result = await useThisMachine()
          guard let self else { return }
          connecting.value = false
          status.content = result.map { context.formDetail($0) }
        }
      }.named("connect-host-this-machine")
      let row = ObservedContent(
        reading: { [connecting] in connecting.value },
        render: { working in
          connect.isEnabled = !working
          if working {
            return NativeStack(
              .horizontal, views: [connect, LoadingCaptionView(title: "Connecting…")])
          }
          return connect
        })
      stack.append(
        context.formSection(views: [
          row, context.formDetail("Runs the Omnigent host on this Mac for this server."),
        ]))
    }
  }

  private func presentForm() {
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.large))
    do {
      provider = try source?.load()
      if let provider {
        let section = RemoteHostSection(
          provider: provider, records: records,
          run: { [weak self] operation, name in
            self?.run(operation, name: name)
          })
        stack.append(section.makeView(in: context))
      }
    } catch {
      provider = nil
      stack.append(
        context.formDetail("Couldn’t load your host launcher. \(error.localizedDescription)"))
    }
    if let ssh = context.sshHostConnector, let server = URL(string: model.serverURL) {
      stack.append(
        SSHHostSection(server: server, connector: ssh, connected: model.sshConnected).makeView(
          in: context))
      stack.append(ssh.management(server))
    }
    if let history = source?.history {
      stack.append(
        ObservedContent { [weak self, context] in
          let list = NativeStack(.vertical, spacing: Theme.Spacing.small)
          if let error = history.storageError { list.append(context.formDetail(error)) }
          if let self, !records.isEmpty { list.append(historySection()) }
          return list
        })
    }
    let command = "omni host --server \(ConnectHostSheet.shellQuoted(model.serverURL))"
    let manual = context.formSection(views: [
      contentLabel("Run this on the machine the agents should work on:", font: context.font(.body)),
      CopyCommandButton(command: command).makeView(in: context),
      context.formDetail("The host appears in the Host menu once it connects."),
    ])
    stack.append(manual)
    appendLocalConnection(to: stack)
    stack.append(status)
    let title = source == nil ? "Connect a Host" : "Host Manager"
    content = page(title, body: NativeScrollPane(content: stack))
  }

  private func page(_ title: String, body: NativeView, terminal: Bool = false) -> NativeView {
    let stack = NativeStack(.vertical)
    let header = NativeStack(
      .horizontal, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.medium),
      alignment: .center)
    if terminal {
      header.append(
        ContentAction("Back", symbol: "chevron.backward", in: context) { [weak self] in
          self?.leaveTerminal()
        })
    }
    header.append(context.formHeading(title), share: 1)
    header.append(ContentAction("Done", in: context, action: model.close))
    stack.append(header)
    stack.append(contentDivider())
    stack.append(body, share: 1)
    return stack
  }

  private var records: [RemoteHostRecord] {
    guard let server = URL(string: model.serverURL) else { return [] }
    return source?.history.records(for: server) ?? []
  }

  private func historySection() -> NativeView {
    let section = context.formSection("Activity on this server")
    let items = records
    #if os(macOS)
      if items.count > 8 {
        section.append(
          MacInventoryColumn(count: items.count, estimatedHeight: 84) { [weak self] index in
            self?.activityRow(items[index]) ?? NativeSlot(frame: .zero)
          })
        return section
      }
    #endif
    for item in items { section.append(activityRow(item)) }
    return section
  }

  private func activityRow(_ record: RemoteHostRecord) -> NativeView {
    let terminal = source?.history.terminals[record.id]
    let summary = [
      record.operation.label, record.operation.detail, record.status(active: terminal != nil),
    ]
    .compactMap { $0 }.joined(separator: " · ")
    let date = record.date.formatted(date: .abbreviated, time: .shortened)
    #if os(macOS)
      return MacHostActivityRow(
        name: record.displayName, summary: summary, date: date,
        open: terminal.map { live in { [weak self] in self?.show(live) } }
      ).makeView(in: context)
    #else
      let row = NativeStack(
        .vertical, spacing: Theme.Spacing.extraSmall,
        views: [
          context.formHeading(record.displayName), context.formDetail(summary),
          context.formDetail(date),
        ])
      guard let terminal else { return row }
      return ContentPair(
        row, ContentAction("Open Terminal", in: context) { [weak self] in self?.show(terminal) })
    #endif
  }

  private func run(_ operation: RemoteHostOperation, name: String) {
    guard let source, let provider, let server = URL(string: model.serverURL) else { return }
    do {
      let terminal = try source.history.start(
        operation, name: name, server: server, provider: provider)
      status.content = nil
      show(terminal)
    } catch { status.content = context.formDetail(error.localizedDescription) }
  }

  private func show(_ terminal: RemoteHostTerminal) {
    guard let record = records.first(where: { $0.id == terminal.id }) else { return }
    releaseTerminal()
    terminal.presentedBy = sheetID
    terminal.content.removeFromSuperview()
    selected = terminal
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
    stack.append(
      ObservedContent { [weak self, context] in
        guard let self, let current = records.first(where: { $0.id == record.id }) else {
          return nil
        }
        let active = source?.history.terminals[current.id] != nil
        let state = context.formDetail(current.status(active: active))
        guard active else { return state }
        return ContentPair(
          state,
          ContentAction("End Terminal", in: context) { [weak self] in
            self?.source?.history.end(current.id)
            self?.leaveTerminal()
          })
      })
    stack.append(terminal.content, share: 1)
    content = page(record.displayName, body: stack, terminal: true)
    ownership.bind {
      terminal.presentedBy
    } update: { [weak self] owner in
      guard let self, owner != sheetID else { return }
      leaveTerminal()
    }
  }

  private func releaseTerminal() {
    ownership.cancel()
    if selected?.presentedBy == sheetID {
      selected?.presentedBy = nil
      selected?.content.removeFromSuperview()
    }
    selected = nil
  }

  private func leaveTerminal() {
    releaseTerminal()
    presentForm()
  }
}

/// The CLI's available instances, capabilities and interactive runner.
public struct RemoteHostProvider: Sendable {
  let name: String
  let instanceTypes: [String]
  let knownInstances: [String: String]
  let supportsNames: Bool
  let canRestart: Bool
  let extensionModes: [String]
  let live: RemoteHostInventory?
  let run:
    @MainActor @Sendable (
      RemoteHostOperation, String, URL, @escaping @MainActor (RemoteHostEvent) -> Void
    ) throws -> NativeView

  /// Creates a provider with its instance names mapped to the last known hostname.
  public init(
    name: String, instanceTypes: [String], knownInstances: [String: String] = [:],
    supportsNames: Bool = false, canRestart: Bool = false, extensionModes: [String] = [],
    live: RemoteHostInventory? = nil,
    run:
      @escaping @MainActor @Sendable (
        RemoteHostOperation, String, URL, @escaping @MainActor (RemoteHostEvent) -> Void
      ) throws -> NativeView
  ) {
    self.name = name
    self.instanceTypes = instanceTypes
    self.knownInstances = knownInstances
    self.supportsNames = supportsNames
    self.canRestart = canRestart
    self.extensionModes = extensionModes
    self.live = live
    self.run = run
  }
}

/// Access to the installed provider and the history shared across sheets.
public struct RemoteHostProviderSource: Sendable {
  let load: @MainActor @Sendable () throws -> RemoteHostProvider?
  let history: RemoteHostLaunchHistory

  /// Supplies the provider lookup to run when the manager opens.
  public init(
    history: RemoteHostLaunchHistory = .shared,
    load: @escaping @MainActor @Sendable () throws -> RemoteHostProvider?
  ) {
    self.history = history
    self.load = load
  }
}

extension NativeViewContext {
  /// Local host management in an edition that supports it.
  public var remoteHostProviderSource: RemoteHostProviderSource? {
    get { self[RemoteHostProviderSourceOption.self] }
    set { self[RemoteHostProviderSourceOption.self] = newValue }
  }

  private enum RemoteHostProviderSourceOption: NativeContextKey {
    static let defaultValue: RemoteHostProviderSource? = nil
  }
}

struct RemoteHostSection {
  let provider: RemoteHostProvider
  let records: [RemoteHostRecord]
  let run: (RemoteHostOperation, String) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let instanceType = NativeValue.local(provider.instanceTypes.first ?? "")
    let name = NativeValue.local(
      provider.supportsNames ? "omni-" + UUID().uuidString.prefix(8).lowercased() : "")
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.large)
    let list = RemoteHostList(
      provider: provider, defaultType: instanceType,
      records: records.filter { $0.provider == provider.name }, run: run
    ).makeView(in: context)
    if provider.live != nil { stack.append(list) }
    let create = context.formSection("Create or start · \(provider.name)")
    if provider.supportsNames {
      create.append(ContentField("Instance name", text: name, in: context))
    }
    if !provider.instanceTypes.isEmpty {
      create.append(
        context.formChoice(
          "Instance type", selection: instanceType,
          options: provider.instanceTypes.map { ($0, $0) }))
    }
    create.append(
      ContentAction("Launch Host", in: context) { run(.launch(instanceType.value), name.value) })
    stack.append(create)
    if provider.live == nil { stack.append(list) }
    if let preferences = provider.live?.preferences {
      stack.append(
        context.formSection(views: [RemoteHostPreferences(preferences).makeView(in: context)]))
    }
    return stack
  }
}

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
