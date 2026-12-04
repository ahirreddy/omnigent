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
  @Environment(\.locale) private var locale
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
    let inventoryCount = names.count + aliases.unmatched.count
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
          SearchField(
            String(localized: "Find hosts by name or hostname", locale: locale), text: $search,
            identifier: "remote-host-search"
          )
          #if os(macOS)
            .background {
              if inventoryCount > Self.eagerRowLimit { MacHostInventoryScrollAnchor() }
            }
          #endif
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
            aliases: unmatched.filter { $0.state != .archived }, inventoryCount: inventoryCount)
          if !archivedNames.isEmpty || !archivedAliases.isEmpty {
            DisclosureGroup(
              "Archived hosts (\(archivedNames.count + archivedAliases.count))",
              isExpanded: $showsArchived
            ) {
              hostRows(archivedNames, aliases: archivedAliases, inventoryCount: inventoryCount)
            }
          }
        } else {
          hostRows(matches, aliases: unmatched, inventoryCount: inventoryCount)
        }
      } header: {
        InventoryHeader(live: provider.live != nil, readings: readings) { refreshID += 1 }
      } footer: {
        InventoryFooter(readings: readings)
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

}

extension RemoteHostList {
  @ViewBuilder
  private func hostRows(_ names: [String], aliases: [RemoteHostAlias], inventoryCount: Int)
    -> some View
  {
    #if os(macOS)
      // Keep a short inventory ready for the first scroll, even when its live reports grow taller.
      if inventoryCount <= Self.eagerRowLimit {
        formRows(names, aliases: aliases)
      } else if !names.isEmpty || !aliases.isEmpty {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(names, id: \.self) { name in
            inventoryRow(first: name == names.first, last: name == names.last && aliases.isEmpty) {
              hostRow(name)
            }
          }
          ForEach(aliases) { alias in
            inventoryRow(
              first: names.isEmpty && alias.id == aliases.first?.id,
              last: alias.id == aliases.last?.id
            ) {
              RemoteHostAliasDetail(alias: alias)
            }
          }
        }
      }
    #else
      formRows(names, aliases: aliases)
    #endif
  }

  @ViewBuilder
  private func formRows(_ names: [String], aliases: [RemoteHostAlias]) -> some View {
    ForEach(names, id: \.self) { name in hostRow(name) }
    ForEach(aliases) { alias in RemoteHostAliasDetail(alias: alias) }
  }

  #if os(macOS)
    private static let eagerRowLimit = 8

    private func inventoryRow(
      first: Bool, last: Bool, @ViewBuilder content: () -> some View
    ) -> some View {
      // The grouped form supplies the outer insets. Match its spacing between hosts.
      VStack(alignment: .leading, spacing: 0) {
        content()
          .padding(.top, first ? 0 : 10)
          .padding(.bottom, last ? 0 : 10)
        if !last { Divider() }
      }
    }
  #endif

  private func hostRow(_ name: String) -> some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading) {
        details(name)
        if let alias = readings.aliases.byHost[name] {
          RemoteHostAliasDetail(alias: alias, showsName: false)
        }
        if readings.reading(for: name).report?.state.lowercased() == "running",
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

  private func hostname(for name: String) -> String? {
    if let live = readings.reading(for: name).report?.hostname, !live.isEmpty { return live }
    if let cached = readings.discovered[name], !cached.isEmpty { return cached }
    return records.first { $0.name == name && $0.hostname?.isEmpty == false }?.hostname
  }

  private func details(_ name: String) -> some View {
    let summary = RemoteHostSummary(
      title: displayName(name), live: provider.live != nil,
      hostname: hostname(for: name), reading: readings.reading(for: name))
    #if os(macOS)
      // This multi-line block aligns at its bounds. Looking up the field's text baselines
      // would typeset every host's full status again whenever the sheet changes width.
      return MacRemoteHostSummary(summary: summary)
        .alignmentGuide(.firstTextBaseline) { $0[.top] }
        .alignmentGuide(.lastTextBaseline) { $0[.bottom] }
    #else
      return VStack(alignment: .leading, spacing: 3) {
        HStack {
          Text(summary.title).fontWeight(.medium)
          if let status = summary.status { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
        if let hostname = summary.hostname {
          Text(hostname).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
        if let hardware = summary.hardware { Text(hardware).font(.caption) }
        if let shutdown = summary.shutdown { Text(shutdown).font(.caption) }
        if let launched = summary.launched {
          Text(launched).font(.caption).foregroundStyle(.secondary)
        }
        if let failure = summary.failure {
          Text(failure).font(.caption).foregroundStyle(.secondary)
        }
      }
    #endif
  }

  private func actions(_ name: String) -> some View {
    #if os(macOS)
      MacRemoteHostActions(name: displayName(name)) { commands(for: name) }
    #else
      Menu("Actions") { TabContextMenuItems(entries: commands(for: name)) }
    #endif
  }

  private func commands(for name: String) -> [TabMenuEntry] {
    func action(_ label: String.LocalizationValue, _ perform: @escaping @MainActor () -> Void)
      -> TabMenuEntry
    {
      .action(.init(title: String(localized: label, locale: locale), run: perform))
    }
    var entries: [TabMenuEntry] = []
    if provider.live != nil {
      entries += [
        action("Start") { run(.powerOn(instanceType(for: name)), name) },
        action("Connect Omni") { run(.connect, name) },
        action("Forward Port…") { forwardHost = name },
      ]
    }
    entries.append(action("Start and connect") { run(.start(instanceType(for: name)), name) })
    if !provider.extensionModes.isEmpty {
      let modes = provider.extensionModes.map { mode in
        TabMenuEntry.action(.init(title: mode.capitalized) { run(.extend(mode), name) })
      }
      entries.append(.submenu(String(localized: "Extend", locale: locale), modes))
    }
    if provider.canRestart {
      entries.append(
        action("Stop…") {
          pending = Confirmation(
            operation: .stop, name: name, message: "Running work on this host will be interrupted.")
        })
      entries.append(
        action("Restart…") {
          let size = instanceType(for: name)
          pending = Confirmation(
            operation: .restart(size), name: name,
            message:
              "Running work will be interrupted. Omni will reconnect after the host restarts as \(size)."
          )
        })
    }
    if let tools = provider.live?.tools, !tools.isEmpty {
      let commands = tools.map { toolCommand($0, for: name) }
      entries += [.divider, .submenu(String(localized: "Tools", locale: locale), commands)]
    }
    return entries
  }

  private func toolCommand(_ tool: RemoteHostInventory.Tool, for name: String) -> TabMenuEntry {
    .action(
      .init(title: tool.title) {
        let operation = RemoteHostOperation.tool(id: tool.id, title: tool.title)
        if let message = tool.confirmation {
          pending = Confirmation(operation: operation, name: name, message: message)
        } else {
          run(operation, name)
        }
      })
  }

  private func instanceType(for name: String) -> String {
    let reported = readings.reading(for: name).report?.type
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

private struct InventoryHeader: View {
  let live: Bool
  let readings: RemoteHostReadings
  let refresh: () -> Void

  var body: some View {
    HStack {
      Text(live ? "Hosts" : "Known hosts")
      Spacer()
      if live {
        if readings.refreshing { ProgressView().controlSize(.small) }
        Button("Refresh hosts", systemImage: "arrow.clockwise", action: refresh)
          .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(readings.refreshing)
          .accessibilityIdentifier("remote-host-refresh")
      }
    }
  }
}

private struct InventoryFooter: View {
  let readings: RemoteHostReadings

  var body: some View {
    if let updated = readings.updated {
      Text("Checked \(updated.formatted(date: .omitted, time: .standard))")
    }
  }
}
