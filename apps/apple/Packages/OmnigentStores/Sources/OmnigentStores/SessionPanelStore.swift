import Foundation
public import Observation
public import OmnigentCoreFFI
public import OmnigentWorkspaceUI

/// The right panel's server data for one session: which panel features the server offers
/// (content search, stored pull requests), the session's linked pull requests, and the open
/// pull request's live detail, which the session's host reads from its provider.
@Observable
public final class SessionPanelStore {
  /// The session.
  public let sessionID: String
  /// The server's panel features, once read; `nil` until then, or after a failed read
  /// (``featuresError``).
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
  @ObservationIgnored fileprivate var hostAvailability: @MainActor () -> SessionHostAvailability = { .unknown }
  /// The linked pull requests.
  public private(set) var pullRequests: CreationLoad<SessionPullRequests> = .idle
  /// The pull request the panel shows in detail; `nil` shows the list.
  public internal(set) var openPullRequest: String?
  /// The open pull request's live detail.
  public internal(set) var detail: CreationLoad<PullRequestInfo> = .idle
  /// The workspace-scoped PR info, shared by chat reference readers.
  public internal(set) var referenceInfo: PullRequestInfo?
  @ObservationIgnored private var readingReferenceInfo = false

  /// Reads the checkout identity only when a message contains a PR reference.
  public func loadChatReferenceInfo() async {
    guard referenceInfo == nil, !readingReferenceInfo else { return }
    readingReferenceInfo = true
    defer { readingReferenceInfo = false }
    referenceInfo = try? await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
  }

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
  /// The pull requests in the current provider or branch-derived stack.
  var readStack: CreationLoad<PullRequestStack?> = .idle
  var readStackScope: String?
  var comparedStackBasis: PullRequestStackDiffBasis?
  var comparedStackPatch: CreationLoad<PullRequestFiles> = .idle
  var comparingStackGeneration = 0
  var stackChoiceRevision = 0
  var automaticStackDiff: @MainActor () -> Bool = { false }
  var stackReadGeneration = 0
  var confirmedStackScope: String?
  var stackMergesOnProvider = false
  var queueRead: CreationLoad<PullRequestMergeQueue> = .idle
  var queueReadScope: String?
  var queueGeneration = 0
  var threadReadScope: String?
  var privateReview: CreationLoad<PendingReviewPage> = .idle
  var privateReviewScope: String?
  var reviewReadGeneration = 0
  var draftRecoveryRevision = 0
  /// The lines a new review thread is being written on, and its text.
  public internal(set) var newReviewThread: ReviewThreadDraft?
  /// Replies being written, by thread.
  public internal(set) var reviewReplies: [String: String] = [:]
  /// The browser the session's agent drives, once read; `nil` before, or where the server
  /// offers no agent browser.
  public internal(set) var browserTarget: BrowserTarget?
  /// Why the browser choice could not be read.
  public internal(set) var browserTargetError: CoreError?

  let core: ClientCore
  private var generation = 0
  var detailGeneration = 0
  /// The head the shown files were read at; a poll re-reads them only when it moves.
  @ObservationIgnored var filesHead: String?
  /// How many views of each kind watch the PRs (``watch(_:resumed:)``).
  @ObservationIgnored var watchers: [PullRequestWatcher: Int] = [:]
  @ObservationIgnored var pollTask: Task<Void, Never>?
  /// The poll found nothing to watch and stopped; the next read from outside restarts it.
  @ObservationIgnored var pollRests = false
  let pollTimer: any PullRequestPollTimer
  /// The commit or "since" start ``commitPatch`` was read for.
  @ObservationIgnored var commitPatchKey: String?
  /// The listed head ``commits`` was read at.
  @ObservationIgnored var commitsReadHead: String?
  /// Bumps scroll requests so a repeated one is new.
  @ObservationIgnored var scrollTokens = 0
  /// Where viewed marks are kept on this device.
  public let viewedMarks: PullRequestViewedMarks
  /// The server and the signed-in user viewed marks are kept under; `nil` keeps none.
  @ObservationIgnored public var viewedScope: (@MainActor () -> PullRequestViewedScope?)?
  /// Attaches a new local review comment to the session's composer.
  @ObservationIgnored public var attachReviewComment: (@MainActor (LocalReviewComment) -> Void)?
  /// Takes a deleted local review comment off the session's composer.
  @ObservationIgnored public var detachReviewComment: (@MainActor (String) -> Void)?
  /// Where the new-thread card's destination choice is remembered.
  let writeHolds: PullRequestWriteHolds
  let preferences: UserDefaults

