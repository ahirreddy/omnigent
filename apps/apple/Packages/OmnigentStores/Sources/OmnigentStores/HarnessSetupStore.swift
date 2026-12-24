import Foundation
public import Observation
public import OmnigentCoreFFI

/// Harness setup on one server: the server's setup steps, the hosts' readiness, installing a
/// harness and writing its credential. Writes are never retried; their failures are kept for
/// the sheet. A successful write replaces the host's readiness with the server's answer.
@Observable
public final class HarnessSetupStore {
  /// The setup features, steps and hosts.
  public private(set) var catalog: CreationLoad<HarnessSetupCatalog> = .idle
  /// `host/harness` keys with an install in flight.
  public private(set) var installing: Set<String> = []
  /// A credential write is in flight.
  public private(set) var isSavingCredential = false
  /// Credentials found on each host, by host id.
  public private(set) var detected: [String: CreationLoad<[DetectedCredential]>] = [:]
  @ObservationIgnored private var detectionReads: [String: UUID] = [:]
  @ObservationIgnored private var detectionTimes: [String: ContinuousClock.Instant] = [:]
  /// The last write's failure.
  public private(set) var error: CoreError?
  /// What the last write did, for the sheet ("Codex is ready on Mac.").
  public private(set) var notice: String?

  /// The last failed account probe on each host. The previously reported accounts stay visible.
  public private(set) var accountErrors: [String: CoreError] = [:]
  @ObservationIgnored private var accountProbes: [String: UUID] = [:]
  private let accountIsCurrent: @MainActor () -> Bool
  let core: ClientCore

  /// Each harness's MCP servers, skills and plugins, by host and harness.
  public private(set) var catalogs: [String: CreationLoad<HarnessInventoryRecord>] = [:]
  /// MCP switch changes in flight and the state each asks for, by ``mcpToolsKey(_:_:_:)``.
  public internal(set) var mcpSwitching: [String: Bool] = [:]
  /// The last MCP switch change the host refused.
  public internal(set) var mcpSwitchError: CoreError?
  /// Skill pages read, by host, harness and skill.
  public private(set) var skillContents: [String: CreationLoad<SkillContentRecord>] = [:]
  /// MCP servers' tools as their hosts probed them, by host, harness and server row.
  public internal(set) var mcpTools: [String: CreationLoad<McpToolsRead>] = [:]

  init(core: ClientCore, accountIsCurrent: @escaping @MainActor () -> Bool) {
    self.core = core
    self.accountIsCurrent = accountIsCurrent
  }

  /// Reads `harness`'s MCP servers, skills and plugins on `hostID`; a reread keeps the lists
  /// showing until it lands.
  public func loadCatalog(harness: String, hostID: String) async {
    let key = Self.key(hostID, harness)
    if catalogs[key]?.value == nil { catalogs[key] = .loading }
    do {
      catalogs[key] = .loaded(try await core.harnessCatalog(hostId: hostID, harness: harness))
    } catch {
      catalogs[key] = .failed(coreError(error))
    }
  }

  /// Reads a skill's contents for its page; each opening reads it again, as the web does.
  /// - Parameters:
  ///   - name: The skill (`plugin:skill` for a plugin's).
  ///   - sourceID: A plugin skill's id.
  ///   - harness: The harness.
  ///   - hostID: The host.
  public func loadSkill(_ name: String, sourceID: String?, harness: String, hostID: String) async {
    let key = Self.skillKey(hostID, harness, name)
    skillContents[key] = .loading
    do {
      skillContents[key] = .loaded(
        try await core.harnessSkillContent(
          hostId: hostID, harness: harness, name: name, sourceId: sourceID))
    } catch {
      skillContents[key] = .failed(coreError(error))
    }
  }

  /// The key of a skill's page.
  public static func skillKey(_ hostID: String, _ harness: String, _ name: String) -> String {
    "\(hostID)/\(harness)/\(name)"
  }

  /// Reads the catalog; the hosts' readiness comes with it.
  public func load() async {
    if catalog.value == nil { catalog = .loading }
    do {
      catalog = .loaded(try await core.harnessSetupCatalog())
    } catch {
      catalog = .failed(coreError(error))
    }
  }

  /// The selected host when its current inventory supports an online account probe.
  public func accountProbeHost(_ hostID: String?) -> String? {
    guard accountIsCurrent(), let hostID, let loaded = catalog.value, loaded.harnessInstall,
      let host = loaded.hosts.first(where: { $0.hostId == hostID }),
      host.accountsSupported, host.status == "online"
    else { return nil }
    return hostID
  }

  /// Refreshes the host's non-secret account labels, coalescing overlapping requests.
  public func refreshAccounts(hostID: String) async {
    guard accountProbeHost(hostID) != nil, accountProbes[hostID] == nil else { return }
    let token = UUID()
    accountProbes[hostID] = token
    defer { if accountProbes[hostID] == token { accountProbes[hostID] = nil } }
    do {
      let snapshot = try await core.refreshHarnessAccounts(hostId: hostID)
      guard accountProbes[hostID] == token, accountProbeHost(hostID) != nil else { return }
      accountErrors[hostID] = nil
      if let snapshot { apply(snapshot, hostID: hostID) }
    } catch {
      guard accountProbes[hostID] == token, accountProbeHost(hostID) != nil else { return }
      accountErrors[hostID] = coreError(error)
    }
  }

