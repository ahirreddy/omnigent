public import Foundation
import Observation
import SwiftUI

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

struct RemoteHostAliasDetail: View {
  let alias: RemoteHostAlias
  var showsName = true

  var body: some View {
    VStack(alignment: .leading) {
      if showsName { Text(alias.id).textSelection(.enabled) }
      Text(label).font(.caption).foregroundStyle(.secondary)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("remote-host-alias-\(alias.id)")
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
