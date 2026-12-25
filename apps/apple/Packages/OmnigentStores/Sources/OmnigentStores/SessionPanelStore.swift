import Foundation
public import Observation
public import OmnigentCoreFFI
public import OmnigentWorkspaceUI

/// The right panel's server data for one session.
@Observable public final class SessionPanelStore: CoreBackedStore {
  /// The session.
  public let sessionID: String
  /// The server's panel features, once read.
  public var features: PanelFeatures? {
    guard let scope = featureScope(), let loadedFeatureScope,
      loadedFeatureScope.server == scope.server
    else { return nil }
    return advertisedFeatures
  }
  private var advertisedFeatures: PanelFeatures?
  @ObservationIgnored fileprivate var featureScope: @MainActor () -> PanelFeatureScope? = {
    PanelFeatureScope()
  }
  private var loadedFeatureScope: PanelFeatureScope?
  @ObservationIgnored var featuresReadAt: ContinuousClock.Instant?
  @ObservationIgnored private var inspectorReadFeatures = false
  /// Why the features could not be read.
  public internal(set) var featuresError: CoreError?
  /// The signed-in user’s granted methods on a host that serves the pull request page.
  public internal(set) var hostPullRequestMethods: CreationLoad<Set<String>> = .idle
  /// The last host read failed while an earlier detail is still on screen.
  public internal(set) var detailRefreshError: CoreError?
  private var baseRemoteScope: String?
  private var workspaceBaseChoices: [PullRequestBaseRemote] = []
  private var observedListScope: String?
  private var discoveredBranch: String?
  private var branchReader: String?
  private var discoveredPulls: CreationLoad<BranchPullRequests> = .idle
  private var branchGeneration = 0
  var statsViewer: PullRequestViewedScope?
  private var currentStats: [String: PullRequestListStat] = [:]
  private var statsGeneration = 0
  private var reviewerSearchScope: String?
  var reviewerSearchResult: ReviewCandidates?
  private var reviewerSearchGeneration = 0
  /// The current list sort.
  public var listOrder: PullRequestListOrder = .session
  var failedHostReads = 0
  private var lastHostAvailability: SessionHostAvailability = .unknown
  private var hostReturnedAt: Date?
  @ObservationIgnored fileprivate var hostAvailability: @MainActor () -> SessionHostAvailability = {
    .unknown
  }
  /// The linked pull requests.
  public private(set) var pullRequests: CreationLoad<SessionPullRequests> = .idle
  /// The pull request the panel shows in detail; `nil` shows the list.
  public internal(set) var openPullRequest: String?
  /// The open pull request's live detail.
  public internal(set) var detail: CreationLoad<PullRequestInfo> = .idle
  /// The workspace-scoped PR info, shared by chat reference readers.
  public internal(set) var referenceInfo: PullRequestInfo?
  @ObservationIgnored private var readingReferenceInfo = false
  /// The open pull request's patch, parsed, pinned to the revision the detail shows.
  public internal(set) var files: CreationLoad<PullRequestFiles> = .idle
  /// The open pull request's changed-file list, pinned to the same revision.
  public internal(set) var changes: CreationLoad<PullRequestChanges> = .idle
  /// Each pull request's Changes tab view, by URL, kept while the app runs.
  public internal(set) var changesViews: [String: PullRequestChangesTabState] = [:]
  /// Unchanged context read to expand the open pull request's files, by path.
  public internal(set) var fileContext: [String: DiffContextState] = [:]
  /// The open pull request's commits, at the head its list shows.
  public internal(set) var commits: CreationLoad<PullRequestCommits> = .idle
  /// Pull requests whose server or host lacks the commit routes.
  public internal(set) var commitsUnsupported: Set<String> = []
  /// The patch of the commit the Changes tab shows, or of the changes since a commit.
  public internal(set) var commitPatch: CreationLoad<PullRequestFiles> = .idle
  /// The session's local review comments on pull request diffs.
  public internal(set) var localComments: CreationLoad<[LocalReviewComment]> = .idle
  /// A local review comment the composer asked the Changes tab to show.
  public internal(set) var localCommentTarget: LocalReviewComment?
  /// The open pull request's detail should switch to its Changes tab.
  public internal(set) var opensChangesTab = false
  /// The Changes diff's layout, unified or side by side, kept across launches.
  public var diffLayout: DiffLayoutMode {
    didSet { preferences.set(diffLayout.rawValue, forKey: Self.diffLayoutKey) }
  }
  /// The labels the open pull request's repository offers, read when the label menu opens.
  public internal(set) var repositoryLabels: CreationLoad<RepositoryLabels> = .idle
  /// Who a review can be requested from, read when the reviewer menu opens.
  public internal(set) var reviewCandidates: CreationLoad<ReviewCandidates> = .idle
  /// The merge methods the repository allows, read when the merge sheet opens.
  public internal(set) var mergeOptions: CreationLoad<MergeOptions> = .idle
  /// The change in flight, if any; one runs at a time.
  public internal(set) var pendingEdit: PullRequestEdit?
  /// Why the last change failed.
  public internal(set) var editError: CoreError?
  /// Each linked pull request's condition as its host last read it, for the composer's chip.
  public internal(set) var liveConditions: [String: PullRequestCondition] = [:]
  /// Each linked pull request's checks as its host last read them, where it can read them.
  public internal(set) var liveChecks: [String: PullRequestChecks] = [:]
  /// The last read of the linked pull requests found the session's host offline.
  public internal(set) var linkedHostOffline = false
  /// The open pull request's inline review threads, read while the Changes tab shows.
  public internal(set) var reviewThreads: CreationLoad<ReviewThreadsPage> = .idle
  var stackLoad = ScopedLoad<PullRequestStack?>()
  var comparedStackBasis: PullRequestStackDiffBasis?
  var comparedStackPatch: CreationLoad<PullRequestFiles> = .idle
  var comparingStackGeneration = 0
  var stackChoiceRevision = 0
  var automaticStackDiff: @MainActor () -> Bool = { false }
  var confirmedStackScope: String?
  var stackMergesOnProvider = false
  var queueLoad = ScopedLoad<PullRequestMergeQueue>()
  var threadReadScope: String?
  var reviewLoad = ScopedLoad<PendingReviewPage>()
  var draftRecoveryRevision = 0
  /// The lines a new review thread is being written on, and its text.
  public internal(set) var newReviewThread: ReviewThreadDraft?
  /// Replies being written, by thread.
  public internal(set) var reviewReplies: [String: String] = [:]
  /// The browser the session's agent drives, once read.
  public internal(set) var browserTarget: BrowserTarget?
  /// Why the browser choice could not be read.
  public internal(set) var browserTargetError: CoreError?
  let core: ClientCore
  private var generation = 0
  var detailGeneration = 0
  @ObservationIgnored var filesHead: String?
  @ObservationIgnored var watchers: [PullRequestWatcher: Int] = [:]
  @ObservationIgnored var pollTask: Task<Void, Never>?
  @ObservationIgnored var pollRests = false
  let pollTimer: any PullRequestPollTimer
  @ObservationIgnored var commitPatchKey: String?
  @ObservationIgnored var commitsReadHead: String?
  @ObservationIgnored var scrollTokens = 0
  /// Where viewed marks are kept on this device.
  public let viewedMarks: PullRequestViewedMarks
  /// The server and the signed-in user viewed marks are kept under; `nil` keeps none.
  @ObservationIgnored public var viewedScope: (@MainActor () -> PullRequestViewedScope?)?
  /// Attaches a new local review comment to the session's composer.
  @ObservationIgnored public var attachReviewComment: (@MainActor (LocalReviewComment) -> Void)?
  /// Takes a deleted local review comment off the session's composer.
  @ObservationIgnored public var detachReviewComment: (@MainActor (String) -> Void)?
  let writeHolds: PullRequestWriteHolds
  let preferences: UserDefaults
  init(
    sessionID: String, core: ClientCore,
    pollTimer: any PullRequestPollTimer = SystemPullRequestPollTimer(),
    viewedMarks: PullRequestViewedMarks = .shared, preferences: UserDefaults = .standard,
    writeHolds: PullRequestWriteHolds = .shared
  ) {
    (self.sessionID, self.core, self.pollTimer) = (sessionID, core, pollTimer)
    (self.viewedMarks, self.preferences, self.writeHolds) = (viewedMarks, preferences, writeHolds)
    diffLayout =
      preferences.string(forKey: Self.diffLayoutKey).flatMap(DiffLayoutMode.init) ?? .unified
  }
  /// Reads the checkout identity only when a message contains a PR reference.
  public func loadChatReferenceInfo() async {
    guard referenceInfo == nil, !readingReferenceInfo else { return }
    readingReferenceInfo = true
    defer { readingReferenceInfo = false }
    referenceInfo = try? await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
  }
  /// Whether the server stores pull requests; `false` until the features are read.
  public var offersPullRequests: Bool { features?.pullRequests == true }
  /// Whether the session workspace can be searched by content.
  public var offersContentSearch: Bool { features?.contentSearch == true }
  /// Reads the panel features once; a failure is kept and retried on the next call.
  public func loadFeatures() async {
    let scope = featureScope()
    do {
      let offered = try await readFeatures()
      if offered.hostPullRequests, hostPullRequestMethods.value == nil {
        let methods = try await core.pullRequestHostMethods(sessionId: sessionID)
        guard featureScope() == scope else { return }
        hostPullRequestMethods = .loaded(Set(methods))
      }
      featuresError = nil
    } catch is CancellationError { return } catch {
      if featureScope() == scope { featuresError = coreError(error) }
    }
  }
  /// Reads the linked pull requests when the server stores them.
  public func reloadPullRequests() async {
    await loadHostPullRequestMethods()
    await readPullRequests()
    resumePollingIfRested()
  }
  @discardableResult private func readPullRequests() async -> Bool {
    await loadFeatures()
    guard offersPullRequests else { return false }
    let current = generation + 1
    await loadSlot(\.pullRequests, options: .keepExisting, generation: \.generation) {
      try await $0.sessionPullRequests(sessionId: sessionID)
    }
    guard current == generation else { return false }
    async let live = refreshLiveConditions()
    await refreshBranchCandidates()
    await refreshListStats()
    return await live
  }
  func scopedKey(url: String? = nil, suffix: String? = nil) -> String? {
    guard let url = url ?? openPullRequest, let key = writeKey(url) else { return nil }
    let account = detail.value?.selectedAccount ?? ""
    return suffix.map { "\(key):\(account):\($0)" } ?? "\(key):\(account)"
  }
  func loadForOpenPR<Value>(
    _ slot: ReferenceWritableKeyPath<SessionPanelStore, CreationLoad<Value>>,
    _ fetch: (String) async throws -> Value
  ) async {
    guard let url = openPullRequest, self[keyPath: slot].value == nil else { return }
    self[keyPath: slot] = .loading
    let result = await CreationLoad.fetch { try await fetch(url) }
    if openPullRequest == url { self[keyPath: slot] = result }
  }
  func loadScopedPR<Value>(
    _ slot: ReferenceWritableKeyPath<SessionPanelStore, ScopedLoad<Value>>, scope: String,
    current: KeyPath<SessionPanelStore, String?>, options: LoadOptions = [],
    _ fetch: (Int) async throws -> Value
  ) async -> Value? {
    self[keyPath: slot].generation += 1
    let ticket = self[keyPath: slot].generation
    let existing = self[keyPath: slot].scope == scope ? self[keyPath: slot].value : .idle
    if options.contains(.keepExisting) ? !existing.isLoaded : existing == .idle {
      self[keyPath: slot].value = .loading
    }
    self[keyPath: slot].scope = scope
    let result = await CreationLoad.fetch { try await fetch(ticket) }
    guard self[keyPath: slot].generation == ticket, self[keyPath: current] == scope
    else { return nil }
    if shouldWriteLoad(result, over: self[keyPath: slot].value, options) {
      self[keyPath: slot].value = result
    }
    return result.value
  }
  /// Re-reads the pull requests when they were read before, and the open one.
  public func refreshPullRequestsIfShown() async {
    guard pullRequests != .idle else { return }
    await reloadPullRequests()
    await reloadDetail()
  }
}

