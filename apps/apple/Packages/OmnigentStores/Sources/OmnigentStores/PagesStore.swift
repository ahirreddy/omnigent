import Foundation
public import Observation
public import OmnigentCoreFFI
import os

/// Where an Inbox reply stands.
public enum ReplyState: Equatable, Sendable {
  case sending
  case sent(since: Int64)
  case failed(CoreError)
}

enum OfferedPagesRead: Equatable {
  case read
  case failed(CoreError)
  case superseded
}

/// The top-level pages beside the sessions.
@Observable
public final class PagesStore {
  private(set) var advertisedPages: ServerPages?
  private let deviceFeatures: DeviceUIFeaturePreferences
  /// Why the last read of ``offered`` failed; `nil` once one succeeds.
  public private(set) var offeredError: CoreError?
  /// Why no pages show: the read failed and none were read before.
  public var offeredReadFailure: CoreError? { offered == nil ? offeredError : nil }
  /// The caller's automations.
  public private(set) var automations: CreationLoad<[Automation]> = .idle
  /// Automations with a write in flight.
  public private(set) var busyAutomationIDs: Set<String> = []
  /// The last failed automation write, until dismissed.
  public internal(set) var automationError: CoreError?
  /// The agents an automation can run and the hosts it can pin.
  public private(set) var automationCatalog: CreationLoad<CreationCatalog> = .idle
  /// The projects an automation can file its sessions into.
  public private(set) var automationProjects: CreationLoad<[ProjectSummary]> = .idle
  /// The models a host offers an agent, by ``modelsKey(agentID:hostID:)``.
  public internal(set) var automationModels: [String: CreationLoad<[ModelChoice]>] = [:]
  /// A new sandbox's model previews, by ``sandboxModelsKey(agentID:provider:)``.
  public internal(set) var automationSandboxModels: [String: CreationLoad<SandboxModelPreview>] =
    [:]
  /// Each automation's run history, by automation.
  public private(set) var automationRuns: [String: CreationLoad<[AutomationRun]>] = [:]
  /// The automations others shared with the caller, as far as paged.
  public internal(set) var sharedAutomations: CreationLoad<[Automation]> = .idle
  /// The next page of ``sharedAutomations``; `nil` on the last.
  public internal(set) var sharedAutomationsCursor: String?
  /// A further page of ``sharedAutomations`` is being read.
  public internal(set) var isLoadingMoreSharedAutomations = false
  /// The PRs each run created or worked on, by automation and then run.
  public internal(set) var automationRunPullRequests: [String: [String: RunPullRequests]] = [:]
  /// The run Run now last started, by automation, for its history to highlight.
  public var startedRuns: [String: String] = [:]
  /// The plan each run follows, by automation and then run.
  public internal(set) var automationRunSteps: [String: [String: AutomationRunSteps]] = [:]
  /// Who each automation is shared with, by automation.
  public internal(set) var automationGrants: [String: CreationLoad<[AutomationGrant]>] = [:]
  /// A share change is in flight.
  public internal(set) var isSavingAutomationGrant = false
  /// The last failed share change, until the sheet closes.
  public internal(set) var automationGrantError: CoreError?
  /// The MCP services an automation's runs can start with.
  public internal(set) var automationMcpServices: CreationLoad<[McpServiceRecord]> = .idle
  /// The hosts that deliver long session messages.
  public internal(set) var longMessageHosts: CreationLoad<Set<String>> = .idle
  /// A session a menu asked to make an automation from, for the Automations page to open.
  public internal(set) var pendingAutomationSource: AutomationSource?
  /// The caller's spend.
  public private(set) var usage: CreationLoad<UsageReport> = .idle
  /// File comments by session, for sessions that report some.
  public private(set) var comments: [String: [FileComment]] = [:]
  /// Sessions whose comments could not be read.
  public private(set) var commentErrors: [String: CoreError] = [:]
  /// Comments the user opened or dismissed from the Inbox.
  public private(set) var seenCommentIDs: Set<String> = []
  /// Inbox replies by session.
  public private(set) var replies: [String: ReplyState] = [:]
  /// Unread sessions' latest agent output, by session.
  public private(set) var latestOutputs: [String: LatestOutput] = [:]
  /// Sessions whose latest output could not be read.
  public private(set) var outputErrors: [String: CoreError] = [:]
  /// Inbox comment and reply reads in flight.
  public private(set) var inboxReads = 0
  /// The Inbox is still reading comments or latest replies.
  public var isReadingInbox: Bool { inboxReads > 0 }
  /// Agent-posted Inbox items and automation failures that made no session.
  public let feeds: InboxFeedsStore
  /// The automation the Automations page should open, as the Inbox's Open automation asks.
  public var requestedAutomationID: String?
  /// The requested automation opens on its share sheet (a session's managed-sharing notice).
  public var requestedAutomationShare = false

