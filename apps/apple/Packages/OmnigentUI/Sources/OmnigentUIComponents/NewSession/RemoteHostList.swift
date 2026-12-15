import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct RemoteHostList {
  let provider: RemoteHostProvider
  let defaultType: NativeValue<String>
  let records: [RemoteHostRecord]
  let run: (RemoteHostOperation, String) -> Void
  private let readings: RemoteHostReadings
  private let search = NativeValue.local("")
  private let archived = NativeValue.local(false)
  private var context = NativeViewContext()
  private var locale: Locale { context.locale }

  init(
    provider: RemoteHostProvider, defaultType: String, records: [RemoteHostRecord],
    run: @escaping (RemoteHostOperation, String) -> Void
  ) {
    self.init(provider: provider, defaultType: .constant(defaultType), records: records, run: run)
  }

  init(
    provider: RemoteHostProvider, defaultType: NativeValue<String>, records: [RemoteHostRecord],
    run: @escaping (RemoteHostOperation, String) -> Void
  ) {
    self.provider = provider
    self.defaultType = defaultType
    self.records = records
    self.run = run
    readings = RemoteHostReadings(known: provider.knownInstances)
  }

  func makeView(in context: NativeViewContext) -> NativeView {
    var scoped = self
    scoped.context = context
    return scoped.inventory()
  }

  private var historical: Set<String> {
    Set(records.filter { $0.hostname != nil || $0.exitCode == 0 }.map(\.name))
  }

  private func inventoryHeader(for form: NativeStack) -> NativeView {
    let header = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    header.append(context.formHeading(provider.live == nil ? "Known hosts" : "Hosts"), share: 1)
    if let live = provider.live {
      let watch = VisibleActivity()
      form.attachmentDidChange = { attached in
        watch.update(
          { _ in
            while !Task.isCancelled {
              await readings.refresh(live, historical: historical)
              do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
          }, attached: attached, in: context)
      }
      let button = ContentAction(
        "Refresh hosts", symbol: "arrow.clockwise", iconOnly: true, in: context
      ) {
        Task { await readings.refresh(live, historical: historical) }
      }.named("remote-host-refresh")
      header.append(
        ObservedContent(
          reading: { readings.refreshing },
          render: { working in
            button.isEnabled = !working && context.isEnabled
            if working {
              return NativeStack(
                .horizontal, views: [LoadingCaptionView(title: "Checking…"), button])
            }
            return button
          }))
    }
    return header
  }

  private func inventory() -> NativeView {
    if historical.isEmpty, readings.discovered.isEmpty, provider.live == nil {
      return NativeSlot(frame: .zero)
    }
    let form = context.formSection()
    let header = inventoryHeader(for: form)
    form.append(header)
    form.append(
      ObservedContent {
        let messages = [
          readings.discoveryError, readings.aliases.configError.map { "Configured hosts: \($0)" },
          readings.aliases.sshError.map { "SSH aliases: \($0)" },
        ].compactMap(\.self)
        return messages.isEmpty ? nil : context.formDetail(messages.joined(separator: "\n"))
      })
    let filter = SearchField(
      String(localized: "Find hosts by name or hostname", locale: locale),
      text: search, identifier: "remote-host-search"
    ).makeView(in: context)
    form.append(filter)
    #if os(macOS)
      form.append(MacHostInventoryScrollAnchor().makeView(in: context), fixed: 0)
    #endif
    form.append(ObservedContent(reading: { results() }, render: { matches in rows(matches) }))
    form.append(
      ObservedContent(
        reading: { readings.updated },
        render: { date in
          date.map {
            context.formDetail("Checked \($0.formatted(date: .omitted, time: .standard))")
          }
        }))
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
    let term = search.value.trimmingCharacters(in: .whitespacesAndNewlines)
    let aliases = readings.aliases
    var matches = Matches(searching: !term.isEmpty)
    for name in historical.union(readings.discovered.keys).sorted() {
      if !term.isEmpty {
        let parts = [displayName(name), hostname(for: name), aliases.byHost[name]?.id].compactMap {
          $0
        }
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
      return context.formDetail(
        matches.searching ? "No matching hosts." : "No hosts found on this Mac.")
    }
    let stack = NativeStack(.vertical, spacing: Theme.Spacing.large)
    if !matches.active.isEmpty { stack.append(hostRows(matches.active)) }
    if !matches.archived.isEmpty {
      stack.append(
        contentDisclosure(
          "Archived hosts (\(matches.archived.count))", expanded: archived, in: context
        ) {
          hostRows(matches.archived)
        })
    }
    return stack
  }

  private func hostRows(_ entries: [Entry]) -> NativeView {
    func row(_ index: Int) -> NativeView {
      switch entries[index] {
      case .machine(let name): hostRow(name)
      case .alias(let alias): RemoteHostAliasDetail(alias: alias).makeView(in: context)
      }
    }
    #if os(macOS)
      if entries.count > 8 {
        return MacInventoryColumn(count: entries.count, estimatedHeight: 104, build: row)
      }
    #endif
    return NativeStack(.vertical, spacing: Theme.Spacing.large, views: entries.indices.map(row))
  }

  private func hostActions(_ name: String) -> NativeView {
    #if os(macOS)
      return MacRemoteHostActions(name: displayName(name)) { commands(for: name) }.makeView(
        in: context)
    #else
      return contentMenu("Actions", iconOnly: false, in: context) { commands(for: name) }
    #endif
  }

  private func hostRow(_ name: String) -> NativeView {
    let reading = readings.reading(for: name)
    let summary = ObservedContent(
      reading: {
        RemoteHostSummary(
          title: displayName(name), live: provider.live != nil,
          hostname: hostname(for: name), reading: reading)
      },
      render: { value in
        #if os(macOS)
          return MacRemoteHostSummary(summary: value).makeView(in: context)
        #else
          let details = NativeStack(
            .vertical, spacing: 3, views: [context.formHeading(value.title)])
          for detail in [
            value.status, value.hostname, value.hardware, value.shutdown, value.launched,
            value.failure,
          ].compactMap(\.self) {
            details.append(
              contentLabel(
                detail, font: context.font(.caption1), color: .secondaryText, selectable: true))
          }
          return details
        #endif
      })
    let actions = hostActions(name)
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.small, views: [ContentPair(summary, actions)])
    stack.append(
      ObservedContent(
        reading: { readings.aliases.byHost[name] },
        render: { value in
          value.map { RemoteHostAliasDetail(alias: $0, showsName: false).makeView(in: context) }
        }))
    if let read = provider.live?.resources {
      stack.append(
        ObservedContent(
          reading: { reading.report?.state.lowercased() == "running" },
          render: { running in
            running ? RemoteHostResources(name: name, read: read).makeView(in: context) : nil
          }))
    }
    if let load = provider.live?.portHistory {
      stack.append(
        RemoteHostPortHistory(name: name, load: load) { local, remote in
          run(.forward(local: local, remote: remote, reverse: false), name)
        }.makeView(in: context))
    }
    return stack
  }

}

extension RemoteHostList {
  private func forward(_ name: String) {
    context.presentSheet("Forward Port", size: CGSize(width: 380, height: 320)) { sheet in
      RemoteHostForwardForm(name: displayName(name)) { local, remote, reverse in
        run(.forward(local: local, remote: remote, reverse: reverse), name)
      }.makeView(in: sheet)
    }
  }

  private func confirm(operation: RemoteHostOperation, name: String, message: String) {
    context.confirm(
      "\(operation.label) \(displayName(name))?", message: message, accept: operation.label,
      destructive: true
    ) {
      run(operation, name)
    }
  }

  private func hostname(for name: String) -> String? {
    if let live = readings.reading(for: name).report?.hostname, !live.isEmpty { return live }
    if let cached = readings.discovered[name], !cached.isEmpty { return cached }
    return records.first { $0.name == name && $0.hostname?.isEmpty == false }?.hostname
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
        action("Forward Port…") { forward(name) },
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
          confirm(
            operation: .stop, name: name, message: "Running work on this host will be interrupted.")
        })
      entries.append(
        action("Restart…") {
          let size = instanceType(for: name)
          confirm(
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
          confirm(operation: operation, name: name, message: message)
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
    return defaultType.value
  }

  private func displayName(_ name: String) -> String { name.isEmpty ? "Default instance" : name }
}