struct ScopedLoad<Value: Sendable & Equatable>: Equatable {
  var value: CreationLoad<Value> = .idle
  var scope: String?
  var generation = 0
  func value(for current: String?) -> CreationLoad<Value> {
    current != nil && current == scope ? value : .idle
  }
  mutating func reset() { (generation, scope, value) = (generation + 1, nil, .idle) }
}

extension ConnectionStore {
  /// The right panel's server data for `sessionID`.
  public func makePanelStore(_ sessionID: String) -> SessionPanelStore? {
    guard let core else { return nil }
    let store = SessionPanelStore(sessionID: sessionID, core: core)
    store.featureScope = { [weak self] in
      guard let self, let server = connectedServer else { return nil }
      return PanelFeatureScope(server: server, revision: panelFeatureRevision)
    }
    store.hostAvailability = { [weak self] in
      self?.openConversation(sessionID)?.header?.settings?.hostOnline.map {
        $0 ? .online : .offline
      } ?? .unknown
    }
    store.automaticStackDiff = { [weak self] in
      guard let pages = self?.pages, let flag = pages.featureDefault(.stackDiff)
      else { return false }
      return pages.override(for: .stackDiff).resolved(flag.enabled)
    }
    store.viewedScope = { [weak self] in
      self?.connectedServer.map { PullRequestViewedScope(server: $0.baseUrl, user: $0.userId) }
    }
    return store
  }
}