  init(
    sessionID: String, core: ClientCore,
    pollTimer: any PullRequestPollTimer = SystemPullRequestPollTimer(),
    viewedMarks: PullRequestViewedMarks = .shared, preferences: UserDefaults = .standard,
    writeHolds: PullRequestWriteHolds = .shared
  ) {
    self.sessionID = sessionID
    self.core = core
    self.pollTimer = pollTimer
    self.viewedMarks = viewedMarks
    self.preferences = preferences
    self.writeHolds = writeHolds
    diffLayout =
      preferences.string(forKey: Self.diffLayoutKey).flatMap(DiffLayoutMode.init) ?? .unified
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
    } catch is CancellationError {
      return
    } catch {
      guard featureScope() == scope else { return }
      featuresError = coreError(error)
    }
  }

  /// Reads the linked pull requests when the server stores them. The previous list stays on
  /// screen while it reloads; a read started later wins over one still in flight.
  public func reloadPullRequests() async {
    await loadHostPullRequestMethods()
    await readPullRequests()
    resumePollingIfRested()
  }

  /// One read of the linked pull requests and their live conditions.
  /// - Returns: Whether a live read found the session's host offline.
  @discardableResult
  private func readPullRequests() async -> Bool {
    await loadFeatures()
    guard offersPullRequests else { return false }
    generation += 1
    let current = generation
    if pullRequests.value == nil { pullRequests = .loading }
    let result: CreationLoad<SessionPullRequests>
    do {
      result = .loaded(try await core.sessionPullRequests(sessionId: sessionID))
    } catch {
      result = .failed(coreError(error))
    }
    if current == generation, pullRequests != result { pullRequests = result }
    guard current == generation else { return false }
    async let live = refreshLiveConditions()
    await refreshBranchCandidates()
    await refreshListStats()
    return await live
  }

  /// Re-reads the pull requests when they were read before, and the open one, for example
  /// after a turn that may have opened or pushed to one.
  public func refreshPullRequestsIfShown() async {
    guard pullRequests != .idle else { return }
    await reloadPullRequests()
    await reloadDetail()
  }
}

extension ConnectionStore {
  /// The right panel's server data for `sessionID`.
  /// - Parameter sessionID: The session.
  /// - Returns: The store, or `nil` when the core did not start.
  public func makePanelStore(_ sessionID: String) -> SessionPanelStore? {
    guard let core else { return nil }
    let store = SessionPanelStore(sessionID: sessionID, core: core)
    store.featureScope = { [weak self] in
      guard let self, let server = connectedServer else { return nil }
      return PanelFeatureScope(server: server, revision: panelFeatureRevision)
    }
    store.hostAvailability = { [weak self] in
      guard let online = self?.openConversation(sessionID)?.header?.settings?.hostOnline else {
        return .unknown
      }
      return online ? .online : .offline
    }
    store.automaticStackDiff = { [weak self] in
      guard let pages = self?.pages, let flag = pages.featureDefault(.stackDiff) else {
        return false
      }
      return pages.override(for: .stackDiff).resolved(flag.enabled)
    }
    store.viewedScope = { [weak self] in
      self?.connectedServer.map {
        PullRequestViewedScope(server: $0.baseUrl, user: $0.userId)
      }
    }
    return store
  }
}

extension SessionPanelStore {
  // MARK: - Lifecycle

