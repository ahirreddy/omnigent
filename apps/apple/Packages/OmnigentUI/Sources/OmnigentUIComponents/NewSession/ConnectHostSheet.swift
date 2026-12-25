public import Foundation
import OmnigentCoreFFI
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
  /// Creates a sheet for this server, optionally enabling local host startup.
  public init(
    serverURL: String, useThisMachine: (@MainActor () async -> String?)? = nil,
    sshConnected: ((String) -> Void)? = nil, close: @escaping @MainActor () -> Void
  ) {
    (self.serverURL, self.useThisMachine, self.sshConnected, self.close) = (
      serverURL, useThisMachine, sshConnected, close
    )
  }
  /// Builds the connection form and host management controls.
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
  private let ctx: NativeViewContext
  private let (sheetID, ownership, status) = (UUID(), NativeObservation(), NativeSlot())
  private let connecting = NativeValue.local(false)
  private var (selected, provider): (RemoteHostTerminal?, RemoteHostProvider?) = (nil, nil)
  private var source: RemoteHostProviderSource? { ctx.remoteHostProviderSource }
  init(_ model: ConnectHostSheet, in ctx: NativeViewContext) {
    (self.model, self.ctx) = (model, ctx)
    super.init(frame: .zero)
    identify("connect-host-sheet")
    presentForm()
    attachmentDidChange = { [weak self] attached in if !attached { self?.releaseTerminal() } }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  private func appendLocalConnection(to stack: NativeStack) {
    guard let useThisMachine = model.useThisMachine else { return }
    let connect = ContentAction("Use This Mac", in: ctx) { [weak self] in
      guard let self, !connecting.value else { return }
      connecting.value = true
      Task { [weak self] in
        let result = await useThisMachine()
        guard let self else { return }
        connecting.value = false
        status.content = result.map { ctx.formDetail($0) }
      }
    }.named("connect-host-this-machine")
    let row = ObservedContent(
      { [connecting] in connecting.value },
      { working in
        connect.isEnabled = !working
        return working ? hRow(0, [connect, LoadingCaptionView(title: "Connecting…")]) : connect
      })
    stack.append(
      ctx.formSection(views: [
        row, ctx.formDetail("Runs the Omnigent host on this Mac for this server."),
      ]))
  }
  private func presentForm() {
    let stack = vCol(Theme.Spacing.large, insets: .init(Theme.Spacing.large), [])
    do {
      provider = try source?.load()
      if let provider {
        stack.append(
          remoteHostSection(
            provider: provider, records: records, run: { [weak self] in self?.run($0, name: $1) },
            in: ctx))
      }
    } catch {
      provider = nil
      stack.append(
        ctx.formDetail("Couldn’t load your host launcher. \(error.localizedDescription)"))
    }
    if let ssh = ctx.sshHostConnector, let server = URL(string: model.serverURL) {
      stack.append(
        HostConnection(server: server, connector: ssh, connected: model.sshConnected, in: ctx))
      stack.append(ssh.management(server))
    }
    if let history = source?.history {
      stack.append(
        ObservedContent { [weak self, ctx] in
          let list = vCol(Theme.Spacing.small, [])
          if let error = history.storageError { list.append(ctx.formDetail(error)) }
          if let self, !records.isEmpty { list.append(historySection()) }
          return list
        })
    }
    let command = "omni host --server \(ConnectHostSheet.shellQuoted(model.serverURL))"
    stack.append(
      ctx.formSection(views: [
        contentLabel("Run this on the machine the agents should work on:", font: ctx.font(.body)),
        CopyCommandButton(command: command).makeView(in: ctx),
        ctx.formDetail("The host appears in the Host menu once it connects."),
      ]))
    appendLocalConnection(to: stack)
    stack.append(status)
    content = page(
      source == nil ? "Connect a Host" : "Host Manager", body: NativeScrollPane(content: stack))
  }
  private func page(_ title: String, body: NativeView, terminal: Bool = false) -> NativeView {
    let header = hRow(
      Theme.Spacing.medium, insets: .init(Theme.Spacing.medium), alignment: .center, [])
    if terminal {
      header.append(
        ContentAction("Back", symbol: "chevron.backward", in: ctx) { [weak self] in
          self?.leaveTerminal()
        })
    }
    header.append(ctx.formHeading(title), share: 1)
    header.append(ContentAction("Done", in: ctx, action: model.close))
    let stack = vCol(0, [header, contentDivider()])
    stack.append(body, share: 1)
    return stack
  }
  private var records: [RemoteHostRecord] {
    URL(string: model.serverURL).flatMap { source?.history.records(for: $0) } ?? []
  }
  private func historySection() -> NativeView {
    let (section, items) = (ctx.formSection("Activity on this server"), records)
    if items.count > 8 {
      section.append(
        VirtualizedInventoryList(count: items.count, estimatedHeight: 84) { [weak self] in
          self?.activityRow(items[$0]) ?? NativeSlot()
        })
    } else {
      for item in items { section.append(activityRow(item)) }
    }
    return section
  }
  private func activityRow(_ record: RemoteHostRecord) -> NativeView {
    let terminal = source?.history.terminals[record.id]
    let summary = [
      record.operation.label, record.operation.detail, record.status(active: terminal != nil),
    ].compactMap(\.self).joined(separator: " · ")
    let row = vCol(
      Theme.Spacing.extraSmall,
      [
        ctx.formHeading(record.displayName), ctx.formDetail(summary),
        ctx.formDetail(record.date.formatted(date: .abbreviated, time: .shortened)),
      ])
    guard let terminal else { return row }
    return ContentPair(
      row,
      NativeButton(String(localized: "Open Terminal", locale: ctx.locale), role: .standard) {
        [weak self] in self?.show(terminal)
      })
  }
  private func run(_ operation: RemoteHostOperation, name: String) {
    guard let source, let provider, let server = URL(string: model.serverURL) else { return }
    do {
      let terminal = try source.history.start(
        operation, name: name, server: server, provider: provider)
      status.content = nil
      show(terminal)
    } catch { status.content = ctx.formDetail(error.localizedDescription) }
  }
  private func show(_ terminal: RemoteHostTerminal) {
    guard let record = records.first(where: { $0.id == terminal.id }) else { return }
    releaseTerminal()
    terminal.presentedBy = sheetID
    terminal.content.removeFromSuperview()
    selected = terminal
    let stack = vCol(Theme.Spacing.small, insets: .init(Theme.Spacing.medium), [])
    stack.append(
      ObservedContent { [weak self, ctx] in
        guard let self, let current = records.first(where: { $0.id == record.id }) else {
          return nil
        }
        let active = source?.history.terminals[current.id] != nil
        let state = ctx.formDetail(current.status(active: active))
        guard active else { return state }
        return ContentPair(
          state,
          ContentAction("End Terminal", in: ctx) { [weak self] in
            self?.source?.history.end(current.id)
            self?.leaveTerminal()
          })
      })
    stack.append(terminal.content, share: 1)
    content = page(record.displayName, body: stack, terminal: true)
    ownership.bind(
      { terminal.presentedBy },
      update: { [weak self] owner in
        guard let self, owner != sheetID else { return }
        leaveTerminal()
      })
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
/// Locally installed host provider's instances, capabilities, and interactive runner.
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
  /// Creates a provider with instance types, known hosts, and runner callback.
  public init(
    name: String, instanceTypes: [String], knownInstances: [String: String] = [:],
    supportsNames: Bool = false, canRestart: Bool = false, extensionModes: [String] = [],
    live: RemoteHostInventory? = nil,
    run:
      @escaping @MainActor @Sendable (
        RemoteHostOperation, String, URL, @escaping @MainActor (RemoteHostEvent) -> Void
      ) throws -> NativeView
  ) {
    (self.name, self.instanceTypes, self.knownInstances, self.supportsNames) = (
      name, instanceTypes, knownInstances, supportsNames
    )
    (self.canRestart, self.extensionModes, self.live, self.run) = (
      canRestart, extensionModes, live, run
    )
  }
}
/// Access to the installed provider and launch history shared across sheets.
public struct RemoteHostProviderSource: Sendable {
  let load: @MainActor @Sendable () throws -> RemoteHostProvider?
  let history: RemoteHostLaunchHistory
  /// Supplies the provider lookup to run when the manager opens.
  public init(
    history: RemoteHostLaunchHistory = .shared,
    load: @escaping @MainActor @Sendable () throws -> RemoteHostProvider?
  ) { (self.history, self.load) = (history, load) }
}
extension NativeViewContext {
  /// Local host management source when supported by the current edition.
  public var remoteHostProviderSource: RemoteHostProviderSource? {
    get { self[RemoteHostProviderSourceOption.self] }
    set { self[RemoteHostProviderSourceOption.self] = newValue }
  }
  private enum RemoteHostProviderSourceOption: NativeContextKey {
    static let defaultValue: RemoteHostProviderSource? = nil
  }
  /// Desktop edition's generic SSH connector.
  public var sshHostConnector: SSHHostConnector? {
    get { self[SshHostConnectorOption.self] }
    set { self[SshHostConnectorOption.self] = newValue }
  }
  private enum SshHostConnectorOption: NativeContextKey {
    static let defaultValue: SSHHostConnector? = nil
  }
}
private func remoteHostSection(
  provider: RemoteHostProvider, records: [RemoteHostRecord],
  run: @escaping (RemoteHostOperation, String) -> Void, in ctx: NativeViewContext
) -> NativeView {
  let instanceType = NativeValue.local(provider.instanceTypes.first ?? "")
  let name = NativeValue.local(
    provider.supportsNames ? "omni-" + UUID().uuidString.prefix(8).lowercased() : "")
  let stack = vCol(Theme.Spacing.large, [])
  let list = RemoteHostList(
    provider: provider, defaultType: instanceType,
    records: records.filter { $0.provider == provider.name }, run: run
  ).makeView(in: ctx)
  if provider.live != nil { stack.append(list) }
  let create = ctx.formSection("Create or start · \(provider.name)")
  if provider.supportsNames { create.append(ContentField("Instance name", text: name, in: ctx)) }
  if !provider.instanceTypes.isEmpty {
    create.append(
      ctx.formChoice(
        "Instance type", selection: instanceType, options: provider.instanceTypes.map { ($0, $0) }))
  }
  create.append(
    ContentAction("Launch Host", in: ctx) { run(.launch(instanceType.value), name.value) })
  stack.append(create)
  if provider.live == nil { stack.append(list) }
  if let preferences = provider.live?.preferences {
    stack.append(ctx.formSection(views: [remoteHostPreferencesView(preferences, in: ctx)]))
  }
  return stack
}
/// SSH host setup connector with an interactive local terminal.
public struct SSHHostConnector: Sendable {
  /// Runs the connection for the selected server and reports its confirmed host ID.
  public var connect:
    @MainActor @Sendable (String, URL, @escaping @MainActor (SSHHostResult) -> Void) throws ->
      SSHHostTerminal
  /// Verified host list and grant controls for this server.
  public var management: @MainActor @Sendable (URL) -> NativeView
  /// Creates the platform SSH connector.
  public init(
    management: @escaping @MainActor @Sendable (URL) -> NativeView,
    connect:
      @escaping @MainActor @Sendable (String, URL, @escaping @MainActor (SSHHostResult) -> Void)
      throws -> SSHHostTerminal
  ) { (self.management, self.connect) = (management, connect) }
}
/// Result of an SSH host connection completed in the host manager.
public enum SSHHostResult: Sendable {
  /// Machine registered with an optional verified server-specific identity.
  case connected(String?)
  /// Reason the connection failed.
  case failure(String)
}
/// Inline terminal with explicit cancellation when the sheet closes.
public struct SSHHostTerminal {
  /// Terminal surface view.
  public var content: NativeView
  /// Ends the SSH connection and any pending sign-in.
  public var cancel: @MainActor () -> Void
  /// Creates a terminal for one connection.
  public init(content: NativeView, cancel: @escaping @MainActor () -> Void) {
    (self.content, self.cancel) = (content, cancel)
  }
}
private final class HostConnection: NativeSlot {
  private let server: URL
  private let connector: SSHHostConnector
  private let connected: ((String) -> Void)?
  private let ctx: NativeViewContext
  private let (destination, terminalSlot, status) = (
    NativeValue.local(""), NativeSlot(), NativeSlot()
  )
  private var (terminal, operation): (SSHHostTerminal?, UUID?) = (nil, nil)
  private let finished = NativeValue.local(false)
  init(
    server: URL, connector: SSHHostConnector, connected: ((String) -> Void)?,
    in ctx: NativeViewContext
  ) {
    (self.server, self.connector, self.connected, self.ctx) = (server, connector, connected, ctx)
    super.init(frame: .zero)
    content = ctx.formSection("Connect over SSH", views: [terminalSlot, status])
    showInput()
    attachmentDidChange = { [weak self] attached in if !attached { self?.cancel() } }
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  private func showInput() {
    let input = ContentField("SSH alias or user@host", text: destination, in: ctx)
    let button = ContentAction("Connect over SSH…", in: ctx) { [weak self] in
      self?.requestConnection()
    }
    input.onSubmit = button.invoke
    let action = ObservedContent(
      { [destination] in !destination.value.trimmed.isEmpty },
      { [ctx] enabled in
        button.isEnabled = enabled && ctx.isEnabled
        return button
      })
    terminalSlot.content = vCol(Theme.Spacing.small, [input, action])
  }
  private func requestConnection() {
    let host = destination.value.trimmed
    guard !host.isEmpty, ctx.isEnabled, operation == nil else { return }
    let message =
      "Omnigent will sign in to \(server.absoluteString) on this machine and start a background host. "
      + "SSH will prompt for a new host key or credentials in the terminal."
    ctx.confirm("Connect \(host) to this server?", message: message, accept: "Connect") {
      [weak self] in self?.start(host)
    }
  }
  private func start(_ host: String) {
    let id = UUID()
    (operation, status.content) = (id, nil)
    do {
      let connection = try connector.connect(host, server) { [weak self] result in
        guard let self, operation == id else { return }
        finished.value = true
        switch result {
        case .connected(let name):
          status.content = ctx.formDetail(
            name == nil
              ? "Host started. Select it from the server’s Host menu once it appears."
              : "Host connected.")
          if let name { connected?(name) }
        case .failure(let detail): status.content = ctx.formDetail(detail)
        }
      }
      guard operation == id else {
        connection.cancel()
        return
      }
      terminal = connection
      let stop = ObservedContent(
        { [finished] in finished.value },
        { [weak self, ctx] ended in
          ContentAction(ended ? "Close Terminal" : "Cancel Connection", in: ctx) { [weak self] in
            self?.cancel()
            self?.showInput()
          }
        })
      terminalSlot.content = vCol(
        Theme.Spacing.medium, [SizedContent(connection.content, height: 280), stop])
    } catch { (status.content, operation) = (ctx.formDetail(error.localizedDescription), nil) }
  }
  private func cancel() {
    operation = nil
    terminal?.cancel()
    (terminal, finished.value) = (nil, false)
  }
}
private struct RemoteHostList {
  let provider: RemoteHostProvider
  let defaultType: NativeValue<String>
  let records: [RemoteHostRecord]
  let run: (RemoteHostOperation, String) -> Void
  private let readings: RemoteHostReadings
  private let search = NativeValue.local("")
  private let archived = NativeValue.local(false)
  private var ctx = NativeViewContext()
  private var locale: Locale { ctx.locale }
  init(
    provider: RemoteHostProvider, defaultType: NativeValue<String>, records: [RemoteHostRecord],
    run: @escaping (RemoteHostOperation, String) -> Void
  ) {
    (self.provider, self.defaultType, self.records, self.run, readings) = (
      provider, defaultType, records, run, RemoteHostReadings(known: provider.knownInstances)
    )
  }
  func makeView(in ctx: NativeViewContext) -> NativeView {
    var scoped = self
    scoped.ctx = ctx
    return scoped.inventory()
  }
  private var historical: Set<String> {
    Set(records.filter { $0.hostname != nil || $0.exitCode == 0 }.map(\.name))
  }
  private func inventoryHeader(for form: NativeStack) -> NativeView {
    let header = hRow(Theme.Spacing.small, alignment: .center, [])
    header.append(ctx.formHeading(provider.live == nil ? "Known hosts" : "Hosts"), share: 1)
    if let live = provider.live {
      let watch = VisibleActivity()
      form.attachmentDidChange = { attached in
        watch.update(
          { _ in
            while !Task.isCancelled {
              await readings.refresh(live, historical: historical)
              do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
          }, attached: attached, in: ctx)
      }
      let button = ContentAction(
        "Refresh hosts", symbol: "arrow.clockwise", iconOnly: true, in: ctx
      ) { Task { await readings.refresh(live, historical: historical) } }.named(
        "remote-host-refresh")
      header.append(
        ObservedContent(
          { readings.refreshing },
          { working in
            button.isEnabled = !working && ctx.isEnabled
            return working
              ? hRow(
                Theme.Spacing.small, alignment: .center, [NativeSpinner(size: .small), button])
              : button
          }))
    }
    return header
  }
  private func inventory() -> NativeView {
    if historical.isEmpty, readings.discovered.isEmpty, provider.live == nil { return NativeSlot() }
    let form = ctx.formSection()
    form.setViews([
      inventoryHeader(for: form),
      ObservedContent {
        let messages = [
          readings.discoveryError, readings.aliases.configError.map { "Configured hosts: \($0)" },
          readings.aliases.sshError.map { "SSH aliases: \($0)" },
        ].compactMap(\.self)
        return messages.isEmpty ? nil : ctx.formDetail(messages.joined(separator: "\n"))
      },
      SearchField(
        String(localized: "Find hosts by name or hostname", locale: locale), text: search,
        identifier: "remote-host-search"
      ).makeView(in: ctx), ObservedContent({ results() }, { rows($0) }),
      ObservedContent(
        { readings.updated },
        { $0.map { ctx.formDetail("Checked \($0.formatted(date: .omitted, time: .standard))") } }),
    ])
    return form
  }
  private enum Entry: Equatable {
    case machine(String)
    case alias(RemoteHostAlias)
  }
  private struct Matches: Equatable {
    var active: [Entry] = []
    var archived: [Entry] = []
    var searching = false
  }
  private func results() -> Matches {
    let (term, aliases) = (search.value.trimmed, readings.aliases)
    var matches = Matches(searching: !term.isEmpty)
    for name in historical.union(readings.discovered.keys).sorted() {
      if !term.isEmpty {
        let parts = [displayName(name), hostname(for: name), aliases.byHost[name]?.id]
          .compactMap(\.self)
        guard parts.contains(where: { $0.localizedCaseInsensitiveContains(term) }) else { continue }
      }
      if term.isEmpty, aliases.byHost[name]?.state == .archived {
        matches.archived.append(.machine(name))
      } else {
        matches.active.append(.machine(name))
      }
    }
    for alias in aliases.matching(term) {
      if term.isEmpty, alias.state == .archived {
        matches.archived.append(.alias(alias))
      } else {
        matches.active.append(.alias(alias))
      }
    }
    return matches
  }
  private func rows(_ matches: Matches) -> NativeView {
    if matches.active.isEmpty, matches.archived.isEmpty {
      return ctx.formDetail(
        matches.searching ? "No matching hosts." : "No hosts found on this Mac.")
    }
    let stack = vCol(Theme.Spacing.large, [])
    if !matches.active.isEmpty { stack.append(hostRows(matches.active)) }
    if !matches.archived.isEmpty {
      stack.append(
        contentDisclosure("Archived hosts (\(matches.archived.count))", expanded: archived, in: ctx)
        { hostRows(matches.archived) })
    }
    return stack
  }
  private func hostRows(_ entries: [Entry]) -> NativeView {
    func row(_ index: Int) -> NativeView {
      switch entries[index] {
      case .machine(let name): hostRow(name)
      case .alias(let alias): remoteHostAliasView(alias, in: ctx)
      }
    }
    return entries.count > 8
      ? VirtualizedInventoryList(count: entries.count, estimatedHeight: 104, build: row)
      : vCol(Theme.Spacing.large, entries.indices.map(row))
  }
  private func hostActions(_ name: String) -> NativeView {
    let button = NativeMenuButton()
    button.show(String(localized: "Actions", locale: locale), symbol: "", iconOnly: false)
    button.configureAccessibility(
      label: String(localized: "Actions for \(displayName(name))", locale: locale))
    button.isEnabled = ctx.isEnabled
    button.items = { menuItems(for: name) }
    return button
  }
  private func hostRow(_ name: String) -> NativeView {
    let reading = readings.reading(for: name)
    let summary = RemoteHostSummaryView(
      reading: {
        RemoteHostSummary(
          title: displayName(name), live: provider.live != nil, hostname: hostname(for: name),
          reading: reading)
      }, in: ctx)
    let stack = vCol(Theme.Spacing.small, [ContentPair(summary, hostActions(name))])
    stack.append(
      ObservedContent(
        { readings.aliases.byHost[name] },
        { $0.map { remoteHostAliasView($0, showsName: false, in: ctx) } }))
    if let read = provider.live?.resources {
      stack.append(
        ObservedContent(
          { reading.report?.state.lowercased() == "running" },
          { $0 ? remoteHostResourcesView(name: name, read: read, in: ctx) : nil }))
    }
    if let load = provider.live?.portHistory {
      stack.append(
        remoteHostPortHistoryView(name: name, load: load, in: ctx) {
          run(.forward(local: $0, remote: $1, reverse: false), name)
        })
    }
    return stack
  }
  private func forward(_ name: String) {
    ctx.presentSheet("Forward Port", size: CGSize(width: 380, height: 320)) { sheet in
      remoteHostForwardFormView(name: displayName(name), in: sheet) {
        run(.forward(local: $0, remote: $1, reverse: $2), name)
      }
    }
  }
  private func confirm(operation: RemoteHostOperation, name: String, message: String) {
    ctx.confirm(
      "\(operation.label) \(displayName(name))?", message: message, accept: operation.label,
      destructive: true
    ) { run(operation, name) }
  }
  private func hostname(for name: String) -> String? {
    if let live = readings.reading(for: name).report?.hostname, !live.isEmpty { return live }
    if let cached = readings.discovered[name], !cached.isEmpty { return cached }
    return records.first { $0.name == name && $0.hostname?.isEmpty == false }?.hostname
  }
  private func menuItems(for name: String) -> [NativeMenuItem] {
    func action(
      _ label: String.LocalizationValue, destructive: Bool = false,
      _ perform: @escaping @MainActor () -> Void
    ) -> NativeMenuItem {
      NativeMenuItem(
        title: String(localized: label, locale: locale), isDestructive: destructive,
        perform: perform)
    }
    var entries: [NativeMenuItem] = []
    if provider.live != nil {
      entries += [
        action("Start") { run(.powerOn(instanceType(for: name)), name) },
        action("Connect Omni") { run(.connect, name) }, action("Forward Port…") { forward(name) },
      ]
    }
    entries.append(action("Start and connect") { run(.start(instanceType(for: name)), name) })
    if !provider.extensionModes.isEmpty {
      entries.append(
        NativeMenuItem(
          title: String(localized: "Extend", locale: locale),
          children: provider.extensionModes.map { mode in
            NativeMenuItem(title: mode.capitalized) { run(.extend(mode), name) }
          }))
    }
    if provider.canRestart {
      entries += [
        action("Stop…", destructive: true) {
          confirm(
            operation: .stop, name: name, message: "Running work on this host will be interrupted.")
        },
        action("Restart…", destructive: true) {
          let size = instanceType(for: name)
          confirm(
            operation: .restart(size), name: name,
            message:
              "Running work will be interrupted. Omni will reconnect after the host restarts as \(size)."
          )
        },
      ]
    }
    if let tools = provider.live?.tools, !tools.isEmpty {
      entries.append(
        NativeMenuItem(
          title: String(localized: "Tools", locale: locale), separatorBefore: true,
          children: tools.map { tool in
            NativeMenuItem(title: tool.title) {
              let operation = RemoteHostOperation.tool(id: tool.id, title: tool.title)
              if let message = tool.confirmation {
                confirm(operation: operation, name: name, message: message)
              } else {
                run(operation, name)
              }
            }
          }))
    }
    return entries
  }
  private func instanceType(for name: String) -> String {
    if let reported = readings.reading(for: name).report?.type,
      let size = provider.instanceTypes.first(where: {
        $0.caseInsensitiveCompare(reported) == .orderedSame
      })
    {
      return size
    }
    for record in records
    where record.name == name && (record.hostname != nil || record.exitCode == 0) {
      if let size = record.operation.instanceType, provider.instanceTypes.contains(size) {
        return size
      }
    }
    return defaultType.value
  }
  private func displayName(_ name: String) -> String { name.isEmpty ? "Default instance" : name }
}
private struct RemoteHostSummary: Equatable {
  let title: String
  let hostname: String?
  private let live: Bool
  private let report: RemoteHostInventory.Status?
  private let error: String?
  init(title: String, live: Bool, hostname: String?, reading: RemoteHostReading) {
    (self.title, self.live, self.hostname, report, error) = (
      title, live, hostname, reading.report, reading.failure
    )
  }
  var status: String? {
    live ? (error == nil ? report?.state.capitalized ?? "Checking…" : "Status unavailable") : nil
  }
  var hardware: String? {
    let parts = [report?.type, report?.region].compactMap(\.self).joined(separator: " · ")
    return parts.isEmpty ? nil : parts
  }
  var shutdown: String? { report?.shutdown.map { "Scheduled shutdown: \(Self.localTime($0))" } }
  var launched: String? { report?.launched.map { "Started \(Self.localTime($0))" } }
  var failure: String? {
    error.map { error in report.map { "Last known: \($0.state). \(error)" } ?? error }
  }
  private static let plainDate = ISO8601DateFormatter()
  private static let fractionalDate: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions.insert(.withFractionalSeconds)
    return formatter
  }()
  private static func localTime(_ raw: String) -> String {
    (plainDate.date(from: raw) ?? fractionalDate.date(from: raw))?
      .formatted(date: .abbreviated, time: .shortened) ?? raw
  }
}
private final class RemoteHostSummaryView: NativeSlot {
  private let observation = NativeObservation()
  private let stack = NativeStack(.vertical, spacing: 3)
  private let titleField: NativeSelectableText
  private let detailFields: [NativeSelectableText]
  init(reading: @escaping @MainActor () -> RemoteHostSummary, in context: NativeViewContext) {
    let caption = context.font(.caption1)
    titleField = NativeSelectableText("", font: context.font(.body, weight: .medium))
    detailFields = [true, true, false, false, true, true].map {
      NativeSelectableText("", font: caption, secondary: $0)
    }
    super.init(frame: .zero)
    stack.setViews([titleField] + detailFields)
    content = stack
    observation.bind(reading, update: { [weak self] in self?.apply($0) })
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  private func apply(_ summary: RemoteHostSummary) {
    titleField.text = summary.title
    for (field, value) in zip(
      detailFields,
      [
        summary.status, summary.hostname, summary.hardware, summary.shutdown, summary.launched,
        summary.failure,
      ])
    {
      field.isHidden = value == nil
      if let value, field.text != value { field.text = value }
    }
    stack.invalidateMeasurement()
    invalidateMeasurement()
  }
}
private final class VirtualizedInventoryList: NativeSlot {
  private let list: NativeListView<Int, Int>
  private let build: @MainActor (Int) -> NativeView
  private var built: [Int: NativeView] = [:]
  init(count: Int, estimatedHeight: CGFloat, build: @escaping @MainActor (Int) -> NativeView) {
    self.build = build
    list = NativeListView(
      style: .plain, scrolls: true, nestedScrolling: true,
      rowHeight: .automatic(estimated: estimatedHeight))
    super.init(frame: .zero)
    (list.maximumHeight, list.preserveScrollAnchor, list.selectionMode, list.highlightStyle) = (
      420, true, .none, .none
    )
    list.allowsInnerControlFocus = true
    list.rowHeight = .measured(estimated: estimatedHeight) { [weak self] index, width in
      guard let self else { return estimatedHeight }
      return ceil(self.rowView(for: index).contentSizeThatFits(width: width).height)
        + Theme.Spacing.large
    }
    list.makeRow = { _ in NativeSlot() }
    list.configureRow = { [weak self] view, index, _ in
      guard let self, let slot = view as? NativeSlot else { return }
      let row = self.rowView(for: index)
      if slot.content !== row { slot.content = row }
    }
    content = list
    list.apply(rows: Array(0..<count))
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  private func rowView(for index: Int) -> NativeView {
    if let existing = built[index] { return existing }
    let created = build(index)
    (created as? NativeLayoutView)?.sizeDidChange = { [weak self] in
      self?.list.invalidateRowHeights([index])
    }
    built[index] = created
    return created
  }
}
private func remoteHostAliasView(
  _ alias: RemoteHostAlias, showsName: Bool = true, in ctx: NativeViewContext
) -> NativeView {
  let label =
    switch alias.state {
    case .available: "SSH alias"
    case .archived: "Archived SSH alias · file older than 10 days"
    case .missing: "Configured · SSH file missing"
    case .unknown: "Configured · SSH file status unavailable"
    }
  let description = ctx.formDetail(label)
  let name: NativeView? =
    showsName ? contentLabel(alias.id, font: ctx.font(.body), selectable: true) : nil
  let (value, identifier) = (name ?? description, "remote-host-alias-\(alias.id)")
  value.identify(identifier)
  #if os(macOS)
    (value as? NSTextField)?.cell?.setAccessibilityIdentifier(identifier)
  #endif
  return vCol(3, [name, description].compactMap(\.self))
}
private func remoteHostPortHistoryView(
  name: String,
  load: @escaping @Sendable (String) async throws -> [RemoteHostInventory.PortMapping],
  in ctx: NativeViewContext, forward: @escaping (UInt16, UInt16) -> Void
) -> NativeView {
  contentDisclosure("Port History", expanded: .local(false), in: ctx) {
    ContentLoad(LoadingCaptionView(title: "Reading port history…")) { present in
      do {
        let values = try await load(name)
        guard !Task.isCancelled else { return }
        guard !values.isEmpty else {
          present(ctx.formDetail("No saved port mappings."))
          return
        }
        let (query, limit) = (NativeValue.local(""), NativeValue.local(8))
        let search = ContentField(
          "Filter by port",
          text: NativeValue({ query.value }, { (query.value, limit.value) = ($0, 8) }), in: ctx)
        let results = ObservedContent {
          let term = query.value
          let matches = values.filter {
            term.isEmpty || String($0.local).contains(term) || String($0.id).contains(term)
          }
          if matches.isEmpty { return ctx.formDetail("No matching ports.") }
          let stack = vCol(Theme.Spacing.extraSmall, [])
          for item in matches.prefix(limit.value) {
            stack.append(
              ContentPair(
                ctx.formDetail("Local \(item.local) → remote \(item.id)"),
                ContentAction("Forward", in: ctx) { forward(item.local, item.id) }))
          }
          if matches.count > limit.value {
            stack.append(ContentAction("Show more", in: ctx) { limit.value += 16 })
          }
          return stack
        }
        present(vCol(0, [search, results]))
      } catch { if !Task.isCancelled { present(ctx.formDetail(error.localizedDescription)) } }
    }
  }
}
private func remoteHostPreferencesView(
  _ preferences: RemoteHostInventory.Preferences, in ctx: NativeViewContext
) -> NativeView {
  let keys = preferences.fields.keys.sorted()
  let setting = NativeValue.local(keys.first ?? "")
  return contentDisclosure("Provider Preferences", expanded: .local(false), in: ctx) {
    let saving = NativeValue.local(false)
    let picker = ObservedContent(
      { saving.value },
      { disabled in
        ctx.setting(\.isEnabled, !disabled && ctx.isEnabled).formChoice(
          "Setting", selection: setting, options: keys.map { ($0, preferences.fields[$0] ?? $0) })
      })
    let detail = ObservedContent(
      { setting.value },
      { key in
        ContentLoad(LoadingCaptionView(title: "Reading setting…")) { present in
          do {
            let initial = try await preferences.access(key, nil)
            guard !Task.isCancelled else { return }
            let (saved, value, error) = (
              NativeValue.local(initial), NativeValue.local(initial), NativeSlot()
            )
            let field = ContentField("Value", text: value, in: ctx)
            let button = ContentAction("Save", in: ctx) { [weak field, weak error] in
              guard !saving.value else { return }
              let text = value.value
              saving.value = true
              field?.setEditable(false)
              Task { [weak field, weak error] in
                defer {
                  saving.value = false
                  field?.setEditable(ctx.isEnabled)
                }
                do {
                  let current = try await preferences.access(key, text)
                  (saved.value, value.value) = (current, current)
                  error?.content = nil
                } catch let issue { error?.content = ctx.formDetail(issue.localizedDescription) }
              }
            }
            let row = hRow(Theme.Spacing.small, alignment: .center, [])
            row.append(field, share: 1)
            row.append(
              ObservedContent(
                { !value.value.isEmpty && value.value != saved.value && !saving.value },
                { enabled in
                  button.isEnabled = enabled && ctx.isEnabled
                  return button
                }))
            present(vCol(0, [row, error]))
          } catch { if !Task.isCancelled { present(ctx.formDetail(error.localizedDescription)) } }
        }
      })
    return vCol(Theme.Spacing.small, [picker, detail])
  }
}
private func remoteHostResourcesView(
  name: String, read: @escaping @Sendable (String) async throws -> [RemoteHostInventory.Resource],
  in ctx: NativeViewContext
) -> NativeView {
  contentDisclosure("Resources", expanded: .local(false), in: ctx) {
    ContentLoad(LoadingCaptionView(title: "Reading resources…")) { present in
      while !Task.isCancelled {
        do {
          let resources = try await read(name)
          guard !Task.isCancelled else { return }
          let stack = vCol(Theme.Spacing.extraSmall, [])
          for resource in resources {
            stack.append(
              ContentPair(ctx.formDetail(resource.id), ctx.formDetail(resource.display)))
            if resource.total > 0 {
              let fraction = min(max(resource.used / resource.total, 0), 1)
              #if os(macOS)
                let progress = NSProgressIndicator()
                (
                  progress.isIndeterminate, progress.minValue, progress.maxValue,
                  progress.doubleValue
                ) = (false, 0, 1, fraction)
              #else
                let progress = UIProgressView()
                progress.progress = Float(fraction)
              #endif
              progress.describeContent(resource.id)
              stack.append(progress)
            }
          }
          present(stack)
        } catch { if !Task.isCancelled { present(ctx.formDetail(error.localizedDescription)) } }
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
      }
    }
  }
}
private func remoteHostForwardFormView(
  name: String, in ctx: NativeViewContext, submit: @escaping (UInt16, UInt16, Bool) -> Void
) -> NativeView {
  let (local, remote, direction) = (
    NativeValue.local(""), NativeValue.local(""), NativeValue.local(0)
  )
  let start = ContentAction("Start Forward", in: ctx) {
    guard let first = UInt16(local.value), let second = UInt16(remote.value), first > 0, second > 0
    else { return }
    ctx.dismiss()
    submit(first, second, direction.value == 1)
  }
  return NativeScrollPane(
    content: vCol(
      Theme.Spacing.medium, insets: .init(Theme.Spacing.large),
      [
        ctx.formHeading("Forward a port · \(name)"),
        ContentSegments(
          "Listen on", labels: ["This Mac", "Remote host"], selection: direction, in: ctx),
        ContentField("Port on this Mac", text: local, in: ctx),
        ContentField("Port on remote host", text: remote, in: ctx),
        ObservedContent(
          { (UInt16(local.value) ?? 0) > 0 && (UInt16(remote.value) ?? 0) > 0 },
          { valid in
            start.isEnabled = valid && ctx.isEnabled
            return start
          }),
      ]))
}