extension SessionPanelStore {
  var hasLifecycleHost: Bool { usesHostPullRequests && detail.value?.provider == "github" }
  /// Lifecycle transitions appropriate to the exact pull request and the methods its host serves.
  public var offeredLifecycleChanges: [PullRequestLifecycleChange] {
    guard hasLifecycleHost, let status = detail.value?.pullRequest?.status else { return [] }
    let canState = servesPullRequestMethod("SetPullRequestState")
    switch status {
    case .open, .draft:
      return
        (servesPullRequestMethod("SetPullRequestDraft")
        ? [status == .draft ? PullRequestLifecycleChange.markReady : .makeDraft] : [])
        + (canState ? [.close] : [])
    case .closed: return canState ? [.reopen] : []
    case .merged, .unknown: return []
    }
  }
  /// Sends the chosen transition once through the route on which it was offered.
  @discardableResult public func changeLifecycle(
    _ change: PullRequestLifecycleChange, on url: String
  ) async -> Bool {
    let evidence: PullRequestWriteEvidence =
      switch change {
      case .close: .openState(open: false)
      case .reopen: .openState(open: true)
      case .makeDraft: .draftState(draft: true)
      case .markReady: .draftState(draft: false)
      }
    let changed: Void? = await guardedEdit(
      .lifecycle, evidence: evidence,
      staleMessage: "The pull request changed. Refresh before continuing.",
      while: openPullRequest == url && offeredLifecycleChanges.contains(change)
    ) { try await $0.changePullRequestLifecycle(sessionId: $1, prUrl: url, change: change) }
    if changed != nil, openPullRequest == url {
      await reloadDetail()
      await reloadPullRequests()
      if pullRequestStack.value != nil { await refreshPullRequestStack() }
    }
    return changed != nil
  }
  /// The host can read native or branch-derived stack members.
  public var offersPullRequestStack: Bool {
    hasLifecycleHost
      && (servesPullRequestMethod("GetPullRequestNativeStack")
        || servesPullRequestMethod("GetPullRequestStack"))
  }
  /// Identifies this stack read across changes of server, viewer, session, PR and provider account.
  public var stackScope: String? { offersPullRequestStack ? scopedKey() : nil }
  /// Stack members can only be shown under the account that read them.
  public var pullRequestStack: CreationLoad<PullRequestStack?> { stackLoad.value(for: stackScope) }
  func loadStackIfNeeded() async {
    if offersPullRequestStack, pullRequestStack == .idle { await refreshPullRequestStack() }
  }
  /// Reads native positions first, then branch relationships if the provider has no native stack.
  public func refreshPullRequestStack() async {
    guard let url = openPullRequest, let scope = stackScope else { return }
    _ = await loadScopedPR(\.stackLoad, scope: scope, current: \.stackScope, options: .keepExisting)
    { ticket in
      var stack: PullRequestStack?
      if servesPullRequestMethod("GetPullRequestNativeStack") {
        stack = try await core.pullRequestStack(sessionId: sessionID, prUrl: url, native: true)
        guard ticket == stackLoad.generation, stackScope == scope else { throw CancellationError() }
        (confirmedStackScope, stackMergesOnProvider) = (scope, stack != nil)
      }
      if stack == nil, servesPullRequestMethod("GetPullRequestStack") {
        stack = try await core.pullRequestStack(sessionId: sessionID, prUrl: url, native: false)
      }
      return stack
    }
  }
  func readFeatures(forJournal: Bool = false, refresh: Bool = false) async throws -> PanelFeatures {
    guard let scope = featureScope() else { throw CancellationError() }
    if !refresh, loadedFeatureScope == scope, let features, let featuresReadAt,
      featuresReadAt.duration(to: .now) < .seconds(30) || (!forJournal && inspectorReadFeatures)
    {
      if !forJournal { inspectorReadFeatures = true }
      return features
    }
    let advertised: PanelFeatures
    do { advertised = try await core.panelFeatures() } catch {
      guard featureScope() == scope else { throw CancellationError() }
      featuresReadAt = nil
      if !forJournal || !inspectorReadFeatures || loadedFeatureScope != scope {
        loadedFeatureScope = nil
      }
      throw error
    }
    guard featureScope() == scope, !Task.isCancelled else { throw CancellationError() }
    if loadedFeatureScope != scope || !advertised.hostPullRequests {
      hostPullRequestMethods = .idle
    }
    inspectorReadFeatures = !forJournal || (loadedFeatureScope == scope && inspectorReadFeatures)
    (loadedFeatureScope, featuresReadAt, advertisedFeatures) = (scope, .now, advertised)
    return advertised
  }
  /// Whether the server lets session agents drive a browser through Chrome DevTools.
  public var offersAgentBrowser: Bool { features?.agentBrowserDevtools == true }
  /// Reads which browser the session's agent drives, where the server offers the agent browser.
  public func loadBrowserTarget() async {
    await loadFeatures()
    guard offersAgentBrowser else { return }
    await runCatching(error: \.browserTargetError) {
      let target = try await $0.browserTarget(sessionId: sessionID)
      if browserTarget != target { browserTarget = target }
    }
  }
  /// Points the session's agent at `target`.
  public func setBrowserTarget(_ target: BrowserTarget) async -> CoreError? {
    let previous = browserTarget
    browserTarget = target
    do {
      try await core.setBrowserTarget(sessionId: sessionID, target: target)
      return nil
    } catch {
      if browserTarget == target { browserTarget = previous }
      return coreError(error)
    }
  }
}