  /// The setup sheet for `harness` on `hostID`, once the catalog loaded.
  /// - Parameters:
  ///   - harness: The harness id.
  ///   - hostID: The host.
  /// - Returns: The plan, or `nil` before the catalog loads.
  public func plan(harness: String, hostID: String) -> HarnessSetupPlan? {
    catalog.value.map { harnessSetupPlan(catalog: $0, harness: harness, hostId: hostID) }
  }

  /// The selected host’s credential choices; nil when this host cannot authenticate the harness.
  public func authenticationChoices(harness: String, hostID: String)
    -> HarnessAuthenticationChoices?
  {
    guard accountIsCurrent(), let catalog = catalog.value else { return nil }
    return harnessAuthenticationChoices(
      catalog: catalog, harness: harness, hostId: hostID,
      detected: detected[hostID]?.value)
  }

  /// Drives sign-in and readiness checks for a setup sheet on this connection.
  public func authenticationFlow() -> HarnessFixStore {
    HarnessFixStore(core: core, setup: self)
  }

  /// The Settings harness list for `hostID`.
  /// - Parameter hostID: The host.
  /// - Returns: Every harness, or none before the catalog loads.
  public func inventory(hostID: String) -> [HarnessInventoryRow] {
    guard let catalog = catalog.value else { return [] }
    let rows = harnessInventory(catalog: catalog, hostId: hostID)
    guard catalog.harnessInstall else { return rows }
    return rows.map { row in
      guard row.ready, let detail = detail(harness: row.harness, name: row.name, hostID: hostID)
      else { return row }
      var configured = row
      configured.status = detail.status
      return configured
    }
  }

  /// Whether `harness` is installing on `hostID`.
  public func isInstalling(harness: String, hostID: String) -> Bool {
    installing.contains(Self.key(hostID, harness))
  }

  /// Installs `harness` on `hostID`, then applies the host's refreshed readiness.
  /// - Parameters:
  ///   - harness: The harness id.
  ///   - label: Its name, for the notice.
  ///   - hostID: The host.
  public func install(harness: String, label: String, hostID: String) async {
    let key = Self.key(hostID, harness)
    guard !installing.contains(key) else { return }
    installing.insert(key)
    error = nil
    notice = nil
    defer { installing.remove(key) }
    do {
      let readiness = try await core.installHarness(hostId: hostID, harness: harness)
      apply(readiness, hostID: hostID)
      notice =
        isReady(harness, in: readiness)
        ? "\(label) is ready on \(hostName(hostID))."
        : "\(label) is installed on \(hostName(hostID)). One more step to finish setup."
    } catch {
      self.error = coreError(error)
    }
  }

  /// Writes a credential for `harness` on `hostID`, then applies the refreshed readiness.
  /// - Parameters:
  ///   - input: The key, gateway or detected credential.
  ///   - harness: The harness id.
  ///   - label: Its name, for the notice.
  ///   - hostID: The host.
  /// - Returns: Whether the harness is ready now (a saved credential can leave it not ready).
  @discardableResult
  public func storeCredential(
    _ input: HarnessCredentialInput, harness: String, label: String, hostID: String
  ) async -> Bool {
    guard !isSavingCredential else { return false }
    isSavingCredential = true
    error = nil
    notice = nil
    defer { isSavingCredential = false }
    do {
      let readiness = try await core.storeHarnessCredential(
        hostId: hostID, harness: harness, input: input)
      apply(readiness, hostID: hostID)
      detectionReads[hostID] = nil
      detected[hostID] = nil
      let ready = isReady(harness, in: readiness)
      notice =
        ready
        ? "\(label) is ready on \(hostName(hostID))."
        : "Saved, but \(label) still needs setup on \(hostName(hostID)). Try another option."
      return ready
    } catch {
      self.error = coreError(error)
      return false
    }
  }

  /// Reads non-secret credential descriptors. A fresh result can serve another setup sheet.
  public func loadDetected(hostID: String) async {
    await loadDetected(hostID: hostID, now: .now)
  }

  func loadDetected(hostID: String, now: ContinuousClock.Instant) async {
    guard accountIsCurrent(), detected[hostID] != .loading else { return }
    if case .loaded = detected[hostID], let last = detectionTimes[hostID],
      last.duration(to: now) < .seconds(30)
    {
      return
    }
    let read = UUID()
    detectionReads[hostID] = read
    defer {
      if detectionReads[hostID] == read {
        detectionReads[hostID] = nil
        if detected[hostID] == .loading { detected[hostID] = nil }
      }
    }
    detected[hostID] = .loading
    do {
      let result = try await core.detectedCredentials(hostId: hostID)
      guard accountIsCurrent(), detectionReads[hostID] == read else { return }
      detectionTimes[hostID] = now
      detected[hostID] = .loaded(result)
    } catch {
      guard accountIsCurrent(), detectionReads[hostID] == read else { return }
      detected[hostID] = .failed(coreError(error))
    }
  }

