import CryptoKit
public import Foundation
import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Live information and tools from a locally installed compute provider.
public struct RemoteHostInventory: Sendable {
  /// A tool available for a specific host.
  public struct Tool: Identifiable, Sendable {
    /// Identifier understood by the launcher.
    public let id: String
    let title: String
    let confirmation: String?

    /// Creates a menu item, optionally with a confirmation message.
    public init(id: String, title: String, confirmation: String? = nil) {
      self.id = id
      self.title = title
      self.confirmation = confirmation
    }
  }

  /// Last report from the instance provider.
  nonisolated public struct Status: Equatable, Sendable {
    let state: String
    let hostname: String?
    let region: String?
    let type: String?
    let launched: String?
    let shutdown: String?

    /// Creates a report using the provider's state and timestamps.
    public init(
      state: String, hostname: String? = nil, region: String? = nil, type: String? = nil,
      launched: String? = nil, shutdown: String? = nil
    ) {
      self.state = state
      self.hostname = hostname
      self.region = region
      self.type = type
      self.launched = launched
      self.shutdown = shutdown
    }
  }

  let aliases: AliasDiscovery?
  let discover: @Sendable () async throws -> [String: String]
  let status: @Sendable (String) async throws -> Status
  let portHistory: (@Sendable (String) async throws -> [PortMapping])?
  let resources: (@Sendable (String) async throws -> [Resource])?
  let preferences: Preferences?
  let tools: [Tool]

  /// Discovers instance selectors and queries them independently.
  public init(
    tools: [Tool], preferences: Preferences? = nil, aliases: AliasDiscovery? = nil,
    portHistory: (@Sendable (String) async throws -> [PortMapping])? = nil,
    resources: (@Sendable (String) async throws -> [Resource])? = nil,
    discover: @escaping @Sendable () async throws -> [String: String],
    status: @escaping @Sendable (String) async throws -> Status
  ) {
    self.aliases = aliases
    self.portHistory = portHistory
    self.preferences = preferences
    self.resources = resources
    self.tools = tools
    self.discover = discover
    self.status = status
  }
}

/// Retains the last successful reading if an individual host or discovery fails.
@Observable final class RemoteHostReadings {
  let aliases = RemoteHostAliasReadings()
  var discovered: [String: String]
  @ObservationIgnored private var readings: [String: RemoteHostReading] = [:]
  var reports: [String: RemoteHostInventory.Status] { readings.compactMapValues(\.report) }
  var failures: [String: String] { readings.compactMapValues(\.failure) }

  func reading(for name: String) -> RemoteHostReading {
    if let current = readings[name] { return current }
    let current = RemoteHostReading()
    readings[name] = current
    return current
  }
  private(set) var discoveryError: String?
  private(set) var updated: Date?
  private(set) var refreshing = false

  init(known: [String: String]) { discovered = known }

  func refresh(_ inventory: RemoteHostInventory, historical: Set<String>) async {
    guard !refreshing, !Task.isCancelled else { return }
    refreshing = true
    defer { refreshing = false }
    do {
      let names = try await inventory.discover()
      guard !Task.isCancelled else { return }
      if discovered != names { discovered = names }
      discoveryError = nil
    } catch { discoveryError = error.localizedDescription }
    if let sources = inventory.aliases { await aliases.refresh(sources) }
    guard !Task.isCancelled else { return }
    let candidates = historical.union(discovered.keys)
    readings = readings.filter { candidates.contains($0.key) }
    aliases.match(reports: reports, failures: failures)
    await refreshReports(inventory, names: candidates.sorted())
    if !Task.isCancelled { aliases.match(reports: reports, failures: failures) }
    if !Task.isCancelled { updated = .now }
  }