struct PanelFeatureScope: Equatable {
  var server: ConnectedServer?
  var revision: UInt64 = 0
}

/// How the user ordered the PR list.
public enum PullRequestListOrder: Hashable, Sendable {
  case session
  case diff
  case updated
}

@Observable private final class BranchPullRequestChoices {
  enum Selection: Equatable {
    case declined
    case pullRequest(String)
  }
  static let shared = BranchPullRequestChoices()
  var values: [String: Selection] = [:]
}

extension SessionPanelStore {
  private var listScope: String? { usesHostPullRequests ? writeKey("list") : nil }
  private var branchChoice: BranchPullRequestChoices.Selection? {
    get { branchChoiceScope.flatMap { BranchPullRequestChoices.shared.values[$0] } }
    set {
      if let key = branchChoiceScope { BranchPullRequestChoices.shared.values[key] = newValue }
    }
  }
  /// The checked-out branch and candidates are visible only to the viewer who read them.
  public var currentBranch: String? { observedListScope == listScope ? discoveredBranch : nil }
  /// Current candidates or a failure retryable from the list.
  public var branchCandidates: CreationLoad<BranchPullRequests> {
    listScope != nil && observedListScope == listScope ? discoveredPulls : .idle
  }
  /// The session, account and branch for which a choice was offered.
  public var branchChoiceScope: String? {
    guard let key = listScope, let branch = currentBranch else { return nil }
    return [key, branch, branchReader ?? ""].map { "\($0.utf8.count):\($0)" }.joined()
  }
  /// An explicit choice of none is retained until the user changes their mind.
  public var declinedBranchCandidates: Bool { branchChoice == .declined }
  /// The unique authoritative match, or the candidate selected by the user for this branch.
  public var chosenBranchPullRequest: DiscoveredPullRequest? {
    guard let result = branchCandidates.value, branchChoiceScope != nil else { return nil }
    switch branchChoice {
    case .declined: return nil
    case .pullRequest(let url):
      if let row = result.candidates.first(where: { $0.url == url }) { return row }
    case nil: break
    }
    return result.candidates.count == 1 && !result.hasMore ? result.candidates.first : nil
  }
  /// Selects a visible candidate or explicitly says this branch has none of them.
  public func chooseBranchPullRequest(_ url: String?) {
    if let url {
      if branchCandidates.value?.candidates.contains(where: { $0.url == url }) == true {
        branchChoice = .pullRequest(url)
      }
    } else {
      branchChoice = .declined
    }
  }
  /// Removes the temporary choice so the branch candidates can be chosen again.
  public func forgetBranchChoice() { branchChoice = nil }
  /// The stored list, with the host's confirmed branch in place of any inferred association.
  public var displayedPullRequests: CreationLoad<SessionPullRequests> {
    guard var list = pullRequests.value else { return pullRequests }
    if branchCandidates.value != nil {
      list.pullRequests.removeAll { $0.relationship == "inferred" }
      if let row = chosenBranchPullRequest, let url = URL(string: row.url),
        !list.pullRequests.contains(where: { $0.url == row.url })
      {
        let repository = url.pathComponents.dropFirst().prefix(2).joined(separator: "/")
        list.pullRequests.insert(
          SessionPullRequest(
            url: row.url, host: url.host ?? "", repository: repository, number: row.number,
            title: row.title, relationship: "inferred", providerName: "GitHub", status: row.status,
            stateCheckedAt: nil, provider: "github"), at: 0)
      }
    }
    if listOrder != .session { list.pullRequests = sortedPullRequests(list.pullRequests) }
    return .loaded(list)
  }
  private func refreshBranchCandidates() async {
    guard let scope = writeKey("list"), reportedHostAvailability != .offline,
      servesPullRequestMethod("GetPullRequest")
    else { return }
    let discoverBranches = listScope != nil && servesPullRequestMethod("ListBranchPullRequests")
    branchGeneration += 1
    let generation = branchGeneration
    var readOverview = false
    do {
      let info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
      guard generation == branchGeneration, scope == writeKey("list") else { return }
      (readOverview, baseRemoteScope, workspaceBaseChoices) = (true, scope, info.baseRemotes)
      guard discoverBranches else { return }
      try await readBranchCandidates(info, scope: scope, generation: generation)
    } catch {
      guard generation == branchGeneration, scope == writeKey("list") else { return }
      if !readOverview && !coreError(error).isConnectivityProblem { workspaceBaseChoices = [] }
      guard discoverBranches else { return }
      observedListScope = scope
      if discoveredPulls.value == nil { discoveredPulls = .failed(coreError(error)) }
    }
  }
  private func readBranchCandidates(
    _ info: PullRequestInfo, scope: String, generation: Int
  ) async throws {
    if currentBranch != info.branch || branchReader != info.selectedAccount {
      discoveredPulls = .idle
    }
    observedListScope = scope
    guard info.provider == "github" else {
      (discoveredBranch, discoveredPulls) = (nil, .idle)
      return
    }
    (discoveredBranch, branchReader) = (info.branch, info.selectedAccount)
    guard let branch = info.branch, !branch.isEmpty else { return }
    let result = try await core.branchPullRequests(sessionId: sessionID, branch: branch)
    guard generation == branchGeneration, scope == listScope else { return }
    if discoveredPulls != .loaded(result) { discoveredPulls = .loaded(result) }
  }
  /// Workspace remotes offered by the currently connected viewer's host.
  public var workspaceBaseRemotes: [PullRequestBaseRemote] {
    guard let scope = baseRemoteScope, scope == writeKey("list"), offersPullRequests,
      servesPullRequestMethod("GetPullRequest"), reportedHostAvailability != .offline,
      workspaceBaseChoices.count > 1
    else { return [] }
    return workspaceBaseChoices
  }
  /// Sets the checkout's base. A fresh host read reconciles a lost acknowledgement.
  public func setBaseRemote(_ remote: PullRequestBaseRemote) async {
    guard let scope = baseRemoteScope, workspaceBaseRemotes.contains(remote), !remote.selected,
      pendingEdit == nil
    else { return }
    let result = await edit(.baseRemote) {
      try await $0.setPullRequestBaseRemote(
        sessionId: $1, remote: remote.name, repository: remote.repository)
    }
    guard writeKey("list") == scope else { return }
    if let result {
      workspaceBaseChoices = result.baseRemotes
      referenceInfo = result
    }
    await reloadPullRequests()
  }
  /// Resolves a full link.
  public func findPullRequest(_ text: String) async throws -> DiscoveredPullRequest {
    guard listScope != nil, servesPullRequestMethod("LookupPullRequest")
    else { throw CoreError.InvalidState(message: "This host cannot look up pull requests.") }
    let scope = listScope
    var link = text.trimmed
    if let number = UInt64(link.trimmingCharacters(in: CharacterSet(charactersIn: "#"))), number > 0
    {
      let info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
      guard let repo = info.repository, let host = info.workspaceHost, !host.isEmpty else {
        throw CoreError.InvalidState(message: "Enter a full pull request URL for this repository.")
      }
      link = "https://\(host)/\(repo)/pull/\(number)"
    }
    let result = try await core.lookupPullRequest(sessionId: sessionID, prUrl: link)
    guard listScope == scope
    else { throw CoreError.InvalidState(message: "The selected server or viewer changed.") }
    return result
  }
  /// List-row counts and times bound to the signed-in viewer.
  public var listStats: [String: PullRequestListStat] {
    usesHostPullRequests && viewedScope?() == statsViewer && statsViewer != nil ? currentStats : [:]
  }
  private func sortedPullRequests(_ requests: [SessionPullRequest]) -> [SessionPullRequest] {
    let stats = listStats
    let order = listOrder
    func size(_ row: PullRequestListStat?) -> Double {
      guard let added = row?.additions, let deleted = row?.deletions else { return -1 }
      return Double(added) + Double(deleted)
    }
    return requests.enumerated().sorted { left, right in
      let lhs = stats[left.element.url]
      let rhs = stats[right.element.url]
      if order == .diff, size(lhs) != size(rhs) { return size(lhs) > size(rhs) }
      if order == .updated, lhs?.updatedAt != rhs?.updatedAt {
        return (lhs?.updatedAt ?? "") > (rhs?.updatedAt ?? "")
      }
      return left.offset < right.offset
    }.map(\.element)
  }
  private func refreshListStats() async {
    guard usesHostPullRequests, servesPullRequestMethod("GetPullRequestListStats"),
      let viewer = viewedScope?(), let linked = displayedPullRequests.value?.pullRequests
    else { return }
    statsGeneration += 1
    let generation = statsGeneration
    let urls = Set(linked.filter { $0.provider == "github" }.map(\.url))
    var found = listStats.filter { urls.contains($0.key) }
    for group in Dictionary(grouping: urls, by: { URL(string: $0)?.host?.lowercased() }).values {
      for start in stride(from: 0, to: group.count, by: 25) {
        let batch = Array(group[start..<min(group.count, start + 25)])
        if let stats = try? await core.pullRequestListStats(sessionId: sessionID, prUrls: batch) {
          for url in batch { found.removeValue(forKey: url) }
          for row in stats { found[row.url] = row }
        }
        guard generation == statsGeneration, viewedScope?() == viewer else { return }
      }
    }
    statsViewer = viewer
    if currentStats != found { currentStats = found }
  }
  /// The host-search results followed by choices already listed for this repository.
  public var availableReviewerChoices: CreationLoad<ReviewCandidates> {
    guard let scope = publicationScope, reviewerSearchScope == scope,
      var found = reviewerSearchResult
    else { return reviewCandidates }
    found.candidates = found.candidates.appendingUnseen(reviewCandidates.value?.candidates ?? []) {
      "\($0.kind):\($0.login.lowercased())"
    }
    return .loaded(found)
  }
  /// Searches only the current account's host.
  public func searchReviewers(_ text: String) async {
    guard let scope = publicationScope, let url = openPullRequest,
      servesPullRequestMethod("SearchReviewers")
    else { return }
    reviewerSearchGeneration += 1
    let generation = reviewerSearchGeneration
    let query = text.trimmed
    if query.isEmpty || query.count > 256 {
      reviewerSearchResult = nil
      return
    }
    guard
      let found = try? await core.searchPullRequestReviewers(
        sessionId: sessionID, prUrl: url, text: query), !Task.isCancelled,
      generation == reviewerSearchGeneration, scope == publicationScope
    else { return }
    reviewerSearchScope = scope
    reviewerSearchResult = found
  }
  /// A stable viewer, PR and provider account scope for Markdown completion results.
  public var editorCompletionScope: String? {
    servesPullRequestMethod("SearchCompletions") ? publicationScope : nil
  }
  /// Returns only results for the authenticated PR that requested the search.
  public func editorCompletions(
    references: Bool, text: String
  ) async -> [PullRequestEditorCompletion] {
    guard let scope = editorCompletionScope, let url = openPullRequest else { return [] }
    let candidates = try? await core.pullRequestCompletions(
      sessionId: sessionID, prUrl: url, references: references, query: text)
    return editorCompletionScope == scope ? candidates ?? [] : []
  }
}