  let core: ClientCore
  private let defaults: UserDefaults
  private var seenKey: String?
  private var commentCounts: [String: UInt64] = [:]
  private var outputStamps: [String: Int64] = [:]
  private(set) var offeredOwner: String?
  private var offeredReads = 0
  private var reportedTimezone: String?

  init(core: ClientCore, defaults: UserDefaults = .standard) {
    self.core = core
    self.defaults = defaults
    deviceFeatures =
      defaults === UserDefaults.standard ? .shared : DeviceUIFeaturePreferences(defaults)
    feeds = InboxFeedsStore(core: core, defaults: defaults)
  }

  func readOffered() async -> OfferedPagesRead {
    offeredReads += 1
    let read = offeredReads
    do {
      let pages = try await core.serverPages()
      guard read == offeredReads else { return .superseded }
      advertisedPages = pages
      offeredError = nil
      // Every read that lands records the zone, whichever caller started it, without waiting.
      Task { await reportAutomationTimezone(TimeZone.current.identifier) }
      return .read
    } catch {
      guard read == offeredReads else { return .superseded }
      let error = coreError(error)
      offeredError = error
      return .failed(error)
    }
  }

  func offeredBelong(to owner: String) {
    guard owner != offeredOwner else { return }
    offeredOwner = owner
    offeredReads += 1
    advertisedPages = nil
    if let featureServer { deviceFeatures.load(featureServer) }
    offeredError = nil
    feeds.reset()
  }

  /// Reads the Inbox feeds this server offers: agent-posted items and automation failures.
  public func refreshInboxFeeds() async {
    guard let offered else { return }
    // The advisor's tab follows its settings, so they come before the items.
    if offered.advisor { await feeds.advisor.loadSettings() }
    if offered.inboxItems { await feeds.refreshItems() }
    if offered.automationInbox { await feeds.refreshFailures() }
  }

  // MARK: Automations

  /// Reads the automations; a reload keeps the list on screen until it lands.
  public func loadAutomations() async {
    await loadSlot(on: self, \.automations, options: .keepExisting) { try await core.automations() }
  }

  /// Creates an automation, or saves the edits of `saved`.
  @discardableResult
  public func saveAutomation(_ draft: AutomationDraft, editing saved: Automation?) async -> Bool {
    await writeAutomation(saved?.id) { core in
      if let saved {
        _ = try await core.updateAutomation(saved: saved, draft: draft)
      } else {
        _ = try await core.createAutomation(draft: draft)
      }
    }
  }

  /// Reads `id`'s run history; a reload keeps the runs on screen until it lands.
  public func loadAutomationRuns(_ id: String) async {
    await loadEntry(on: self, \.automationRuns, for: id, options: .keepExisting) {
      try await core.automationRuns(id: id)
    }
  }

  /// Reads the projects an automation can use, unless they are loaded.
  public func loadAutomationProjects() async {
    await loadSlot(on: self, \.automationProjects, options: .skipIfLoaded) {
      try await core.projects()
    }
  }

  /// Pauses or resumes `id`.
  @discardableResult
  public func setAutomationPaused(_ id: String, _ paused: Bool) async -> Bool {
    await writeAutomation(id) { _ = try await $0.setAutomationPaused(id: id, paused: paused) }
  }

  /// Starts a run of `id` now.
  @discardableResult
  public func runAutomation(_ id: String) async -> Bool {
    await writeAutomation(id) { startedRuns[id] = try await $0.startAutomationRun(id: id) }
  }

  /// Deletes `id`; its sessions stay.
  @discardableResult
  public func deleteAutomation(_ id: String) async -> Bool {
    await writeAutomation(id) { try await $0.deleteAutomation(id: id) }
  }