  /// The current authenticated session offers a GitHub lifecycle action or stack read.
  private var hasLifecycleHost: Bool {
    usesHostPullRequests && detail.value?.provider == "github"
  }

  /// Lifecycle transitions appropriate to the exact pull request and the methods its host serves.
  public var offeredLifecycleChanges: [PullRequestLifecycleChange] {
    guard hasLifecycleHost, let status = detail.value?.pullRequest?.status else { return [] }
    switch status {
    case .open, .draft:
      var choices: [PullRequestLifecycleChange] = []
      if servesPullRequestMethod("SetPullRequestDraft") {
        choices.append(status == .draft ? .markReady : .makeDraft)
      }
      if servesPullRequestMethod("SetPullRequestState") { choices.append(.close) }
      return choices
    case .closed: return servesPullRequestMethod("SetPullRequestState") ? [.reopen] : []
    case .merged, .unknown: return []
    }
  }

  /// Sends the chosen transition once through the route on which it was offered.
  @discardableResult public func changeLifecycle(
    _ change: PullRequestLifecycleChange, on url: String
  ) async -> Bool {
    guard openPullRequest == url, offeredLifecycleChanges.contains(change) else { return false }
    let evidence: PullRequestWriteEvidence =
      switch change {
      case .close: .openState(open: false)
      case .reopen: .openState(open: true)
      case .makeDraft: .draftState(draft: true)
      case .markReady: .draftState(draft: false)
      }
    let changed: Void? = await edit(.lifecycle, evidence: evidence) { core, session in
      guard self.openPullRequest == url, self.offeredLifecycleChanges.contains(change) else {
        throw CoreError.InvalidState(
          message: "The pull request changed. Refresh before continuing.")
      }
      try await core.changePullRequestLifecycle(sessionId: session, prUrl: url, change: change)
    }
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
  public var stackScope: String? {
    guard offersPullRequestStack, let url = openPullRequest, let key = writeKey(url) else {
      return nil
    }
    return key + ":" + (detail.value?.selectedAccount ?? "")
  }

  /// Stack members can only be shown under the account that read them.
  public var pullRequestStack: CreationLoad<PullRequestStack?> {
    guard let scope = stackScope, readStackScope == scope else { return .idle }
    return readStack
  }

  func loadStackIfNeeded() async {
    if offersPullRequestStack, pullRequestStack == .idle { await refreshPullRequestStack() }
  }

  /// Reads native positions first, then branch relationships if the provider has no native stack.
  public func refreshPullRequestStack() async {
    guard let url = openPullRequest, let scope = stackScope else { return }
    stackReadGeneration += 1
    let generation = stackReadGeneration
    if pullRequestStack.value == nil { readStack = .loading }
    readStackScope = scope
    do {
      var stack: PullRequestStack?
      if servesPullRequestMethod("GetPullRequestNativeStack") {
        stack = try await core.pullRequestStack(sessionId: sessionID, prUrl: url, native: true)
        guard generation == stackReadGeneration, stackScope == scope else { return }
        confirmedStackScope = scope
        stackMergesOnProvider = stack != nil
      }
      if stack == nil, servesPullRequestMethod("GetPullRequestStack") {
        stack = try await core.pullRequestStack(sessionId: sessionID, prUrl: url, native: false)
      }
      guard generation == stackReadGeneration, stackScope == scope else { return }
      if readStack != .loaded(stack) { readStack = .loaded(stack) }
    } catch {
      guard generation == stackReadGeneration, stackScope == scope else { return }
      readStack = .failed(coreError(error))
    }
  }
}

// MARK: - Features

/// A successful capability read belongs to this viewer and connection refresh.
struct PanelFeatureScope: Equatable {
  var server: ConnectedServer?
  var revision: UInt64 = 0
}

extension SessionPanelStore {
  /// The journal and the inspector use the same server capability response.
  func readFeatures(forJournal: Bool = false, refresh: Bool = false) async throws -> PanelFeatures {
    guard let scope = featureScope() else { throw CancellationError() }
    // A just-opened journal and inspector can share the same response. A later first visit
    // reads the operator's current flags; an already-open inspector retains its own result.
    if !refresh, loadedFeatureScope == scope, let features, let featuresReadAt,
      featuresReadAt.duration(to: .now) < .seconds(30) || (!forJournal && inspectorReadFeatures)
    {
      if !forJournal { inspectorReadFeatures = true }
      return features
    }
    let advertised: PanelFeatures
    do {
      advertised = try await core.panelFeatures()
    } catch {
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
    loadedFeatureScope = scope
    featuresReadAt = .now
    advertisedFeatures = advertised
    return advertised
  }
}

extension SessionPanelStore {
  // MARK: - Browser Target