  private func refreshReports(_ inventory: RemoteHostInventory, names candidates: [String]) async {
    // Each probe publishes directly to its host; the group only tracks completion.
    await withTaskGroup(of: Void.self) { group in
      for (index, name) in candidates.enumerated() {
        if index >= 2 { await group.next() }
        guard !Task.isCancelled else {
          group.cancelAll()
          return
        }
        let row = reading(for: name)
        group.addTask {
          let result: Result<RemoteHostInventory.Status, any Error>
          do { result = .success(try await inventory.status(name)) } catch {
            result = .failure(error)
          }
          await row.receive(result)
        }
      }
    }
  }
}

/// One host's status can change while another row is being read or selected.
@Observable final class RemoteHostReading {
  private(set) var report: RemoteHostInventory.Status?
  private(set) var failure: String?

  func receive(_ result: Result<RemoteHostInventory.Status, any Error>) {
    guard !Task.isCancelled else { return }
    switch result {
    case .success(let next):
      if report != next { report = next }
      if failure != nil { failure = nil }
    case .failure(let error):
      let message = error.localizedDescription
      if failure != message { failure = message }
    }
  }
}

extension RemoteHostInventory {
  /// Independent sources for the provider's configured aliases and per-host SSH files.
  nonisolated public struct AliasDiscovery: Sendable {
    let configured: @Sendable () async throws -> Set<String>
    let sshFiles: @Sendable () async throws -> [String: Date]

    /// Creates a source for alias names and for the SSH files' modification dates.
    public init(
      configured: @escaping @Sendable () async throws -> Set<String>,
      sshFiles: @escaping @Sendable () async throws -> [String: Date]
    ) {
      self.configured = configured
      self.sshFiles = sshFiles
    }
  }
}

struct RemoteHostAlias: Identifiable, Equatable {
  enum SSHState: Equatable { case available, archived, missing, unknown }
  let id: String
  let state: SSHState
}

@Observable final class RemoteHostAliasReadings {
  private var configured: Set<String> = []
  private var files: [String: Date] = [:]
  private(set) var configError: String?
  private(set) var sshError: String?
  private(set) var byHost: [String: RemoteHostAlias] = [:]
  private(set) var unmatched: [RemoteHostAlias] = []

  func matching(_ term: String) -> [RemoteHostAlias] {
    term.isEmpty ? unmatched : unmatched.filter { $0.id.localizedCaseInsensitiveContains(term) }
  }

  func refresh(_ sources: RemoteHostInventory.AliasDiscovery) async {
    do {
      let labels = try await sources.configured()
      guard !Task.isCancelled else { return }
      configured = labels
      configError = nil
    } catch { configError = error.localizedDescription }
    do {
      let dates = try await sources.sshFiles()
      guard !Task.isCancelled else { return }
      files = dates
      sshError = nil
    } catch { sshError = error.localizedDescription }
  }

  func match(
    reports: [String: RemoteHostInventory.Status], failures: [String: String], now: Date = .now
  ) {
    var selectors: [String: [String]] = [:]
    // Multiple selectors for the same destination leave the alias unbound.
    for (name, report) in reports {
      if let host = report.hostname { selectors[host, default: []].append(name) }
    }
    var matched: [String: RemoteHostAlias] = [:]
    var remaining: [RemoteHostAlias] = []
    for name in configured.union(files.keys).sorted() {
      let state: RemoteHostAlias.SSHState
      if let modified = files[name] {
        state = now.timeIntervalSince(modified) > 10 * 24 * 3600 ? .archived : .available
      } else {
        state = sshError == nil ? .missing : .unknown
      }
      let alias = RemoteHostAlias(id: name, state: state)
      if let candidates = selectors[name], candidates.count == 1, let selector = candidates.first,
        failures[selector] == nil
      {
        matched[selector] = alias
      } else {
        remaining.append(alias)
      }
    }
    if byHost != matched { byHost = matched }
    if unmatched != remaining { unmatched = remaining }
  }
}

struct RemoteHostAliasDetail {
  let alias: RemoteHostAlias
  var showsName = true

