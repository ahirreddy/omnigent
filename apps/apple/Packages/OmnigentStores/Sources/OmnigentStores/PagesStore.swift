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
@Observable public final class PagesStore: CoreBackedStore {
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
    (self.core, self.defaults) = (core, defaults)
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
      (advertisedPages, offeredError) = (pages, nil)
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
    (offeredOwner, offeredReads, advertisedPages, offeredError) = (
      owner, offeredReads + 1, nil, nil
    )
    if let featureServer { deviceFeatures.load(featureServer) }
    feeds.reset()
  }
  /// Reads the Inbox feeds this server offers: agent-posted items and automation failures.
  public func refreshInboxFeeds() async {
    guard let offered else { return }
    if offered.advisor { await feeds.advisor.loadSettings() }
    if offered.inboxItems { await feeds.refreshItems() }
    if offered.automationInbox { await feeds.refreshFailures() }
  }
  /// Reads the automations; a reload keeps the list on screen until it lands.
  public func loadAutomations() async {
    await loadSlot(\.automations, options: .keepExisting) { try await $0.automations() }
  }
  /// Creates an automation, or saves the edits of `saved`.
  @discardableResult public func saveAutomation(
    _ draft: AutomationDraft, editing saved: Automation?
  ) async -> Bool {
    await writeAutomation(saved?.id) {
      if let saved {
        _ = try await $0.updateAutomation(saved: saved, draft: draft)
      } else {
        _ = try await $0.createAutomation(draft: draft)
      }
    }
  }
  /// Reads `id`'s run history; a reload keeps the runs on screen until it lands.
  public func loadAutomationRuns(_ id: String) async {
    await loadEntry(\.automationRuns, for: id, options: .keepExisting) {
      try await $0.automationRuns(id: id)
    }
  }
  /// Reads the projects an automation can use, unless they are loaded.
  public func loadAutomationProjects() async {
    await loadSlot(\.automationProjects, options: .skipIfLoaded) { try await $0.projects() }
  }
  /// Pauses or resumes `id`.
  @discardableResult public func setAutomationPaused(_ id: String, _ paused: Bool) async -> Bool {
    await writeAutomation(id) { _ = try await $0.setAutomationPaused(id: id, paused: paused) }
  }
  /// Starts a run of `id` now.
  @discardableResult public func runAutomation(_ id: String) async -> Bool {
    await writeAutomation(id) { startedRuns[id] = try await $0.startAutomationRun(id: id) }
  }
  /// Deletes `id`; its sessions stay.
  @discardableResult public func deleteAutomation(_ id: String) async -> Bool {
    await writeAutomation(id) { try await $0.deleteAutomation(id: id) }
  }
  /// Reads the agents and hosts an automation can use, unless they are loaded.
  public func loadAutomationCatalog() async {
    await loadSlot(\.automationCatalog, options: .skipIfLoaded) { try await $0.creationCatalog() }
  }
  private func writeAutomation(_ id: String?, _ operation: (ClientCore) async throws -> Void) async
    -> Bool
  { await writeAutomationValue(id, operation) != nil }
  private func writeAutomationValue<Value>(
    _ id: String?, _ operation: (ClientCore) async throws -> Value
  ) async -> Value? {
    if let id { guard busyAutomationIDs.insert(id).inserted else { return nil } }
    defer { if let id { busyAutomationIDs.remove(id) } }
    guard let result = await runCatching(error: \.automationError, operation) else { return nil }
    await loadAutomations()
    return result
  }
  /// Reads the spend report.
  public func loadUsage() async {
    await loadSlot(\.usage, options: .keepExisting) { try await $0.usageReport() }
  }
  /// Reads the comments of every listed session whose comment count changed since its last read.
  public func refreshComments(_ sessions: [SessionSummary]) async {
    let counts = sessions.filter { !$0.isArchived && $0.commentsCount > 0 }.keyedFirst {
      ($0.id, $0.commentsCount)
    }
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
    wanted: [String: Stamp], values: ReferenceWritableKeyPath<PagesStore, [String: Value]>,
    errors: ReferenceWritableKeyPath<PagesStore, [String: CoreError]>,
    stamps: ReferenceWritableKeyPath<PagesStore, [String: Stamp]>,
    fetch: (String) async throws -> Value?
  ) async {
    for id in self[keyPath: values].keys where wanted[id] == nil { self[keyPath: values][id] = nil }
    for id in self[keyPath: errors].keys where wanted[id] == nil { self[keyPath: errors][id] = nil }
    self[keyPath: stamps] = self[keyPath: stamps].filter { wanted[$0.key] != nil }
    let stale = wanted.sorted { $0.key < $1.key }.filter { id, stamp in
      self[keyPath: stamps][id] != stamp || self[keyPath: errors][id] != nil
    }
    guard !stale.isEmpty else { return }
    inboxReads += 1
    defer { inboxReads -= 1 }
    for (id, stamp) in stale {
      self[keyPath: stamps][id] = stamp
      do {
        (self[keyPath: values][id], self[keyPath: errors][id]) = (try await fetch(id), nil)
      } catch { self[keyPath: errors][id] = coreError(error) }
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
    (seenKey, seenCommentIDs) = (key, Set(defaults.stringArray(forKey: key) ?? []))
  }
  /// Marks a comment seen on this device, which takes it out of the Inbox.
  public func markCommentSeen(_ id: String) {
    guard seenCommentIDs.insert(id).inserted, let seenKey else { return }
    defaults.set(seenCommentIDs.sorted(), forKey: seenKey)
  }
  /// Sends `text` to `session` from the Inbox. A failure keeps the draft with the caller.
  @discardableResult public func reply(_ text: String, to session: SessionSummary) async -> Bool {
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
      guard case .sent(let since) = state, let session = sessions[id], session.updatedAt > since,
        session.status != .running
      else { continue }
      replies[id] = nil
    }
  }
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
    await loadFirstPage(sharedAutomationsSlot, items: \.automations, cursor: \.nextCursor) {
      try await $0.sharedAutomations(after: nil)
    }
  }
  /// Reads the next page of shared automations, if any; a failure keeps the rows read.
  public func loadMoreSharedAutomations() async {
    await loadNextPage(sharedAutomationsSlot, id: \.id, items: \.automations, cursor: \.nextCursor)
    { try await $0.sharedAutomations(after: $1) }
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
    await loadEntry(\.automationGrants, for: id, options: .keepExisting) {
      try await $0.automationGrants(id: id)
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
    await performSaving(busy: \.isSavingAutomationGrant, error: \.automationGrantError) {
      try await write($0)
      await loadAutomationGrants(id)
    }
  }
  /// Reads the MCP services runs can start with, unless they are loaded.
  public func loadAutomationMcpServices() async {
    await loadSlot(\.automationMcpServices, options: .skipIfLoaded) { try await $0.mcpServices() }
  }
  /// Reads which hosts deliver long session messages, unless known.
  public func loadLongMessageHosts() async {
    if longMessageHosts.value == nil {
      longMessageHosts = await .fetch { Set(try await core.longMessageHosts()) }
    }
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
    do { try await core.reportAutomationTimezone(timezone: timezone) } catch {
      reportedTimezone = nil
      automationTimezoneLogger.error(
        "Recording the automation time zone failed: \(coreError(error).message, privacy: .public)")
    }
  }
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
      \.automationModels, for: Self.modelsKey(agentID: agentID, hostID: hostID), options: .once
    ) { try await $0.creationModels(agentId: agentID, hostId: hostID) }
  }
  /// Reads what a new sandbox of `provider` offers `agentID`'s `harness`.
  public func loadAutomationSandboxModels(agentID: String, harness: String, provider: String) async
  {
    await loadEntry(
      \.automationSandboxModels, for: Self.sandboxModelsKey(agentID: agentID, provider: provider),
      options: .once
    ) { try await $0.sandboxModelPreview(provider: provider, harness: harness, agentId: agentID) }
  }
  /// Reads which pages the server offers.
  @discardableResult public func loadOffered() async -> CoreError? {
    if case .failed(let error) = await readOffered() { error } else { nil }
  }
  /// Server pages after applying the current device's presentation choices.
  public var offered: ServerPages? {
    guard var pages = advertisedPages else { return nil }
    if quickPickEnabled {
      for flag in pages.uiFeatureDefaults {
        if let feature = LocalUIFeature(rawValue: flag.name) {
          feature.apply(override(for: feature).resolved(flag.enabled), to: &pages)
        }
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
    featureDefault(.quickPick).map { override(for: .quickPick).resolved($0.enabled) } ?? false
  }
  /// Whether the sidebar exposes grouping controls.
  public var sidebarGroupingEnabled: Bool {
    guard let flag = featureDefault(.sidebarGrouping) else { return true }
    return quickPickEnabled ? override(for: .sidebarGrouping).resolved(flag.enabled) : flag.enabled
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
    (self.sessionID, self.title, self.agentID, self.hostID) = (sessionID, title, agentID, hostID)
    (self.workspace, self.model, self.effort) = (workspace, model, effort)
  }
}
private let automationTimezoneLogger = Logger(subsystem: "ai.omnigent", category: "automations")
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
@Observable final class DeviceUIFeaturePreferences {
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
  case automatic, enabled, disabled
  func resolved(_ server: Bool) -> Bool { self == .automatic ? server : self == .enabled }
}
/// The Inbox's server-side feeds beside the sessions.
@Observable public final class InboxFeedsStore {
  /// Open agent-posted items loaded so far, newest first.
  public private(set) var items: [AgentInboxItemRecord] = []
  /// The first page has been read.
  public private(set) var itemsLoaded = false
  /// More items are on the server.
  public var hasMoreItems: Bool { itemsCursor != nil }
  /// A page of items is being read.
  public private(set) var isLoadingItems = false
  /// Why the last read of items failed.
  public private(set) var itemsError: CoreError?
  /// Every unread item the caller has, as the server last counted it.
  public private(set) var unreadCount: UInt64 = 0
  /// The server stopped counting at its cap.
  public private(set) var unreadCountCapped = false
  /// The last change the server refused.
  public private(set) var itemWriteError: CoreError?
  /// Automation failures loaded so far, one per automation.
  public private(set) var failures: [AutomationFailureRecord] = []
  /// More automations remain to check.
  public var hasMoreFailures: Bool { failuresCursor != nil }
  /// A page of failures is being read.
  public private(set) var isLoadingFailures = false
  /// Why the last read of failures failed.
  public private(set) var failuresError: CoreError?
  /// Failed runs marked read on this device.
  public private(set) var readRunIDs: Set<String> = []
  /// Omni Advisor: whether it runs for the caller, its switches and admin controls.
  public let advisor: AdvisorStore
  static let readRunLimit = 1000
  private let core: ClientCore
  private let defaults: UserDefaults
  private var itemsCursor: String?
  private var failuresCursor: String?
  private var readRunsKey: String?
  private var readRunOrder: [String] = []
  private var itemOperations = InboxItemOperations()
  private var readCursors: [String?: String?] = [:]
  private var failureReads = 0
  init(core: ClientCore, defaults: UserDefaults = .standard) {
    (self.core, self.defaults, advisor) = (core, defaults, AdvisorStore(core: core))
    advisor.refreshItems = { [weak self] in await self?.refreshItems() }
  }
  /// The failures to show: each automation once, without runs marked read.
  public var unreadFailures: [AutomationFailureRecord] {
    var seen = Set<String>()
    return failures.filter { !readRunIDs.contains($0.runId) && seen.insert($0.taskId).inserted }
  }
  func reset() {
    (itemOperations, readCursors, failureReads) = (InboxItemOperations(), [:], failureReads + 1)
    (items, itemsLoaded, itemsCursor, itemsError, isLoadingItems) = ([], false, nil, nil, false)
    (unreadCount, unreadCountCapped, itemWriteError) = (0, false, nil)
    (failures, failuresCursor, failuresError, isLoadingFailures) = ([], nil, nil, false)
    advisor.reset()
  }
  /// Reads the first page of items again, replacing what was loaded.
  public func refreshItems() async { await readItems(after: nil) }
  /// Reads the page after the loaded items.
  public func loadMoreItems() async {
    if let cursor = itemsCursor, !isLoadingItems { await readItems(after: cursor) }
  }
  /// Load additional suggestion pages for one bulk read.
  public func loadPagesForBulkRead() async {
    let scope = itemOperations
    for _ in 0..<20 {
      guard scope === itemOperations, let cursor = itemsCursor, !isLoadingItems else { return }
      await loadMoreItems()
      guard itemsError == nil, itemsCursor != cursor else { return }
    }
  }
  private func serialized<Value>(_ fallback: Value, _ body: (InboxItemOperations) async -> Value)
    async -> Value
  {
    let scope = itemOperations
    await scope.enter()
    defer { scope.leave() }
    return scope === itemOperations ? await body(scope) : fallback
  }
  private func readItems(after cursor: String?) async {
    await serialized(()) { scope in
      guard cursor == nil || cursor == itemsCursor else { return }
      isLoadingItems = true
      do {
        let page = try await core.agentInboxItems(after: cursor)
        guard scope === itemOperations else { return }
        let open = page.items.filter(\.isOpen)
        items = cursor == nil ? open : items.appendingUnseen(open, by: \.id)
        (itemsCursor, unreadCount, unreadCountCapped, itemsLoaded, itemsError) = (
          page.nextCursor, page.unreadCount, page.unreadCountCapped, true, nil
        )
      } catch {
        guard scope === itemOperations else { return }
        itemsError = coreError(error)
      }
      isLoadingItems = false
    }
  }
  /// An earlier mark-all stopped before this filter completed a full scan.
  public func hasReadContinuation(for agentID: String?) -> Bool { readCursors[agentID] != nil }
  /// Mark up to twenty server batches, retaining an agent's continuation across clicks.
  public func markSuggestionsRead(accountID: String, agentID: String?) async -> InboxReadOutcome {
    await serialized(.failed) { scope in
      var cursor = agentID.flatMap { readCursors[$0] ?? nil }
      var resumed = cursor != nil
      for _ in 0..<20 {
        do {
          let batch = try await core.markInboxReadBatch(
            accountId: accountID, agentId: agentID, after: cursor)
          guard scope === itemOperations else { return .failed }
          let marked = Set(batch.markedIds)
          for index in items.indices where items[index].isUnread && marked.contains(items[index].id)
          { items[index].isUnread = false }
          (unreadCount, unreadCountCapped, cursor) = (
            batch.unreadCount, batch.unreadCountCapped, batch.nextCursor
          )
          readCursors[agentID] = .some(agentID == nil ? nil : cursor)
          if cursor == nil {
            if !resumed {
              readCursors.removeValue(forKey: agentID)
              return .done
            }
            resumed = false
          }
        } catch { return .failed }
      }
      return .partial
    }
  }
  /// Marks an unread item read, as expanding it does on the web.
  @discardableResult public func markRead(_ itemID: String) async -> Bool {
    await serialized(false) { _ in
      guard let index = items.firstIndex(where: { $0.id == itemID }), items[index].isUnread
      else { return true }
      let before = items[index]
      items[index].isUnread = false
      if unreadCount > 0, !unreadCountCapped { unreadCount -= 1 }
      return await write(restoring: before) {
        try await $0.markAgentInboxItem(itemId: itemID, read: true)
      }
    }
  }
  /// Records the action at `index` as taken, which takes the item out of the Inbox.
  @discardableResult public func takeAction(_ itemID: String, index: UInt32) async -> Bool {
    await resolve(itemID) { try await $0.takeAgentInboxAction(itemId: itemID, index: index) }
  }
  /// Dismisses an item for `reason`, which takes it out of the Inbox.
  @discardableResult public func dismiss(_ itemID: String, reason: InboxDismissReason) async -> Bool
  { await resolve(itemID) { try await $0.dismissAgentInboxItem(itemId: itemID, reason: reason) } }
  private func resolve(
    _ itemID: String, _ operation: (ClientCore) async throws -> AgentInboxUpdateRecord
  ) async -> Bool {
    await serialized(false) { _ in
      guard let index = items.firstIndex(where: { $0.id == itemID }) else { return false }
      let before = items.remove(at: index)
      if before.isUnread, unreadCount > 0, !unreadCountCapped { unreadCount -= 1 }
      return await write(restoring: before, at: index, operation)
    }
  }
  @discardableResult private func write(
    restoring before: AgentInboxItemRecord, at removedIndex: Int? = nil,
    _ operation: (ClientCore) async throws -> AgentInboxUpdateRecord
  ) async -> Bool {
    itemWriteError = nil
    let scope = itemOperations
    do {
      let update = try await operation(core)
      guard scope === itemOperations else { return false }
      (unreadCount, unreadCountCapped) = (update.unreadCount, update.unreadCountCapped)
      if let index = items.firstIndex(where: { $0.id == update.item.id }) {
        if update.item.isOpen { items[index] = update.item } else { items.remove(at: index) }
      }
      return true
    } catch {
      guard scope === itemOperations else { return false }
      itemWriteError = coreError(error)
      if let removedIndex {
        if !items.contains(where: { $0.id == before.id }) {
          items.insert(before, at: min(removedIndex, items.count))
        }
        if before.isUnread, !unreadCountCapped { unreadCount += 1 }
      } else if let index = items.firstIndex(where: { $0.id == before.id }) {
        if before.isUnread, !items[index].isUnread, !unreadCountCapped { unreadCount += 1 }
        items[index] = before
      }
      return false
    }
  }
  /// Clears a refused change's message.
  public func dismissItemWriteError() { itemWriteError = nil }
  /// Reads the first page of failures again, replacing what was loaded.
  public func refreshFailures() async { await readFailures(after: nil) }
  /// Checks the next page of automations ("Check more automations").
  public func loadMoreFailures() async {
    if let cursor = failuresCursor, !isLoadingFailures { await readFailures(after: cursor) }
  }
  private func readFailures(after cursor: String?) async {
    failureReads += 1
    let read = failureReads
    isLoadingFailures = true
    do {
      let page = try await core.automationFailures(after: cursor)
      guard read == failureReads else { return }
      failures =
        cursor == nil ? page.failures : failures.appendingUnseen(page.failures, by: \.taskId)
      (failuresCursor, failuresError) = (page.nextCursor, nil)
    } catch {
      guard read == failureReads else { return }
      failuresError = coreError(error)
    }
    isLoadingFailures = false
  }
  /// Keeps failed runs marked read under `key`: one server and account on this device.
  public func bindReadFailures(key: String) {
    guard readRunsKey != key else { return }
    readRunsKey = key
    readRunOrder = defaults.stringArray(forKey: key) ?? []
    readRunIDs = Set(readRunOrder)
  }
  /// Marks a failed run read on this device; a later failed run shows again.
  public func markFailureRead(_ runID: String) {
    guard readRunIDs.insert(runID).inserted else { return }
    readRunOrder.append(runID)
    if readRunOrder.count > Self.readRunLimit {
      let dropped = readRunOrder.prefix(readRunOrder.count - Self.readRunLimit)
      readRunIDs.subtract(dropped)
      readRunOrder.removeFirst(dropped.count)
    }
    if let readRunsKey { defaults.set(readRunOrder, forKey: readRunsKey) }
  }
}
/// Completion of one bounded mark-all request from the Inbox.
public enum InboxReadOutcome: Equatable { case done, partial, failed }
final class InboxItemOperations {
  private var busy = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  func enter() async {
    if busy { await withCheckedContinuation { waiters.append($0) } } else { busy = true }
  }
  func leave() { if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() } }
}
/// Omni Advisor on one server, as the web's `useProactiveAgentSettings` and its admin controls.
@Observable public final class AdvisorStore: CoreBackedStore {
  /// The caller's settings; a failed refresh keeps the ones read before.
  public private(set) var settings: CreationLoad<AdvisorSettingsRecord> = .idle
  /// A switch change is in flight.
  public private(set) var isSavingSwitch = false
  /// The last switch change the server refused.
  public private(set) var switchError: CoreError?
  /// The prompt every user's runs follow (admins).
  public private(set) var prompt: CreationLoad<AdvisorPromptRecord> = .idle
  /// A prompt save is in flight.
  public private(set) var isSavingPrompt = false
  /// The last prompt save the server refused.
  public private(set) var promptError: CoreError?
  /// Run now is in flight.
  public private(set) var isRunning = false
  /// What the last Run now did.
  public private(set) var runs: AdvisorRunsRecord?
  /// Why the last Run now failed.
  public private(set) var runError: CoreError?
  let core: ClientCore
  @ObservationIgnored var refreshItems: @MainActor () async -> Void = {}
  private var settingsReads = 0
  init(core: ClientCore) { self.core = core }
  /// The advisor's items show in the Inbox: the settings say it runs for the caller.
  public var isOn: Bool { settings.value?.enabled == true }
  func reset() {
    (settingsReads, settings, isSavingSwitch, switchError) = (settingsReads + 1, .idle, false, nil)
    (prompt, isSavingPrompt, promptError, isRunning, runs, runError) = (
      .idle, false, nil, false, nil, nil
    )
  }
  /// Reads the caller's settings.
  public func loadSettings() async {
    await loadSlot(\.settings, options: [.keepExisting, .keepOnError], generation: \.settingsReads)
    { try await $0.advisorSettings() }
  }
  /// Turns the advisor on or off for the caller or, for an admin, the workspace.
  @discardableResult public func setEnabled(_ scope: AdvisorScopeRecord, _ enabled: Bool) async
    -> Bool
  {
    guard
      let saved = await performSaving(
        busy: \.isSavingSwitch, error: \.switchError,
        { try await $0.setAdvisorEnabled(scope: scope, enabled: enabled) })
    else { return false }
    (settingsReads, settings) = (settingsReads + 1, .loaded(saved))
    await refreshItems()
    return true
  }
  /// Reads the advisor's prompt (admins).
  public func loadPrompt() async {
    await loadSlot(\.prompt, options: .keepExisting) { try await $0.advisorPrompt() }
  }
  /// Saves the prompt for every user; `nil` restores the built-in one.
  public func savePrompt(_ text: String?) async -> AdvisorPromptRecord? {
    let saved = await performSaving(busy: \.isSavingPrompt, error: \.promptError) {
      try await $0.saveAdvisorPrompt(prompt: text)
    }
    if let saved { prompt = .loaded(saved) }
    return saved
  }
  /// Starts runs now for the users typed in `text` (commas or spaces; `*` is everyone).
  public func run(_ text: String) async {
    let users = advisorRunUsers(text: text)
    guard !users.isEmpty else { return }
    runs = nil
    runs = await performSaving(busy: \.isRunning, error: \.runError) {
      try await $0.runAdvisor(users: users)
    }
  }
}
