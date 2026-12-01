public import Foundation
import Observation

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