  func makeView(in context: NativeViewContext) -> NativeView {
    let stack = NativeStack(.vertical, spacing: 3)
    let description = context.formDetail(label)
    let name: NativeView? =
      showsName ? contentLabel(alias.id, font: context.font(.body), selectable: true) : nil
    if let name { stack.append(name) }
    stack.append(description)
    // The layout stack is transparent to accessibility.
    let value = name ?? description
    let identifier = "remote-host-alias-\(alias.id)"
    value.identify(identifier)
    #if os(macOS)
      (value as? NSTextField)?.cell?.setAccessibilityIdentifier(identifier)
    #endif
    return stack
  }

  private var label: String {
    switch alias.state {
    case .available: "SSH alias"
    case .archived: "Archived SSH alias · file older than 10 days"
    case .missing: "Configured · SSH file missing"
    case .unknown: "Configured · SSH file status unavailable"
    }
  }
}

extension RemoteHostInventory {
  /// A previously assigned local port for a remote service.
  nonisolated public struct PortMapping: Identifiable, Sendable {
    /// Remote service port.
    public let id: UInt16
    let local: UInt16

    /// Creates a saved port mapping.
    public init(local: UInt16, remote: UInt16) {
      id = remote
      self.local = local
    }
  }
}

struct RemoteHostPortHistory {
  let name: String
  let load: @Sendable (String) async throws -> [RemoteHostInventory.PortMapping]
  let forward: (UInt16, UInt16) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    contentDisclosure("Port History", expanded: .local(false), in: context) {
      ContentLoad(LoadingCaptionView(title: "Reading port history…")) { present in
        do {
          let values = try await load(name)
          guard !Task.isCancelled else { return }
          present(
            values.isEmpty
              ? context.formDetail("No saved port mappings.") : rows(values, in: context))
        } catch {
          if !Task.isCancelled { present(context.formDetail(error.localizedDescription)) }
        }
      }
    }
  }

  private func rows(_ values: [RemoteHostInventory.PortMapping], in context: NativeViewContext)
    -> NativeView
  {
    let query = NativeValue.local("")
    let limit = NativeValue.local(8)
    let search = ContentField(
      "Filter by port",
      text: NativeValue(
        get: { query.value },
        set: {
          query.value = $0
          limit.value = 8
        }), in: context)
    let results = ObservedContent {
      let term = query.value
      let matches = values.filter {
        term.isEmpty || String($0.local).contains(term) || String($0.id).contains(term)
      }
      if matches.isEmpty { return context.formDetail("No matching ports.") }
      let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
      for item in matches.prefix(limit.value) {
        let title = context.formDetail("Local \(item.local) → remote \(item.id)")
        stack.append(
          ContentPair(title, ContentAction("Forward", in: context) { forward(item.local, item.id) })
        )
      }
      if matches.count > limit.value {
        stack.append(ContentAction("Show more", in: context) { limit.value += 16 })
      }
      return stack
    }
    return NativeStack(.vertical, views: [search, results])
  }
}

extension RemoteHostInventory {
  /// Settings shared by all instances on this Mac.
  public struct Preferences: Sendable {
    let fields: [String: String]
    let access: @Sendable (String, String?) async throws -> String

    /// Labels indexed by provider key and a read/write operation. Passing nil reads.
    public init(
      fields: [String: String], access: @escaping @Sendable (String, String?) async throws -> String
    ) {
      self.fields = fields
      self.access = access
    }
  }
}

struct RemoteHostPreferences {
  let preferences: RemoteHostInventory.Preferences

  init(_ preferences: RemoteHostInventory.Preferences) { self.preferences = preferences }