/// Who keeps the session's pull requests fresh while it is on screen.
nonisolated public enum PullRequestWatcher: Hashable, Sendable {
  case panel
  case composer
}

/// What the poll waits on; a test passes one it fires by hand.
nonisolated public protocol PullRequestPollTimer: Sendable { func wait(_ duration: Duration) async }

nonisolated struct SystemPullRequestPollTimer: PullRequestPollTimer {
  func wait(_ duration: Duration) async { await sleepUnlessCancelled(for: duration) }
}

nonisolated struct PullRequestPollProgress: Equatable, Sendable {
  var sinceDetail: Duration = .zero
  var sinceList: Duration = .zero
  var offlineRetries: UInt32 = 0
}

extension SessionPanelStore {
  /// Keeps the session's PRs fresh until the calling task is cancelled.
  public func watch(_ watcher: PullRequestWatcher, resumed: Bool = false) async {
    if resumed, !Task.isCancelled { await refreshForWatcher(watcher) }
    guard !Task.isCancelled else { return }
    watchers[watcher, default: 0] += 1
    restartPolling()
    await untilCancelled()
    let remaining = (watchers[watcher] ?? 1) - 1
    watchers[watcher] = remaining > 0 ? remaining : nil
    restartPolling()
  }
  func restartPolling() {
    pollTask?.cancel()
    (pollTask, pollRests) = (nil, false)
    guard !watchers.isEmpty else { return }
    let timer = pollTimer
    // A detail that already found the host offline starts with the backoff.
    let offline =
      detailPollInterval != nil && (detailRefreshError ?? detail.error)?.isHostOffline == true
    pollTask = Task { [weak self] in
      var progress = PullRequestPollProgress(offlineRetries: offline ? 1 : 0)
      while let delay = self?.nextPollDelay(progress) {
        await timer.wait(delay)
        guard !Task.isCancelled, let self else { return }
        progress = await pollDue(progress, after: delay)
      }
      if !Task.isCancelled { self?.pollRests = true }
    }
  }
  func resumePollingIfRested() { if pollRests { restartPolling() } }
  private var detailPollInterval: Duration? {
    guard watchers[.panel] != nil, openPullRequest != nil else { return nil }
    if hostRecovery == .repository { return .seconds(2) }
    return (detail.value?.polling ?? pullRequestPollingWithoutInfo()).panelMs.map {
      .milliseconds($0)
    }
  }
  private var listPollInterval: Duration? {
    guard (watchers[.panel] != nil && openPullRequest == nil) || watchers[.composer] != nil,
      offersPullRequests
    else { return nil }
    return pullRequestLinkedPollMs(statuses: linkedStatuses).map { .milliseconds($0) }
  }
  private var linkedStatuses: [PullRequestStatus] {
    (pullRequests.value?.pullRequests ?? []).map {
      switch liveConditions[$0.url] {
      case .merged: .merged
      case .closed: .closed
      default: $0.status
      }
    }
  }
  private func nextPollDelay(_ progress: PullRequestPollProgress) -> Duration? {
    if progress.offlineRetries > 0 {
      return pullRequestHostOfflineRetryMs(attempt: progress.offlineRetries - 1).map {
        .milliseconds($0)
      }
    }
    return [
      detailPollInterval.map { max($0 - progress.sinceDetail, .zero) },
      listPollInterval.map { max($0 - progress.sinceList, .zero) },
    ].compactMap(\.self).min()
  }
  private func pollDue(
    _ progress: PullRequestPollProgress, after delay: Duration
  ) async -> PullRequestPollProgress {
    var next = progress
    next.sinceDetail += delay
    next.sinceList += delay
    let retrying = progress.offlineRetries > 0
    var offline = false
    if let interval = detailPollInterval, retrying || next.sinceDetail >= interval {
      await reloadDetail(refreshingFiles: false)
      next.sinceDetail = .zero
      offline = offline || (detailRefreshError ?? detail.error)?.isHostOffline == true
    }
    if let interval = listPollInterval, retrying || next.sinceList >= interval {
      offline = await readPullRequests() || offline
      next.sinceList = .zero
    }
    next.offlineRetries = offline ? progress.offlineRetries + 1 : 0
    return next
  }
  private func refreshForWatcher(_ watcher: PullRequestWatcher) async {
    if watcher == .panel, openPullRequest != nil {
      await reloadDetail(refreshingFiles: false)
    } else if pullRequests != .idle {
      await reloadPullRequests()
    }
  }
  private func untilCancelled() async {
    let (stream, continuation) = AsyncStream<Never>.makeStream()
    await withTaskCancellationHandler {
      for await _ in stream {}
    } onCancel: {
      continuation.finish()
    }
  }
  /// The session's live host signal, when the server reports one.
  public var reportedHostAvailability: SessionHostAvailability { hostAvailability() }
  /// Records only an actual offline-to-online transition, including across repeated observations.
  @discardableResult public func observeHostAvailability(
    _ availability: SessionHostAvailability
  ) -> Bool {
    guard availability != .unknown else { return false }
    let returned = lastHostAvailability == .offline && availability == .online
    lastHostAvailability = availability
    if returned { hostReturnedAt = .now }
    return returned
  }
  func observeHostRead(_ result: CreationLoad<PullRequestInfo>) {
    guard usesHostPullRequests else { return }
    if let error = result.error, error.isHostOffline || error.isConnectivityProblem {
      failedHostReads += 1
      return
    }
    if failedHostReads > 0, result.value != nil { hostReturnedAt = .now }
    failedHostReads = 0
  }
  /// A brief network interruption keeps the last successful PR on screen quietly.
  public var showsLastLoadedHostDetail: Bool { detailRefreshError != nil && failedHostReads >= 2 }
  /// Whether the PR detail needs a reconnect, retry, or repository startup state.
  public var hostRecovery: PullRequestHostRecovery? {
    guard usesHostPullRequests, detail.value?.pullRequest == nil else { return nil }
    let recent = hostReturnedAt.map { Date.now.timeIntervalSince($0) < 60 } ?? false
    switch failedHostReads {
    case 1: return .waiting
    case 2: return .reconnecting
    case 3...: return .unreachable(returned: recent)
    default: break
    }
    guard recent, let info = detail.value, info.provider == "github",
      case .repositoryUnresolved = info.availability, !info.accounts.isEmpty
    else { return nil }
    let checks = info.accounts.map(\.state)
    return checks.contains("success") || checks.allSatisfy { $0 == "timeout" } ? .repository : nil
  }
}

/// First-load states for a host that stopped answering or returned recently.
nonisolated public enum PullRequestHostRecovery: Equatable, Sendable {
  case waiting
  case reconnecting
  case unreachable(returned: Bool)
  case repository
}