  /// Whether the server lets session agents drive a browser through Chrome DevTools.
  public var offersAgentBrowser: Bool { features?.agentBrowserDevtools == true }

  /// Reads which browser the session's agent drives, where the server offers the agent browser.
  /// A failed read keeps the last choice and records ``browserTargetError``.
  public func loadBrowserTarget() async {
    await loadFeatures()
    guard offersAgentBrowser else { return }
    do {
      let target = try await core.browserTarget(sessionId: sessionID)
      if browserTarget != target { browserTarget = target }
      browserTargetError = nil
    } catch {
      browserTargetError = coreError(error)
    }
  }

  /// Points the session's agent at `target`. The choice shows at once and is put back when
  /// the server refuses it.
  /// - Parameter target: The browser.
  /// - Returns: Why the change failed (`forbidden` for `local` from anyone but the owner of an
  ///   unshared session); `nil` once it is saved.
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

// MARK: - Discovery

/// How the user ordered the PR list.
public enum PullRequestListOrder: Hashable, Sendable {
  /// The session's association order.
  case session
  /// Most changed lines first.
  case diff
  /// Most recently updated first.
  case updated
}

/// A branch selection lasts across windows during the current run under the same viewer and host.
@Observable final class BranchPullRequestChoices {
  enum Selection {
    case none
    case pullRequest(String)
  }
  static let shared = BranchPullRequestChoices()
  var values: [String: Selection] = [:]
}

extension SessionPanelStore {
  private var listScope: String? {
    guard usesHostPullRequests else { return nil }
    return writeKey("list")
  }

  /// The checked-out branch and candidates are visible only to the viewer who read them.
  public var currentBranch: String? { observedListScope == listScope ? discoveredBranch : nil }
  /// Current candidates or a failure retryable from the list.
  public var branchCandidates: CreationLoad<BranchPullRequests> {
    guard listScope != nil, listScope == observedListScope else { return .idle }
    return discoveredPulls
  }

  /// The session, account and branch for which a choice was offered.
  public var branchChoiceScope: String? {
    guard let key = listScope, let branch = currentBranch else { return nil }
    return [key, branch, branchReader ?? ""].map { "\($0.utf8.count):\($0)" }.joined()
  }

  /// An explicit choice of none is retained until the user changes their mind.
  public var declinedBranchCandidates: Bool {
    guard let key = branchChoiceScope,
      case .some(.none) = BranchPullRequestChoices.shared.values[key]
    else { return false }
    return true
  }

  /// The unique authoritative match, or the candidate selected by the user for this branch.
  public var chosenBranchPullRequest: DiscoveredPullRequest? {
    guard let result = branchCandidates.value, let key = branchChoiceScope else { return nil }
    if let choice = BranchPullRequestChoices.shared.values[key] {
      switch choice {
      case .none: return nil
      case .pullRequest(let url):
        if let row = result.candidates.first(where: { $0.url == url }) { return row }
      }
    }
    return result.candidates.count == 1 && !result.hasMore ? result.candidates.first : nil
  }