  func makeView(in context: NativeViewContext) -> NativeView {
    let keys = preferences.fields.keys.sorted()
    let setting = NativeValue.local(keys.first ?? "")
    return contentDisclosure("Provider Preferences", expanded: .local(false), in: context) {
      let saving = NativeValue.local(false)
      let picker = ObservedContent(
        reading: { saving.value },
        render: { disabled in
          context.setting(\.isEnabled, !disabled && context.isEnabled).formChoice(
            "Setting", selection: setting,
            options: keys.map { ($0, preferences.fields[$0] ?? $0) })
        })
      let detail = ObservedContent(
        reading: { setting.value },
        render: { key in
          ContentLoad(LoadingCaptionView(title: "Reading setting…")) { present in
            do {
              let saved = try await preferences.access(key, nil)
              guard !Task.isCancelled else { return }
              present(editor(key, initial: saved, saving: saving, in: context))
            } catch {
              if !Task.isCancelled { present(context.formDetail(error.localizedDescription)) }
            }
          }
        })
      return NativeStack(.vertical, spacing: Theme.Spacing.small, views: [picker, detail])
    }
  }

  private func editor(
    _ key: String, initial: String, saving: NativeValue<Bool>, in context: NativeViewContext
  ) -> NativeView {
    let saved = NativeValue.local(initial)
    let value = NativeValue.local(initial)
    let error = NativeSlot(frame: .zero)
    let field = ContentField("Value", text: value, in: context)
    let button = ContentAction("Save", in: context) { [weak field, weak error] in
      guard !saving.value else { return }
      let text = value.value
      saving.value = true
      field?.setEditable(false)
      Task { [weak field, weak error] in
        defer {
          saving.value = false
          field?.setEditable(context.isEnabled)
        }
        do {
          let current = try await preferences.access(key, text)
          saved.value = current
          value.value = current
          error?.content = nil
        } catch let issue {
          error?.content = context.formDetail(issue.localizedDescription)
        }
      }
    }
    let row = NativeStack(.horizontal, spacing: Theme.Spacing.small, alignment: .center)
    row.append(field, share: 1)
    row.append(
      ObservedContent(
        reading: {
          !value.value.isEmpty && value.value != saved.value && !saving.value
        },
        render: { enabled in
          button.isEnabled = enabled && context.isEnabled
          return button
        }))
    return NativeStack(.vertical, views: [row, error])
  }
}

extension RemoteHostInventory {
  /// One live resource gauge. CPU is a percentage. Other values are bytes.
  nonisolated public struct Resource: Identifiable, Sendable {
    /// The displayed resource label.
    public let id: String
    let used: Double
    let total: Double

    /// Creates a resource reading.
    public init(name: String, used: Double, total: Double) {
      id = name
      self.used = used
      self.total = total
    }

    var display: String {
      if id == "CPU" { return (used / 100).formatted(.percent.precision(.fractionLength(0))) }
      return "\(bytes(used)) / \(bytes(total))"
    }

    private func bytes(_ count: Double) -> String {
      Int64(clamping: UInt64(min(max(count, 0), Double(Int64.max)))).formatted(
        .byteCount(style: .memory))
    }
  }
}

struct RemoteHostResources {
  let name: String
  let read: @Sendable (String) async throws -> [RemoteHostInventory.Resource]

  func makeView(in context: NativeViewContext) -> NativeView {
    contentDisclosure("Resources", expanded: .local(false), in: context) {
      ContentLoad(LoadingCaptionView(title: "Reading resources…")) { present in
        while !Task.isCancelled {
          do {
            let resources = try await read(name)
            guard !Task.isCancelled else { return }
            let stack = NativeStack(.vertical, spacing: Theme.Spacing.extraSmall)
            for resource in resources {
              stack.append(
                ContentPair(context.formDetail(resource.id), context.formDetail(resource.display)))
              if resource.total > 0 {
                let fraction = min(max(resource.used / resource.total, 0), 1)
                #if os(macOS)
                  let progress = NSProgressIndicator()
                  progress.isIndeterminate = false
                  progress.minValue = 0
                  progress.maxValue = 1
                  progress.doubleValue = fraction
                #else
                  let progress = UIProgressView()
                  progress.progress = Float(fraction)
                #endif
                progress.describeContent(resource.id)
                stack.append(progress)
              }
            }
            present(stack)
          } catch {
            if !Task.isCancelled { present(context.formDetail(error.localizedDescription)) }
          }
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
      }
    }
  }
}

struct RemoteHostForwardForm {
  let name: String
  let submit: (UInt16, UInt16, Bool) -> Void