  /// Reads the agents and hosts an automation can use, unless they are loaded.
  public func loadAutomationCatalog() async {
    await loadSlot(on: self, \.automationCatalog, options: .skipIfLoaded) {
      try await core.creationCatalog()
    }
  }

  private func writeAutomation(_ id: String?, _ operation: (ClientCore) async throws -> Void)
    async -> Bool
  {
    await writeAutomationValue(id, operation) != nil
  }

  private func writeAutomationValue<Value>(
    _ id: String?, _ operation: (ClientCore) async throws -> Value
  ) async -> Value? {
    if let id { guard busyAutomationIDs.insert(id).inserted else { return nil } }
    defer { if let id { busyAutomationIDs.remove(id) } }
    let result: Value
    do {
      result = try await operation(core)
      automationError = nil
    } catch {
      automationError = coreError(error)
      return nil
    }
    await loadAutomations()
    return result
  }

  // MARK: Usage

  /// Reads the spend report.
  public func loadUsage() async {
    await loadSlot(on: self, \.usage, options: .keepExisting) { try await core.usageReport() }
  }

  // MARK: Inbox

  /// Reads the comments of every listed session whose comment count changed since its last read.
  public func refreshComments(_ sessions: [SessionSummary]) async {
    let counts = sessions.filter { !$0.isArchived && $0.commentsCount > 0 }
      .keyedFirst { ($0.id, $0.commentsCount) }
    await refreshInboxEntries(
      wanted: counts, values: \.comments, errors: \.commentErrors, stamps: \.commentCounts
    ) { try await core.sessionComments(sessionId: $0) }
  }

  /// Reads the latest output of each of `sessions` whose activity changed since its last read.
  public func refreshLatestOutputs(_ sessions: [SessionSummary]) async {
    await refreshInboxEntries(
      wanted: sessions.keyedFirst { ($0.id, $0.updatedAt) }, values: \.latestOutputs,
      errors: \.outputErrors, stamps: \.outputStamps
    ) { try await core.latestOutput(sessionId: $0) }
  }

  private func refreshInboxEntries<Stamp: Equatable, Value>(
    wanted: [String: Stamp],
    values: ReferenceWritableKeyPath<PagesStore, [String: Value]>,
    errors: ReferenceWritableKeyPath<PagesStore, [String: CoreError]>,
    stamps: ReferenceWritableKeyPath<PagesStore, [String: Stamp]>,
    fetch: (String) async throws -> Value?
  ) async {
    for id in self[keyPath: values].keys where wanted[id] == nil { self[keyPath: values][id] = nil }
    for id in self[keyPath: errors].keys where wanted[id] == nil { self[keyPath: errors][id] = nil }
    self[keyPath: stamps] = self[keyPath: stamps].filter { wanted[$0.key] != nil }
    let stale = wanted.sorted(by: { $0.key < $1.key }).filter { id, stamp in
      self[keyPath: stamps][id] != stamp || self[keyPath: errors][id] != nil
    }
    if stale.isEmpty { return }
    inboxReads += 1
    defer { inboxReads -= 1 }
    for (id, stamp) in stale {
      self[keyPath: stamps][id] = stamp
      do {
        let value = try await fetch(id)
        self[keyPath: values][id] = value
        self[keyPath: errors][id] = nil
      } catch {
        self[keyPath: errors][id] = coreError(error)
      }
    }
  }

  /// The comments the Inbox lists: open, by someone else, unseen; newest first.
  public func unseenComments(viewerID: String?) -> [FileComment] {
    commentInbox(
      comments: comments.values.flatMap { $0 }, seenIds: Array(seenCommentIDs), viewerId: viewerID)
  }

  /// Loads the comments already seen on this device for `key` (one server and user).
  public func bindSeenComments(key: String) {
    guard seenKey != key else { return }
    seenKey = key
    seenCommentIDs = Set(defaults.stringArray(forKey: key) ?? [])
  }

  /// Marks a comment seen on this device, which takes it out of the Inbox.
  public func markCommentSeen(_ id: String) {
    guard seenCommentIDs.insert(id).inserted, let seenKey else { return }
    defaults.set(seenCommentIDs.sorted(), forKey: seenKey)
  }

