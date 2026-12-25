import Foundation
public import Observation
public import OmnigentCoreFFI
import os

enum OfferedPagesRead: Equatable {
  case read, superseded
  case failed(CoreError)
}
/// What a `/canvas?canvas=<board>` or `/canvas/c/<session>` link asks the Canvas page to show.
public struct CanvasLinkRequest: Equatable, Sendable {
  /// The board; `nil` is Main.
  public var board: String?
  /// The session shown beside the board.
  public var sessionID: String?
  /// Creates a request.
  public init(board: String?, sessionID: String?) {
    (self.board, self.sessionID) = (board, sessionID)
  }
}
/// Server-advertised pages, sidebar Inbox badge feeds, and deep-link navigation requests.
@Observable public final class PagesStore: CoreBackedStore {
  private(set) var advertisedPages: ServerPages?
  private let deviceFeatures: DeviceUIFeaturePreferences
  /// Why the last read of ``offered`` failed; `nil` once one succeeds.
  public private(set) var offeredError: CoreError?
  /// Why no pages show: the read failed and none were read before.
  public var offeredReadFailure: CoreError? { offered == nil ? offeredError : nil }
  /// File comments by session, for sessions that report some.
  public private(set) var comments: [String: [FileComment]] = [:]
  /// Comments the user opened or dismissed on this device.
  public private(set) var seenCommentIDs: Set<String> = []
  /// Sidebar badge feeds for agent-posted Inbox items and automation failures.
  public let feeds: InboxFeedsStore
  /// The automation a deep link or sharing banner asked the Automations page to open.
  public var requestedAutomationID: String?
  /// Whether ``requestedAutomationID`` should open its share sheet directly.
  public var requestedAutomationShare = false
  /// A session title to pre-fill in the New Automation dialog on `/tasks`.
  public var requestedNewAutomationName: String?
  /// The board or session a `/canvas` deep link asked the Canvas page to show.
  public var requestedCanvasLink: CanvasLinkRequest?
  let core: ClientCore
  private let defaults: UserDefaults
  private var seenKey: String?
  private var commentCounts: [String: UInt64] = [:]
  private(set) var offeredOwner: String?
  private var offeredReads = 0
  private var reportedTimezone: String?
  init(core: ClientCore, defaults: UserDefaults = .standard) {
    (self.core, self.defaults, feeds) = (
      core, defaults, InboxFeedsStore(core: core, defaults: defaults)
    )
    deviceFeatures =
      defaults === UserDefaults.standard ? .shared : DeviceUIFeaturePreferences(defaults)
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
      let err = coreError(error)
      offeredError = err
      return .failed(err)
    }
  }
  func offeredBelong(to owner: String) {
    guard owner != offeredOwner else { return }
    (offeredOwner, offeredReads) = (owner, offeredReads + 1)
    (advertisedPages, offeredError) = (nil, nil)
    if let featureServer { deviceFeatures.load(featureServer) }
    feeds.reset()
  }
  /// Reads the sidebar Inbox badge feeds this server offers: agent-posted items and automation failures.
  public func refreshInboxFeeds() async {
    guard let offered else { return }
    if offered.advisor { await feeds.advisor.loadSettings() }
    if offered.inboxItems { await feeds.refreshUnreadCount() }
    if offered.automationInbox { await feeds.refreshFailures() }
  }
  /// Reads the comments of every listed session whose comment count changed since its last read.
  public func refreshComments(_ sessions: [SessionSummary]) async {
    let wanted = sessions.filter { !$0.isArchived && $0.commentsCount > 0 }.keyedFirst {
      ($0.id, $0.commentsCount)
    }
    for id in comments.keys where wanted[id] == nil { comments[id] = nil }
    commentCounts = commentCounts.filter { wanted[$0.key] != nil }
    let stale = wanted.sorted { $0.key < $1.key }.filter { commentCounts[$0.key] != $0.value }
    for (id, count) in stale {
      commentCounts[id] = count
      if let rows = try? await core.sessionComments(sessionId: id) { comments[id] = rows }
    }
  }
  /// The comments counted toward the sidebar Inbox badge: open, by someone else, unseen.
  public func unseenComments(viewerID: String?) -> [FileComment] {
    commentInbox(
      comments: comments.values.flatMap { $0 }, seenIds: Array(seenCommentIDs), viewerId: viewerID)
  }
  /// Loads the comments already seen on this device for `key` (one server and user).
  public func bindSeenComments(key: String) {
    guard seenKey != key else { return }
    (seenKey, seenCommentIDs) = (key, Set(defaults.stringArray(forKey: key) ?? []))
  }
  /// Records this device's time zone for the caller's agent-created automations.
  public func reportAutomationTimezone(_ timezone: String) async {
    let key = "\(offeredOwner ?? "")\n\(timezone)"
    guard offered?.automationDefaultTimezone == true, key != reportedTimezone else { return }
    reportedTimezone = key
    do { try await core.reportAutomationTimezone(timezone: timezone) } catch {
      reportedTimezone = nil
      automationTimezoneLogger.error(
        "Recording the automation time zone failed: \(coreError(error).message, privacy: .public)")
    }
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
    defaults.set(choices.isEmpty ? nil : choices, forKey: key(server))
  }
}
/// How a device uses an advertised UI feature.
nonisolated public enum DeviceFeatureChoice: String, CaseIterable, Hashable, Sendable {
  case automatic, enabled, disabled
  func resolved(_ server: Bool) -> Bool { self == .automatic ? server : self == .enabled }
}
/// Sidebar badge feeds for agent-posted Inbox items, automation failures, and Omni Advisor settings.
@Observable public final class InboxFeedsStore {
  /// Every unread item the caller has, as the server last counted it.
  public private(set) var unreadCount: UInt64 = 0
  /// The server stopped counting at its cap.
  public private(set) var unreadCountCapped = false
  /// Automation failures loaded for the sidebar badge, one per automation.
  public private(set) var failures: [AutomationFailureRecord] = []
  /// More automations remain to check.
  public var hasMoreFailures: Bool { failuresCursor != nil }
  /// Failed runs marked read on this device.
  public private(set) var readRunIDs: Set<String> = []
  /// Omni Advisor: whether it runs for the caller, its switches and admin controls.
  public let advisor: AdvisorStore
  private let core: ClientCore
  private let defaults: UserDefaults
  private var failuresCursor: String?
  private var readRunsKey: String?
  private var unreadReads = 0
  private var failureReads = 0
  init(core: ClientCore, defaults: UserDefaults = .standard) {
    (self.core, self.defaults, advisor) = (core, defaults, AdvisorStore(core: core))
    advisor.refreshItems = { [weak self] in await self?.refreshUnreadCount() }
  }
  /// The failures counted toward the sidebar badge: each automation once, without runs marked read.
  public var unreadFailures: [AutomationFailureRecord] {
    var seen = Set<String>()
    return failures.filter { !readRunIDs.contains($0.runId) && seen.insert($0.taskId).inserted }
  }
  func reset() {
    (unreadReads, failureReads) = (unreadReads + 1, failureReads + 1)
    (unreadCount, unreadCountCapped) = (0, false)
    (failures, failuresCursor) = ([], nil)
    advisor.reset()
  }
  /// Reads the unread count of agent-posted Inbox items.
  public func refreshUnreadCount() async {
    unreadReads += 1
    let read = unreadReads
    guard let counts = try? await core.agentInboxUnread(), read == unreadReads else { return }
    (unreadCount, unreadCountCapped) = (counts.unreadCount, counts.unreadCountCapped)
  }
  /// Reads the first page of automation failures for the sidebar badge.
  public func refreshFailures() async {
    failureReads += 1
    let read = failureReads
    guard let page = try? await core.automationFailures(after: nil), read == failureReads else {
      return
    }
    (failures, failuresCursor) = (page.failures, page.nextCursor)
  }
  /// Loads failed runs marked read under `key`: one server and account on this device.
  public func bindReadFailures(key: String) {
    guard readRunsKey != key else { return }
    readRunsKey = key
    readRunIDs = Set(defaults.stringArray(forKey: key) ?? [])
  }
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
    (prompt, isSavingPrompt, promptError) = (.idle, false, nil)
    (isRunning, runs, runError) = (false, nil, nil)
  }
  /// Reads the caller's settings.
  public func loadSettings() async {
    await fetch(\.settings, [.keep, .keepErr], gen: \.settingsReads, Core.advisorSettings)
  }
  /// Turns the advisor on or off for the caller or, for an admin, the workspace.
  @discardableResult public func setEnabled(_ scope: AdvisorScopeRecord, _ enabled: Bool) async
    -> Bool
  {
    guard
      let saved = await save(
        busy: \.isSavingSwitch, error: \.switchError,
        { try await $0.setAdvisorEnabled(scope: scope, enabled: enabled) })
    else { return false }
    (settingsReads, settings) = (settingsReads + 1, .loaded(saved))
    await refreshItems()
    return true
  }
  /// Reads the advisor's prompt (admins).
  public func loadPrompt() async { await fetch(\.prompt, .keep, Core.advisorPrompt) }
  /// Saves the prompt for every user; `nil` restores the built-in one.
  public func savePrompt(_ text: String?) async -> AdvisorPromptRecord? {
    let saved = await save(busy: \.isSavingPrompt, error: \.promptError) {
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
    runs = await save(busy: \.isRunning, error: \.runError) {
      try await $0.runAdvisor(users: users)
    }
  }
}