  func makeView(in context: NativeViewContext) -> NativeView {
    let local = NativeValue.local("")
    let remote = NativeValue.local("")
    let direction = NativeValue.local(0)
    let stack = NativeStack(
      .vertical, spacing: Theme.Spacing.medium, insets: .init(Theme.Spacing.large))
    stack.append(context.formHeading("Forward a port · \(name)"))
    stack.append(
      ContentSegments(
        "Listen on", labels: ["This Mac", "Remote host"], selection: direction, in: context))
    stack.append(ContentField("Port on this Mac", text: local, in: context))
    stack.append(ContentField("Port on remote host", text: remote, in: context))
    let start = ContentAction("Start Forward", in: context) {
      guard let first = UInt16(local.value), let second = UInt16(remote.value), first > 0,
        second > 0
      else { return }
      context.dismiss()
      submit(first, second, direction.value == 1)
    }
    stack.append(
      ObservedContent(
        reading: { (UInt16(local.value) ?? 0) > 0 && (UInt16(remote.value) ?? 0) > 0 },
        render: { valid in
          start.isEnabled = valid && context.isEnabled
          return start
        }))
    return NativeScrollPane(content: stack)
  }
}

/// An operation on a specific provider instance.
public enum RemoteHostOperation: Codable, Equatable, Sendable {
  /// Start an instance of this type and connect Omni.
  case launch(String)
  /// Restart the instance, preserving its known type when available.
  case restart(String?)
  /// Apply a provider extension period.
  case extend(String)
  /// Stop the provider machine gracefully.
  case stop
  /// Start the existing machine using its configured flavor, then connect Omni.
  case start(String?)
  /// Start the machine without registering Omni.
  case powerOn(String?)
  /// Keep a loopback-only SSH port forward open while Omni is running.
  case forward(local: UInt16, remote: UInt16, reverse: Bool)
  /// Connect Omni to an already running machine.
  case connect
  /// Run one installed provider tool.
  case tool(id: String, title: String)

  var label: String {
    switch self {
    case .launch: "Launch"
    case .restart: "Restart"
    case .extend: "Extend"
    case .start: "Start and connect"
    case .powerOn: "Start"
    case .forward: "Forward port"
    case .connect: "Connect Omni"
    case .stop: "Stop"
    case .tool(_, let title): title
    }
  }

  var instanceType: String? {
    switch self {
    case .launch(let size): size
    case .start(let size), .powerOn(let size), .restart(let size): size
    default: nil
    }
  }

  var detail: String? {
    switch self {
    case .launch(let size), .extend(let size): size
    case .restart(let size), .powerOn(let size), .start(let size): size
    case .forward(let local, let remote, let reverse):
      reverse ? "Host \(remote) → Mac \(local)" : "Mac \(local) → host \(remote)"
    case .stop, .tool, .connect: nil
    }
  }
}

/// Metadata reported by the local CLI terminal.
public enum RemoteHostEvent: Sendable {
  /// SSH reached this hostname.
  case hostname(String)
  /// The local command finished with this exit status.
  case exited(UInt32?)
}

struct RemoteHostRecord: Identifiable, Codable {
  let id: UUID
  let serverKey: String
  let provider: String
  let name: String
  let operation: RemoteHostOperation
  let date: Date
  var hostname: String?
  var exitCode: UInt32?
  var couldNotStart = false

  var displayName: String { name.isEmpty ? "Default instance" : name }