  /// Sends `text` to `session` from the Inbox. A failure keeps the draft with the caller.
  @discardableResult
  public func reply(_ text: String, to session: SessionSummary) async -> Bool {
    if case .sending = replies[session.id] { return false }
    replies[session.id] = .sending
    do {
      _ = try await core.sendReply(sessionId: session.id, text: text)
      replies[session.id] = .sent(since: session.updatedAt)
      return true
    } catch {
      replies[session.id] = .failed(coreError(error))
      return false
    }
  }

  /// Forgets `sessionID`'s reply state.
  public func clearReply(_ sessionID: String) {
    if replies[sessionID] != nil { replies[sessionID] = nil }
  }

  /// Settles sent replies whose session has moved on: new activity and no turn running.
  public func settleReplies(_ sessions: [String: SessionSummary]) {
    for (id, state) in replies {
      guard case .sent(let since) = state, let session = sessions[id] else { continue }
      if session.updatedAt > since, session.status != .running { replies[id] = nil }
    }
  }
}

// MARK: - Automations

/// The session an automation is created from: each run starts from a copy of it.
public struct AutomationSource: Hashable, Sendable {
  /// The session.
  public var sessionID: String
  /// Its title, the automation's name to start with.
  public var title: String
  /// Its agent, host, folder, model and effort, which the form starts from.
  public var agentID: String?
  /// The host it runs on.
  public var hostID: String?
  /// Its folder.
  public var workspace: String?
  /// Its model.
  public var model: String?
  /// Its effort.
  public var effort: String?

  /// Creates a source.
  public init(
    sessionID: String, title: String, agentID: String? = nil, hostID: String? = nil,
    workspace: String? = nil, model: String? = nil, effort: String? = nil
  ) {
    self.sessionID = sessionID
    self.title = title
    self.agentID = agentID
    self.hostID = hostID
    self.workspace = workspace
    self.model = model
    self.effort = effort
  }
}

extension PagesStore {
  private var sharedAutomationsSlot: PagedSlot<PagesStore, Automation> {
    PagedSlot(
      items: \.sharedAutomations, cursor: \.sharedAutomationsCursor,
      loading: \.isLoadingMoreSharedAutomations, error: \.automationError)
  }

  /// Asks the Automations page to open a new automation from `source`.
  public func requestAutomation(from source: AutomationSource) { pendingAutomationSource = source }

  /// The session the page should make an automation from, once; `nil` when none was asked.
  public func takePendingAutomationSource() -> AutomationSource? {
    defer { pendingAutomationSource = nil }
    return pendingAutomationSource
  }

  /// Reads the first page of automations shared with the caller; a reload keeps the list.
  public func loadSharedAutomations() async {
    await loadFirstPage(on: self, sharedAutomationsSlot) {
      let page = try await core.sharedAutomations(after: nil)
      return (page.automations, page.nextCursor)
    }
  }

  /// Reads the next page of shared automations, if any; a failure keeps the rows read.
  public func loadMoreSharedAutomations() async {
    await loadNextPage(on: self, sharedAutomationsSlot, id: \.id) {
      let page = try await core.sharedAutomations(after: $0)
      return (page.automations, page.nextCursor)
    }
  }

  /// Reads the PRs `id`'s newest runs created or worked on; a failure keeps the PRs known.
  public func loadAutomationRunPullRequests(_ id: String) async {
    if let runs = try? await core.automationRunPullRequests(id: id) {
      automationRunPullRequests[id] = runs.keyedFirst { ($0.runId, $0) }
    }
  }

  /// Reads the plans `id`'s newest runs follow; a failure keeps the plans known.
  public func loadAutomationRunSteps(_ id: String) async {
    if let runs = try? await core.automationRunSteps(id: id) {
      automationRunSteps[id] = runs.keyedFirst { ($0.runId, $0) }
    }
  }

  /// Reads who `id` is shared with.
  public func loadAutomationGrants(_ id: String) async {
    await loadEntry(on: self, \.automationGrants, for: id, options: .keepExisting) {
      try await core.automationGrants(id: id)
    }
  }

  /// Shares `id` with `userID` at read access, then reads the grants again.
  public func grantAutomationAccess(_ id: String, to userID: String) async {
    await changeGrant(id) { try await $0.grantAutomationAccess(id: id, userId: userID) }
  }

  /// Stops sharing `id` with `userID`, then reads the grants again.
  public func revokeAutomationAccess(_ id: String, from userID: String) async {
    await changeGrant(id) { try await $0.revokeAutomationAccess(id: id, userId: userID) }
  }

