import Foundation
import SwiftUI

/// Provider inventory in Host Manager, including machines remembered by this server's history.
struct RemoteHostList: View {
  let provider: RemoteHostProvider
  let defaultType: String
  let records: [RemoteHostRecord]
  let run: (RemoteHostOperation, String) -> Void
  @State private var readings: RemoteHostReadings
  @State private var search = ""
  @State private var showsArchived = false
  @State private var refreshID = 0
  @State private var pending: Confirmation?
  @State private var forwardHost: String?
  @Environment(\.scenePhase) private var phase

  private struct Confirmation {
    let operation: RemoteHostOperation
    let name: String
    let message: String
  }

  init(
    provider: RemoteHostProvider, defaultType: String, records: [RemoteHostRecord],
    run: @escaping (RemoteHostOperation, String) -> Void
  ) {
    self.defaultType = defaultType
    self.provider = provider
    self.records = records
    self.run = run
    _readings = State(initialValue: RemoteHostReadings(known: provider.knownInstances))
  }

  private var historical: Set<String> {
    Set(records.filter { $0.hostname != nil || $0.exitCode == 0 }.map(\.name))
  }

  var body: some View {
    let names = historical.union(readings.discovered.keys).sorted()
    let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let aliases = readings.aliases
    let unmatched = aliases.matching(term)
    let matches =
      term.isEmpty
      ? names
      : names.filter { name in
        [displayName(name), hostname(for: name), aliases.byHost[name]?.id].compactMap { $0 }
          .contains { $0.localizedCaseInsensitiveContains(term) }
      }
    if !names.isEmpty || provider.live != nil || !search.isEmpty {
      Section {
        if let error = readings.discoveryError { Text(error).foregroundStyle(.secondary) }
        if let error = aliases.configError {
          Text("Configured hosts: \(error)").foregroundStyle(.secondary)
        }
        if let error = aliases.sshError {
          Text("SSH aliases: \(error)").foregroundStyle(.secondary)
        }
        if !names.isEmpty || !aliases.unmatched.isEmpty || !search.isEmpty {
          TextField("Find hosts by name or hostname", text: $search)
        }
        if matches.isEmpty && unmatched.isEmpty {
          Text(term.isEmpty ? "No hosts found on this Mac." : "No matching hosts.")
            .foregroundStyle(.secondary)
        }
        if term.isEmpty {
          let archivedNames = matches.filter { aliases.byHost[$0]?.state == .archived }
          let archivedAliases = unmatched.filter { $0.state == .archived }
          hostRows(
            matches.filter { aliases.byHost[$0]?.state != .archived },
            aliases: unmatched.filter { $0.state != .archived })
          if !archivedNames.isEmpty || !archivedAliases.isEmpty {
            DisclosureGroup(
              "Archived hosts (\(archivedNames.count + archivedAliases.count))",
              isExpanded: $showsArchived
            ) {
              hostRows(archivedNames, aliases: archivedAliases)
            }
          }
        } else {
          hostRows(matches, aliases: unmatched)
        }
      } header: {
        HStack {
          Text(provider.live == nil ? "Known hosts" : "Hosts")
          Spacer()
          if provider.live != nil {
            if readings.refreshing { ProgressView().controlSize(.small) }
            Button("Refresh hosts", systemImage: "arrow.clockwise") { refreshID += 1 }
              .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(readings.refreshing)
          }
        }
      } footer: {
        if let updated = readings.updated {
          Text("Checked \(updated.formatted(date: .omitted, time: .standard))")
        }
      }
      .task(id: refreshID) {
        guard let inventory = provider.live, phase != .background else { return }
        while !Task.isCancelled {
          await readings.refresh(inventory, historical: historical)
          do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
      }
      .onChange(of: phase) { _, _ in refreshID += 1 }
      .alert(
        "\(pending?.operation.label ?? "") \(displayName(pending?.name ?? ""))?",
        isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
        presenting: pending
      ) { action in
        Button(action.operation.label, role: .destructive) { run(action.operation, action.name) }
        Button("Cancel", role: .cancel) {}
      } message: { action in
        Text(action.message)
      }
    }
  }

  @ViewBuilder
  private func hostRows(_ names: [String], aliases: [RemoteHostAlias]) -> some View {
    ForEach(names, id: \.self) { name in
      HStack(alignment: .top) {
        VStack(alignment: .leading) {
          details(name)
          if let alias = readings.aliases.byHost[name] {
            RemoteHostAliasDetail(alias: alias, showsName: false)
          }
          if readings.reports[name]?.state.lowercased() == "running",
            let read = provider.live?.resources
          {
            RemoteHostResources(name: name, read: read)
          }
          if let load = provider.live?.portHistory {
            RemoteHostPortHistory(name: name, load: load) { local, remote in
              run(.forward(local: local, remote: remote, reverse: false), name)
            }
          }
        }
        Spacer()
        actions(name).fixedSize()
          .popover(
            isPresented: Binding(
              get: { forwardHost == name }, set: { if !$0 { forwardHost = nil } })
          ) {
            RemoteHostForwardForm(name: displayName(name)) { local, remote, reverse in
              forwardHost = nil
              run(.forward(local: local, remote: remote, reverse: reverse), name)
            }
          }
      }
    }
    ForEach(aliases) { alias in RemoteHostAliasDetail(alias: alias) }
  }

  private func hostname(for name: String) -> String? {
    if let live = readings.reports[name]?.hostname, !live.isEmpty { return live }
    if let cached = readings.discovered[name], !cached.isEmpty { return cached }
    return records.first { $0.name == name && $0.hostname?.isEmpty == false }?.hostname
  }

  private func details(_ name: String) -> some View {
    let report = readings.reports[name]
    let failed = readings.failures[name]
    return VStack(alignment: .leading, spacing: 3) {
      HStack {
        Text(displayName(name)).fontWeight(.medium)
        if provider.live != nil {
          Text(failed != nil ? "Status unavailable" : report?.state.capitalized ?? "Checking…")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      if let hostname = hostname(for: name) {
        Text(hostname).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
      }
      if let report {
        let hardware = [report.type, report.region].compactMap(\.self).joined(separator: " · ")
        if !hardware.isEmpty { Text(hardware).font(.caption) }
        if let shutdown = report.shutdown {
          Text("Scheduled shutdown: \(localTime(shutdown))").font(.caption)
        }
        if let launch = report.launched {
          Text("Started \(localTime(launch))").font(.caption).foregroundStyle(.secondary)
        }
      }
      if let failed {
        Text(report == nil ? failed : "Last known: \(report?.state ?? ""). \(failed)")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }

  private func actions(_ name: String) -> some View {
    let size = instanceType(for: name)
    return Menu("Actions") {
      if provider.live != nil {
        Button("Start") { run(.powerOn(size), name) }
        Button("Connect Omni") { run(.connect, name) }
        Button("Forward Port…") { forwardHost = name }
      }
      Button("Start and connect") { run(.start(size), name) }
      if !provider.extensionModes.isEmpty {
        Menu("Extend") {
          ForEach(provider.extensionModes, id: \.self) { mode in
            Button(mode.capitalized) { run(.extend(mode), name) }
          }
        }
      }
      if provider.canRestart {
        Button("Stop…") {
          pending = Confirmation(
            operation: .stop, name: name,
            message: "Running work on this host will be interrupted.")
        }
        Button("Restart…") {
          pending = Confirmation(
            operation: .restart(size), name: name,
            message:
              "Running work will be interrupted. Omni will reconnect after the host restarts as \(size)."
          )
        }
      }
      if let tools = provider.live?.tools, !tools.isEmpty {
        Divider()
        Menu("Tools") {
          ForEach(tools) { tool in
            Button(tool.title) {
              let operation = RemoteHostOperation.tool(id: tool.id, title: tool.title)
              if let message = tool.confirmation {
                pending = Confirmation(operation: operation, name: name, message: message)
              } else {
                run(operation, name)
              }
            }
          }
        }
      }
    }
  }

  private func instanceType(for name: String) -> String {
    let reported = readings.reports[name]?.type
    if let reported,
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
    return defaultType
  }

  private func displayName(_ name: String) -> String { name.isEmpty ? "Default instance" : name }
}

private func localTime(_ raw: String) -> String {
  // Providers can return an offset and optional fractional seconds.
  let formatter = ISO8601DateFormatter()
  if let date = formatter.date(from: raw) {
    return date.formatted(date: .abbreviated, time: .shortened)
  }
  formatter.formatOptions.insert(.withFractionalSeconds)
  return formatter.date(from: raw)?.formatted(date: .abbreviated, time: .shortened) ?? raw
}
