import Foundation
public import SwiftUI

/// Connects a host to this server and manages locally provisioned machines.
public struct ConnectHostSheet: View {
  private let serverURL: String
  private let useThisMachine: (@MainActor () async -> String?)?
  private let sshConnected: ((String) -> Void)?
  @Environment(\.sshHostConnector) private var ssh
  private let close: @MainActor () -> Void
  @Environment(\.remoteHostProviderSource) private var source
  @State private var provider: RemoteHostProvider?
  @State private var providerError: String?
  @State private var isConnecting = false
  @State private var status: String?
  @State private var selected: RemoteHostTerminal?
  @State private var sheetID = UUID()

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

  /// The host manager and its inline terminal.
  public var body: some View {
    NavigationStack {
      Group {
        if let selected, selected.presentedBy == sheetID,
          let record = records.first(where: { $0.id == selected.id })
        {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text(record.displayName).font(.headline)
              Spacer()
              Text(record.status(active: source?.history.terminals[record.id] != nil))
                .foregroundStyle(.secondary)
            }
            selected.content.id(record.id)
          }
          .padding()
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Back", systemImage: "chevron.backward") { leaveTerminal() }
            }
            if source?.history.terminals[record.id] != nil {
              ToolbarItem {
                Button("End Terminal") {
                  source?.history.end(record.id)
                  leaveTerminal()
                }
              }
            }
          }
        } else {
          Form {
            if let provider {
              RemoteHostSection(provider: provider, records: records, run: run)
            }
            if let ssh, let server = URL(string: serverURL) {
              SSHHostSection(server: server, connector: ssh, connected: sshConnected)
              ssh.management(server)
            }
            if let providerError { Text(providerError).foregroundStyle(.secondary) }
            if let error = source?.history.storageError { Text(error) }
            if !records.isEmpty { historySection }
            Section {
              Text("Run this on the machine the agents should work on:")
              CopyCommandButton(command: "omni host --server \(Self.shellQuoted(serverURL))")
            } footer: {
              Text("The host appears in the Host menu once it connects.")
            }
            if let useThisMachine {
              Section {
                HStack {
                  Button("Use This Mac") {
                    isConnecting = true
                    Task {
                      status = await useThisMachine()
                      isConnecting = false
                    }
                  }
                  .disabled(isConnecting)
                  .accessibilityIdentifier("connect-host-this-machine")
                  if isConnecting { ProgressView().controlSize(.small) }
                }
              } footer: {
                Text("Runs the Omnigent host on this Mac for this server.")
              }
            }
            if let status { Text(status).font(.callout) }
          }
          .formStyle(.grouped)
        }
      }
      .navigationTitle(source == nil ? "Connect a Host" : "Host Manager")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
      }
    }
    #if os(macOS)
      .frame(width: source == nil ? 480 : 640)
      .frame(minHeight: source == nil ? nil : 460)
    #endif
    .task { reloadProvider() }
    .onChange(of: selected?.presentedBy) { _, owner in
      if owner != sheetID { selected = nil }
    }
    .onDisappear {
      if selected?.presentedBy == sheetID { selected?.presentedBy = nil }
      selected = nil
    }
    .accessibilityIdentifier("connect-host-sheet")
  }

  private var records: [RemoteHostRecord] {
    guard let server = URL(string: serverURL) else { return [] }
    return source?.history.records(for: server) ?? []
  }

  private var historySection: some View {
    Section("Activity on this server") {
      let items = records
      #if os(macOS)
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(items) { record in
            activityRow(record)
              .padding(.vertical, 10)
              .overlay(alignment: .bottom) {
                if record.id != items.last?.id { Divider() }
              }
          }
        }
        // Match the grouped form's row insets while keeping each estimated row the same height.
        .padding(.vertical, -10)
      #else
        ForEach(items) { record in activityRow(record) }
      #endif
    }
  }

  private func activityRow(_ record: RemoteHostRecord) -> some View {
    let terminal = source?.history.terminals[record.id]
    let summary = [
      record.operation.label, record.operation.detail, record.status(active: terminal != nil),
    ]
    .compactMap { $0 }.joined(separator: " · ")
    let date = record.date.formatted(date: .abbreviated, time: .shortened)
    #if os(macOS)
      return MacHostActivityRow(
        name: record.displayName, summary: summary, date: date,
        open: terminal.map { live in { show(live) } })
    #else
      return HStack {
        VStack(alignment: .leading) {
          Text(record.displayName).fontWeight(.medium)
          Text(summary).font(.callout).foregroundStyle(.secondary)
          Text(date).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if let terminal { Button("Open Terminal") { show(terminal) } }
      }
    #endif
  }

  private func reloadProvider() {
    do {
      provider = try source?.load()
      providerError = nil
    } catch { providerError = "Couldn’t load your host launcher. \(error.localizedDescription)" }
  }

  private func run(_ operation: RemoteHostOperation, name: String) {
    guard let source, let provider, let server = URL(string: serverURL) else { return }
    do {
      let terminal = try source.history.start(
        operation, name: name, server: server, provider: provider)
      status = nil
      show(terminal)
    } catch { status = error.localizedDescription }
  }

  private func show(_ terminal: RemoteHostTerminal) {
    terminal.presentedBy = sheetID
    selected = terminal
  }

  private func leaveTerminal() {
    if selected?.presentedBy == sheetID { selected?.presentedBy = nil }
    selected = nil
    reloadProvider()
  }

  /// Single-quotes a shell argument when it needs it.
  static func shellQuoted(_ value: String) -> String {
    let safe = value.allSatisfy { $0.isLetter || $0.isNumber || "-_./:@%+=,".contains($0) }
    return safe ? value : "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}