  /// Selects a visible candidate or explicitly says this branch has none of them.
  public func chooseBranchPullRequest(_ url: String?) {
    guard let key = branchChoiceScope else { return }
    if let url {
      guard branchCandidates.value?.candidates.contains(where: { $0.url == url }) == true else {
        return
      }
      BranchPullRequestChoices.shared.values[key] = .pullRequest(url)
    } else {
      BranchPullRequestChoices.shared.values[key] = BranchPullRequestChoices.Selection.none
    }
  }

  /// Removes the temporary choice so the branch candidates can be chosen again.
  public func forgetBranchChoice() {
    if let key = branchChoiceScope {
      BranchPullRequestChoices.shared.values.removeValue(forKey: key)
    }
  }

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

  /// Looks up the current branch only on a capable host. Failed reads preserve established associations.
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
      readOverview = true
      baseRemoteScope = scope
      workspaceBaseChoices = info.baseRemotes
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

  private func readBranchCandidates(_ info: PullRequestInfo, scope: String, generation: Int)
    async throws
  {
    if currentBranch != info.branch || branchReader != info.selectedAccount {
      discoveredPulls = .idle
    }
    observedListScope = scope
    guard info.provider == "github" else {
      discoveredBranch = nil
      discoveredPulls = .idle
      return
    }
    discoveredBranch = info.branch
    branchReader = info.selectedAccount
    guard let branch = info.branch, !branch.isEmpty else { return }
    let result = try await core.branchPullRequests(sessionId: sessionID, branch: branch)
    guard generation == branchGeneration, scope == listScope else { return }
    if discoveredPulls != .loaded(result) { discoveredPulls = .loaded(result) }
  }

  /// Workspace remotes offered by the currently connected viewer's host.
  public var workspaceBaseRemotes: [PullRequestBaseRemote] {
    guard let scope = baseRemoteScope, scope == writeKey("list"),
      offersPullRequests, servesPullRequestMethod("GetPullRequest"),
      reportedHostAvailability != .offline, workspaceBaseChoices.count > 1
    else { return [] }
    return workspaceBaseChoices
  }

  /// Sets the checkout's base. A fresh host read reconciles a lost acknowledgement.
  public func setBaseRemote(_ remote: PullRequestBaseRemote) async {
    guard let scope = baseRemoteScope, workspaceBaseRemotes.contains(remote), !remote.selected,
      pendingEdit == nil
    else { return }
    let result = await edit(.baseRemote) { core, session in
      try await core.setPullRequestBaseRemote(
        sessionId: session, remote: remote.name, repository: remote.repository)
    }
    guard writeKey("list") == scope else { return }
    if let result {
      workspaceBaseChoices = result.baseRemotes
      referenceInfo = result
    }
    await reloadPullRequests()
  }

  /// Resolves a full link, or a number relative to the host's current repository, without linking it.
  public func findPullRequest(_ text: String) async throws -> DiscoveredPullRequest {
    guard listScope != nil, servesPullRequestMethod("LookupPullRequest") else {
      throw CoreError.InvalidState(message: "This host cannot look up pull requests.")
    }
    let scope = listScope
    var link = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let number = UInt64(link.trimmingCharacters(in: CharacterSet(charactersIn: "#"))), number > 0
    {
      let info = try await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
      guard let repo = info.repository, let host = info.workspaceHost, !host.isEmpty else {
        throw CoreError.InvalidState(message: "Enter a full pull request URL for this repository.")
      }
      link = "https://\(host)/\(repo)/pull/\(number)"
    }
    let result = try await core.lookupPullRequest(sessionId: sessionID, prUrl: link)
    guard listScope == scope else {
      throw CoreError.InvalidState(message: "The selected server or viewer changed.")
    }
    return result
  }
}

extension SessionPanelStore {
  // MARK: - List Stats