  /// Clears the last share failure, as the sheet closes.
  public func dismissAutomationGrantError() { automationGrantError = nil }

  private func changeGrant(_ id: String, _ write: (ClientCore) async throws -> Void) async {
    await performSaving(on: self, busy: \.isSavingAutomationGrant, error: \.automationGrantError) {
      try await write(core)
      await loadAutomationGrants(id)
    }
  }

  /// Reads the MCP services runs can start with, unless they are loaded.
  public func loadAutomationMcpServices() async {
    await loadSlot(on: self, \.automationMcpServices, options: .skipIfLoaded) {
      try await core.mcpServices()
    }
  }

  /// Reads which hosts deliver long session messages, unless known.
  public func loadLongMessageHosts() async {
    if longMessageHosts.value != nil { return }
    longMessageHosts = await .fetch { Set(try await core.longMessageHosts()) }
  }

  /// Clears ``automationError`` after the user has seen it.
  public func dismissAutomationError() { automationError = nil }

  /// Copies `automation` under a new id, then reloads the list.
  public func cloneAutomation(_ automation: Automation) async -> Automation? {
    await writeAutomationValue(automation.id) {
      try await $0.cloneAutomation(automation: automation)
    }
  }

  /// Records this device's time zone for the caller's agent-created automations.
  public func reportAutomationTimezone(_ timezone: String) async {
    guard offered?.automationDefaultTimezone == true else { return }
    let key = "\(offeredOwner ?? "")\n\(timezone)"
    guard key != reportedTimezone else { return }
    reportedTimezone = key
    do {
      try await core.reportAutomationTimezone(timezone: timezone)
    } catch {
      reportedTimezone = nil
      automationTimezoneLogger.error(
        "Recording the automation time zone failed: \(coreError(error).message, privacy: .public)")
    }
  }

  // MARK: - Automation Models

  /// The ``automationModels`` key of an agent on a host.
  public static func modelsKey(agentID: String, hostID: String) -> String {
    "\(agentID)\n\(hostID)"
  }

  /// The ``automationSandboxModels`` key of an agent on a new sandbox of `provider`.
  public static func sandboxModelsKey(agentID: String, provider: String) -> String {
    "\(agentID)\n\(provider)"
  }

  /// Reads the models `hostID` offers `agentID`, unless they are loaded or loading.
  public func loadAutomationModels(agentID: String, hostID: String) async {
    await loadEntry(
      on: self, \.automationModels, for: Self.modelsKey(agentID: agentID, hostID: hostID),
      options: .once
    ) { try await core.creationModels(agentId: agentID, hostId: hostID) }
  }

  /// Reads what a new sandbox of `provider` offers `agentID`'s `harness`.
  public func loadAutomationSandboxModels(agentID: String, harness: String, provider: String)
    async
  {
    await loadEntry(
      on: self, \.automationSandboxModels,
      for: Self.sandboxModelsKey(agentID: agentID, provider: provider), options: .once
    ) { try await core.sandboxModelPreview(provider: provider, harness: harness, agentId: agentID) }
  }

  /// Reads which pages the server offers.
  @discardableResult
  public func loadOffered() async -> CoreError? {
    if case .failed(let error) = await readOffered() { return error }
    return nil
  }

  /// Server pages after applying the current device's presentation choices.
  public var offered: ServerPages? {
    guard var pages = advertisedPages else { return nil }
    if quickPickEnabled {
      for flag in pages.uiFeatureDefaults {
        guard let feature = LocalUIFeature(rawValue: flag.name) else { continue }
        feature.apply(override(for: feature).resolved(flag.enabled), to: &pages)
      }
    }
    return pages
  }

  private var featureServer: String? { offeredOwner?.components(separatedBy: "\n").first }

  /// The advertised feature and default, if this server supports it.
  public func featureDefault(_ feature: LocalUIFeature) -> UiFeatureDefault? {
    advertisedPages?.uiFeatureDefaults.first { $0.name == feature.rawValue }
  }

  /// Returns the local device override for `feature`.
  public func override(for feature: LocalUIFeature) -> DeviceFeatureChoice {
    guard let featureServer, let value = deviceFeatures.values[featureServer]?[feature.rawValue]
    else { return .automatic }
    return value ? .enabled : .disabled
  }

