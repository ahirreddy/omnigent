import Foundation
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