  /// List-row counts and times bound to the signed-in viewer.
  public var listStats: [String: PullRequestListStat] {
    guard usesHostPullRequests, let viewer = viewedScope?(), viewer == statsViewer else {
      return [:]
    }
    return currentStats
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

  /// Batches requests by their provider host; a failed batch retains its previously displayed counts.
  private func refreshListStats() async {
    guard usesHostPullRequests, servesPullRequestMethod("GetPullRequestListStats"),
      let viewer = viewedScope?(), let linked = displayedPullRequests.value?.pullRequests
    else { return }
    statsGeneration += 1
    let generation = statsGeneration
    let urls = Set(linked.filter { $0.provider == "github" }.map(\.url))
    var found = listStats.filter { urls.contains($0.key) }
    let hosts = Dictionary(grouping: urls) { URL(string: $0)?.host?.lowercased() }
    for group in hosts.values {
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
    let ids = Set(found.candidates.map { "\($0.kind):\($0.login.lowercased())" })
    found.candidates += (reviewCandidates.value?.candidates ?? []).filter {
      !ids.contains("\($0.kind):\($0.login.lowercased())")
    }
    return .loaded(found)
  }

  /// Searches only the current account's host. A later query or a PR switch invalidates older results.
  public func searchReviewers(_ text: String) async {
    guard let scope = publicationScope, let url = openPullRequest,
      servesPullRequestMethod("SearchReviewers")
    else { return }
    reviewerSearchGeneration += 1
    let generation = reviewerSearchGeneration
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if query.isEmpty || query.count > 256 {
      reviewerSearchResult = nil
      return
    }
    guard
      let found = try? await core.searchPullRequestReviewers(
        sessionId: sessionID, prUrl: url, text: query),
      !Task.isCancelled, generation == reviewerSearchGeneration, scope == publicationScope
    else { return }
    reviewerSearchScope = scope
    reviewerSearchResult = found
  }
  /// A stable viewer, PR and provider account scope for Markdown completion results.
  public var editorCompletionScope: String? {
    servesPullRequestMethod("SearchCompletions") ? publicationScope : nil
  }

  /// Returns only results for the authenticated PR that requested the search.
  public func editorCompletions(references: Bool, text: String) async
    -> [PullRequestEditorCompletion]
  {
    guard let scope = editorCompletionScope, let url = openPullRequest else { return [] }
    let candidates = try? await core.pullRequestCompletions(
      sessionId: sessionID, prUrl: url, references: references, query: text)
    return editorCompletionScope == scope ? candidates ?? [] : []
  }
}

// MARK: - Polling

/// Who keeps the session's pull requests fresh while it is on screen.
nonisolated public enum PullRequestWatcher: Hashable, Sendable {
  /// The Pull Requests tab: the open PR at the panel's cadence, otherwise each row's.
  case panel
  /// The composer's chip: the linked PRs at the list cadence.
  case composer
}

/// What the poll waits on; a test passes one it fires by hand.
nonisolated public protocol PullRequestPollTimer: Sendable {
  /// Waits `duration`, returning early when the task is cancelled.
  /// - Parameter duration: How long to wait.
  func wait(_ duration: Duration) async
}

/// The real clock.
nonisolated struct SystemPullRequestPollTimer: PullRequestPollTimer {
  func wait(_ duration: Duration) async {
    await sleepUnlessCancelled(for: duration)
  }
}

/// The poll's running counts: time since each read, and host-offline retries in a row.
nonisolated struct PullRequestPollProgress: Equatable, Sendable {
  var sinceDetail: Duration = .zero
  var sinceList: Duration = .zero
  var offlineRetries: UInt32 = 0
}

/// Polls the open PR and the linked ones as the web does while checks run and merges settle:
/// every 5 seconds (10 on a host that links PRs) for the open PR until it settles, every 30 for
/// list rows and the composer while any linked PR is open, with backoff while the host is
/// offline. Only watchers on screen poll (``watch(_:resumed:)``).
extension SessionPanelStore {
  /// Keeps the session's PRs fresh until the calling task is cancelled.
  /// - Parameters:
  ///   - watcher: Who is watching.
  ///   - resumed: The watcher shows again after being hidden, so it re-reads first.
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

  /// Starts the poll over from the current state, or stops it when nobody watches.
  func restartPolling() {
    pollTask?.cancel()
    pollTask = nil
    pollRests = false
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
      guard !Task.isCancelled else { return }
      self?.pollRests = true
    }
  }

  /// Starts a poll that rested once a read from outside it finds something to watch again.
  func resumePollingIfRested() {
    if pollRests { restartPolling() }
  }

  /// The open PR's interval while the panel shows it.
  private var detailPollInterval: Duration? {
    guard watchers[.panel] != nil, openPullRequest != nil else { return nil }
    if hostRecovery == .repository { return .seconds(2) }
    let polling = detail.value?.polling ?? pullRequestPollingWithoutInfo()
    return polling.panelMs.map { .milliseconds($0) }
  }

  /// The linked PRs' interval while the list or the composer shows them.
  private var listPollInterval: Duration? {
    let panelList = watchers[.panel] != nil && openPullRequest == nil
    guard panelList || watchers[.composer] != nil, offersPullRequests else { return nil }
    return pullRequestLinkedPollMs(statuses: linkedStatuses).map { .milliseconds($0) }
  }

  /// Each linked PR's status, a merge or close its host reported since included.
  private var linkedStatuses: [PullRequestStatus] {
    (pullRequests.value?.pullRequests ?? []).map { pullRequest in
      switch liveConditions[pullRequest.url] {
      case .merged: .merged
      case .closed: .closed
      default: pullRequest.status
      }
    }
  }

  /// The wait before the next read; `nil` rests until a watcher, a refresh or a turn end.
  private func nextPollDelay(_ progress: PullRequestPollProgress) -> Duration? {
    if progress.offlineRetries > 0 {
      return pullRequestHostOfflineRetryMs(attempt: progress.offlineRetries - 1)
        .map { .milliseconds($0) }
    }
    let detail = detailPollInterval.map { max($0 - progress.sinceDetail, .zero) }
    let list = listPollInterval.map { max($0 - progress.sinceList, .zero) }
    return [detail, list].compactMap(\.self).min()
  }

  /// Runs the reads that are due after waiting `delay`, and counts host-offline failures.
  private func pollDue(_ progress: PullRequestPollProgress, after delay: Duration) async
    -> PullRequestPollProgress
  {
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

  /// A watcher shows again: what it shows is read now rather than at its next tick.
  private func refreshForWatcher(_ watcher: PullRequestWatcher) async {
    if watcher == .panel, openPullRequest != nil {
      await reloadDetail(refreshingFiles: false)
    } else if pullRequests != .idle {
      await reloadPullRequests()
    }
  }

  /// Returns when the calling task is cancelled.
  private func untilCancelled() async {
    let (stream, continuation) = AsyncStream<Never>.makeStream()
    await withTaskCancellationHandler {
      for await _ in stream {}
    } onCancel: {
      continuation.finish()
    }
  }
}

extension CreationLoad {
  /// The failure, when the load failed.
  public var error: CoreError? {
    if case .failed(let error) = self { return error }
    return nil
  }
}

// MARK: - Host Recovery

/// First-load states for a host that stopped answering or returned recently.
nonisolated public enum PullRequestHostRecovery: Equatable, Sendable {
  /// Keep the initial loading indicator through a transient failure.
  case waiting
  /// More than one read failed and the watcher is reconnecting.
  case reconnecting
  /// Several consecutive reads failed. The user can explicitly check again.
  case unreachable(returned: Bool)
  /// The host answered again, but its repository check has timed out or is still starting.
  case repository
}

extension SessionPanelStore {
  /// The session's live host signal, when the server reports one.
  public var reportedHostAvailability: SessionHostAvailability { hostAvailability() }

  /// Records only an actual offline-to-online transition, including across repeated observations.
  @discardableResult public func observeHostAvailability(_ availability: SessionHostAvailability)
    -> Bool
  {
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