  /// Whether the server and this device enable QuickPick.
  public var quickPickEnabled: Bool {
    featureDefault(.quickPick).map { self.override(for: .quickPick).resolved($0.enabled) } ?? false
  }

  /// Whether the sidebar exposes grouping controls.
  public var sidebarGroupingEnabled: Bool {
    guard let flag = featureDefault(.sidebarGrouping) else { return true }
    return quickPickEnabled
      ? self.override(for: .sidebarGrouping).resolved(flag.enabled) : flag.enabled
  }

  /// Saves a device choice for an advertised feature.
  public func setOverride(_ choice: DeviceFeatureChoice, for feature: LocalUIFeature) {
    guard let featureServer, featureDefault(feature) != nil,
      feature == .quickPick || quickPickEnabled
    else { return }
    var choices = deviceFeatures.values[featureServer] ?? [:]
    choices[feature.rawValue] = choice == .automatic ? nil : (choice == .enabled)
    deviceFeatures.save(choices, for: featureServer)
  }

  /// Restores this server's default presentation choices on this device.
  public func clearUIFeatureOverrides() {
    if let featureServer { deviceFeatures.save([:], for: featureServer) }
  }
}

private let automationTimezoneLogger = Logger(subsystem: "ai.omnigent", category: "automations")

// MARK: - DeviceUIFeaturePreferences

/// Device-local presentation choices for features the connected server advertises.
nonisolated public enum LocalUIFeature: String, CaseIterable, Identifiable, Sendable {
  case quickPick = "quick_pick_palette"
  case stackDiff = "pull-request-stacks"
  case sidebarGrouping = "sidebar_grouping_ui"
  case grids = "grid_sessions_display_ui"
  case terminalSplit = "splittable_terminal_view_ui"
  case canvas
  case overview = "session_overview"
  case projectBoard = "project_kanban"
  case projectRepository = "project_repository_creation"
  case floatingComposer = "floating_composer"
  case importReview = "import_review"

  /// Stable identity for settings lists.
  public var id: Self { self }

  /// The setting's label.
  public var title: String {
    switch self {
    case .quickPick: "QuickPick command palette"
    case .stackDiff: "Show only the current stacked pull request’s changes"
    case .sidebarGrouping: "Sidebar grouping"
    case .grids: "Session grids"
    case .terminalSplit: "Split terminal view"
    case .canvas: "Canvas"
    case .overview: "Session cost sidebar"
    case .projectBoard: "Project home"
    case .projectRepository: "Projects from a repository"
    case .floatingComposer: "Floating composer"
    case .importReview: "Import review"
    }
  }

  func apply(_ enabled: Bool, to pages: inout ServerPages) {
    switch self {
    case .quickPick, .sidebarGrouping, .stackDiff: break
    case .grids: pages.sessionGrids = enabled
    case .terminalSplit: pages.splittableTerminalView = enabled
    case .canvas: pages.canvas = enabled
    case .overview: pages.sessionOverview = enabled
    case .projectBoard: pages.projectKanban = enabled
    case .projectRepository: pages.projectRepositoryCreation = enabled
    case .floatingComposer: pages.floatingComposer = enabled
    case .importReview: pages.importReview = enabled
    }
  }
}

@Observable
final class DeviceUIFeaturePreferences {
  static let shared = DeviceUIFeaturePreferences(.standard)
  private let defaults: UserDefaults
  private(set) var values: [String: [String: Bool]] = [:]

  init(_ defaults: UserDefaults) { self.defaults = defaults }

  private func key(_ server: String) -> String { "omnigent:ui-feature-overrides:v1:" + server }

  func load(_ server: String) {
    if values[server] == nil {
      values[server] = defaults.dictionary(forKey: key(server)) as? [String: Bool] ?? [:]
    }
  }

  func save(_ choices: [String: Bool], for server: String) {
    values[server] = choices
    if choices.isEmpty {
      defaults.removeObject(forKey: key(server))
    } else {
      defaults.set(choices, forKey: key(server))
    }
  }
}

/// How a device uses an advertised UI feature.
nonisolated public enum DeviceFeatureChoice: String, CaseIterable, Hashable, Sendable {
  case automatic
  case enabled
  case disabled

  func resolved(_ server: Bool) -> Bool { self == .automatic ? server : self == .enabled }
}