  /// Clears the last write's failure and notice (the sheet closed).
  public func dismissMessages() {
    error = nil
    notice = nil
  }

  /// Applies what a sign-in, sign-out, update or refresh reported for `hostID`.
  /// - Parameters:
  ///   - snapshot: The host's reported readiness and accounts.
  ///   - hostID: The host.
  public func apply(_ snapshot: HarnessHostSnapshot, hostID: String) {
    // A completed sign-in or sign-out supersedes an account read that began before it.
    accountProbes[hostID] = nil
    accountErrors[hostID] = nil
    guard let current = catalog.value else { return }
    let updated = harnessSetupCatalogApplyingSnapshot(
      catalog: current, hostId: hostID, snapshot: snapshot)
    if updated != current { catalog = .loaded(updated) }
  }

  /// The details of `harness` on `hostID`, once the catalog loaded.
  /// - Parameters:
  ///   - harness: The harness id.
  ///   - name: Its display name.
  ///   - hostID: The host.
  /// - Returns: The details, or `nil` before the catalog loads or for an unknown host.
  public func detail(harness: String, name: String, hostID: String) -> HarnessDetail? {
    catalog.value.flatMap {
      harnessDetail(catalog: $0, harness: harness, name: name, hostId: hostID)
    }
  }

  private func apply(_ readiness: [HarnessAvailabilityEntry], hostID: String) {
    guard let current = catalog.value else { return }
    catalog = .loaded(
      harnessSetupCatalogApplying(catalog: current, hostId: hostID, harnesses: readiness))
  }

  private func isReady(_ harness: String, in readiness: [HarnessAvailabilityEntry]) -> Bool {
    readiness.first { $0.harness == harness }?.availability == .ready
  }

  private func hostName(_ hostID: String) -> String {
    catalog.value?.hosts.first { $0.hostId == hostID }?.name ?? "the host"
  }

  private static func key(_ hostID: String, _ harness: String) -> String {
    "\(hostID)/\(harness)"
  }
}

extension ConnectionStore {
  /// Harness setup for this server: a new store each time a setup sheet or Settings opens.
  /// - Returns: The store, or `nil` without a core.
  public func harnessSetup() -> HarnessSetupStore? {
    guard let core else { return nil }
    let accountID = connectedServer?.accountId
    return HarnessSetupStore(core: core) {
      accountID != nil && self.connectedServer?.accountId == accountID
    }
  }
}

extension HarnessSetupStore {
  // MARK: - MCP Tools

  // The harness page's MCP tool probe: an opened row asks its host to connect to the server and
  // list its tools, kept for the session as the web keeps its probe for five minutes.
  /// The key of a server's probe.
  public static func mcpToolsKey(_ hostID: String, _ harness: String, _ serverID: String)
    -> String
  {
    "\(hostID)/\(harness)/\(serverID)"
  }

  /// Probes `server`'s tools on `hostID` unless a probe answered or runs; a failed or busy one
  /// runs again, as the web retries a reopened row.
  /// - Parameters:
  ///   - server: The row.
  ///   - harness: The harness id.
  ///   - hostID: The host.
  public func loadMcpTools(_ server: InventoryMcpServer, harness: String, hostID: String) async {
    guard let family = harnessInventoryFamily(harness: harness) else { return }
    let key = Self.mcpToolsKey(hostID, harness, server.id)
    switch mcpTools[key] {
    case .loading: return
    case .loaded(.probed), .loaded(.routeMissing), .loaded(.hostOutdated): return
    default: break
    }
    mcpTools[key] = .loading
    do {
      mcpTools[key] = .loaded(
        try await core.mcpServerTools(
          hostId: hostID, harness: family, server: server.name, plugin: server.plugin,
          sourceId: server.sourceId))
    } catch {
      mcpTools[key] = .failed(coreError(error))
    }
  }

  /// Turns `server` on or off for Omnigent sessions of `harness` on `hostID`, then reads the
  /// harness's lists again; the row shows the asked state until the host answers.
  public func setMcpServerEnabled(
    _ server: InventoryMcpServer, enabled: Bool, harness: String, hostID: String
  ) async {
    let key = Self.mcpToolsKey(hostID, harness, server.id)
    guard mcpSwitching[key] == nil else { return }
    mcpSwitching[key] = enabled
    mcpSwitchError = nil
    do {
      _ = try await core.setMcpServerEnabled(hostId: hostID, server: server, enabled: enabled)
      await loadCatalog(harness: harness, hostID: hostID)
    } catch {
      mcpSwitchError = coreError(error)
    }
    mcpSwitching[key] = nil
  }
}