  func status(active: Bool) -> String {
    if couldNotStart { return "Couldn’t start" }
    if let exitCode { return exitCode == 0 ? "Completed" : "Failed (exit \(exitCode))" }
    if active { return hostname == nil ? "In progress" : "SSH connected" }
    return "Terminal ended"
  }
}

/// A command's terminal can be attached to one sheet at a time.
@Observable final class RemoteHostTerminal: Identifiable {
  let id: UUID
  let content: NativeView
  var presentedBy: UUID?

  init(id: UUID, content: NativeView) {
    self.id = id
    self.content = content
  }
}

/// Local history and the processes that must survive dismissing a host manager.
@Observable public final class RemoteHostLaunchHistory {
  /// Shared across the Mac app's server windows.
  public static let shared = RemoteHostLaunchHistory()
  private let defaults: UserDefaults
  private let key = "omnigent.remoteHostOperations.v1"
  private var records: [RemoteHostRecord] = []
  private(set) var terminals: [UUID: RemoteHostTerminal] = [:]
  private(set) var storageError: String?

  /// Reads previously recorded operations from this preferences store.
  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: key) {
      do { records = try PropertyListDecoder().decode([RemoteHostRecord].self, from: data) } catch {
        storageError = "Couldn’t read host history. \(error.localizedDescription)"
      }
    }
  }

  func records(for server: URL) -> [RemoteHostRecord] {
    let key = Self.serverKey(server)
    return records.filter { $0.serverKey == key }
  }

  func start(
    _ operation: RemoteHostOperation, name: String, server: URL, provider: RemoteHostProvider
  ) throws -> RemoteHostTerminal {
    if records.contains(where: { record in
      guard record.provider == provider.name, record.name == name,
        record.exitCode == nil, terminals[record.id] != nil
      else { return false }
      switch (record.operation, operation) {
      case (
        .forward(let local, let remote, let reverse),
        .forward(let otherLocal, let otherRemote, let otherReverse)
      ):
        return reverse == otherReverse && (reverse ? remote == otherRemote : local == otherLocal)
      case (.forward, _), (_, .forward), (.tool, _), (_, .tool): return false
      case (.extend, .extend): return true
      case (.extend, _), (_, .extend): return false
      default: return record.hostname == nil
      }
    }) {
      throw BusyInstance()
    }
    let record = RemoteHostRecord(
      id: UUID(), serverKey: Self.serverKey(server), provider: provider.name,
      name: name, operation: operation, date: .now)
    records.insert(record, at: 0)
    save()
    do {
      let view = try provider.run(operation, name, server) { [weak self] event in
        self?.received(event, id: record.id)
      }
      let terminal = RemoteHostTerminal(id: record.id, content: view)
      if records.first(where: { $0.id == record.id })?.exitCode == nil {
        terminals[record.id] = terminal
      }
      return terminal
    } catch {
      if let index = records.firstIndex(where: { $0.id == record.id }) {
        records[index].couldNotStart = true
        save()
      }
      throw error
    }
  }

  func end(_ id: UUID) { terminals.removeValue(forKey: id) }

  private func received(_ event: RemoteHostEvent, id: UUID) {
    guard let index = records.firstIndex(where: { $0.id == id }) else { return }
    switch event {
    case .hostname(let value): records[index].hostname = value
    case .exited(let code):
      records[index].exitCode = code
      // Ghostty must return from the callback before its last owner frees the surface.
      Task { @MainActor in self.end(id) }
    }
    save()
  }

  private struct BusyInstance: LocalizedError {
    var errorDescription: String? { "An operation is already in progress on this instance." }
  }

  private func save() {
    guard storageError == nil else { return }
    do { defaults.set(try PropertyListEncoder().encode(records), forKey: key) } catch {
      storageError = "Couldn’t save host history. \(error.localizedDescription)"
    }
  }

  private static func serverKey(_ server: URL) -> String {
    // The complete endpoint distinguishes workspaces. Keep query values out of preferences.
    Data(SHA256.hash(data: Data(server.absoluteString.utf8))).base64EncodedString()
  }
}
