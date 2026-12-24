import Foundation
public import Observation
public import OmnigentCoreFFI

/// Harness setup on one server.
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

  /// Reads `harness`'s MCP servers, skills and plugins on `hostID`.
  public func loadCatalog(harness: String, hostID: String) async {
    let key = Self.key(hostID, harness)
    await loadEntry(on: self, \.catalogs, for: key, options: .keepExisting) {
      try await core.harnessCatalog(hostId: hostID, harness: harness)
    }
  }

  /// Reads a skill's contents for its page; each opening reads it again, as the web does.
  public func loadSkill(_ name: String, sourceID: String?, harness: String, hostID: String) async {
    let key = Self.skillKey(hostID, harness, name)
    await loadEntry(on: self, \.skillContents, for: key) {
      try await core.harnessSkillContent(
        hostId: hostID, harness: harness, name: name, sourceId: sourceID)
    }
  }

  /// The key of a skill's page.
  public static func skillKey(_ hostID: String, _ harness: String, _ name: String) -> String {
    "\(hostID)/\(harness)/\(name)"
  }

  /// Reads the catalog; the hosts' readiness comes with it.
  public func load() async {
    await loadSlot(on: self, \.catalog, options: .keepExisting) {
      try await core.harnessSetupCatalog()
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
  public func authenticationFlow() -> HarnessFixStore { HarnessFixStore(core: core, setup: self) }

  /// The Settings harness list for `hostID`.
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
  public func install(harness: String, label: String, hostID: String) async {
    await withBusyKey(on: self, \.installing, key: Self.key(hostID, harness), error: \.error) {
      error = nil
      notice = nil
      let readiness = try await core.installHarness(hostId: hostID, harness: harness)
      let host = hostName(hostID)
      _ = applyReadiness(
        readiness, harness: harness, hostID: hostID,
        readyNotice: "\(label) is ready on \(host).",
        pendingNotice: "\(label) is installed on \(host). One more step to finish setup.")
    }
  }

  /// Writes a credential for `harness` on `hostID`, then applies the refreshed readiness.
  @discardableResult
  public func storeCredential(
    _ input: HarnessCredentialInput, harness: String, label: String, hostID: String
  ) async -> Bool {
    await performSaving(on: self, busy: \.isSavingCredential, error: \.error, rejectIfBusy: true) {
      notice = nil
      let readiness = try await core.storeHarnessCredential(
        hostId: hostID, harness: harness, input: input)
      detectionReads[hostID] = nil
      detected[hostID] = nil
      let host = hostName(hostID)
      return applyReadiness(
        readiness, harness: harness, hostID: hostID,
        readyNotice: "\(label) is ready on \(host).",
        pendingNotice: "Saved, but \(label) still needs setup on \(host). Try another option.")
    } ?? false
  }

  private func applyReadiness(
    _ readiness: [HarnessAvailabilityEntry], harness: String, hostID: String,
    readyNotice: String, pendingNotice: String
  ) -> Bool {
    apply(readiness, hostID: hostID)
    let ready = isReady(harness, in: readiness)
    notice = ready ? readyNotice : pendingNotice
    return ready
  }

  /// Reads non-secret credential descriptors. A fresh result can serve another setup sheet.
  public func loadDetected(hostID: String) async { await loadDetected(hostID: hostID, now: .now) }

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
    let result: CreationLoad<[DetectedCredential]> = await .fetch {
      try await core.detectedCredentials(hostId: hostID)
    }
    guard accountIsCurrent(), detectionReads[hostID] == read else { return }
    if result.isLoaded { detectionTimes[hostID] = now }
    detected[hostID] = result
  }

  /// Clears the last write's failure and notice (the sheet closed).
  public func dismissMessages() {
    error = nil
    notice = nil
  }

  /// Applies what a sign-in, sign-out, update or refresh reported for `hostID`.
  public func apply(_ snapshot: HarnessHostSnapshot, hostID: String) {
    accountProbes[hostID] = nil
    accountErrors[hostID] = nil
    guard let current = catalog.value else { return }
    let updated = harnessSetupCatalogApplyingSnapshot(
      catalog: current, hostId: hostID, snapshot: snapshot)
    if updated != current { catalog = .loaded(updated) }
  }

  /// The details of `harness` on `hostID`, once the catalog loaded.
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

  private static func key(_ hostID: String, _ harness: String) -> String { "\(hostID)/\(harness)" }

  // MARK: - MCP Tools

  /// The key of a server's probe.
  public static func mcpToolsKey(_ hostID: String, _ harness: String, _ serverID: String)
    -> String
  {
    "\(hostID)/\(harness)/\(serverID)"
  }

  /// Probes `server`'s tools on `hostID` unless a probe answered or runs.
  public func loadMcpTools(_ server: InventoryMcpServer, harness: String, hostID: String) async {
    guard let family = harnessInventoryFamily(harness: harness) else { return }
    let key = Self.mcpToolsKey(hostID, harness, server.id)
    switch mcpTools[key] {
    case .loading, .loaded(.probed), .loaded(.routeMissing), .loaded(.hostOutdated): return
    default: break
    }
    await loadEntry(on: self, \.mcpTools, for: key) {
      try await core.mcpServerTools(
        hostId: hostID, harness: family, server: server.name, plugin: server.plugin,
        sourceId: server.sourceId)
    }
  }

  /// Turns `server` on or off for Omnigent sessions of `harness` on `hostID`.
  public func setMcpServerEnabled(
    _ server: InventoryMcpServer, enabled: Bool, harness: String, hostID: String
  ) async {
    let key = Self.mcpToolsKey(hostID, harness, server.id)
    guard mcpSwitching[key] == nil else { return }
    mcpSwitching[key] = enabled
    mcpSwitchError = nil
    defer { mcpSwitching[key] = nil }
    do {
      _ = try await core.setMcpServerEnabled(hostId: hostID, server: server, enabled: enabled)
      await loadCatalog(harness: harness, hostID: hostID)
    } catch {
      mcpSwitchError = coreError(error)
    }
  }
}

extension ConnectionStore {
  /// Harness setup for this server: a new store each time a setup sheet or Settings opens.
  public func harnessSetup() -> HarnessSetupStore? {
    guard let core else { return nil }
    let accountID = connectedServer?.accountId
    return HarnessSetupStore(core: core) {
      accountID != nil && self.connectedServer?.accountId == accountID
    }
  }
}
