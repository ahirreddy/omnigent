import Foundation
public import Observation
public import OmnigentCoreFFI

/// Lightweight session metadata for header controls, composer PR chip, and chat PR references.
@Observable public final class SessionPanelStore: SessionCoreStore {
  /// The session.
  public let sessionID: String
  /// The server's panel features, once read.
  public var features: PanelFeatures? {
    guard let scope = featureScope(), loadedFeatureScope?.server == scope.server else { return nil }
    return advertisedFeatures
  }
  private var advertisedFeatures: PanelFeatures?
  @ObservationIgnored fileprivate var featureScope: @MainActor () -> PanelFeatureScope? = {
    .init()
  }
  private var loadedFeatureScope: PanelFeatureScope?
  @ObservationIgnored var featuresReadAt: ContinuousClock.Instant?
  @ObservationIgnored private var inspectorReadFeatures = false
  /// Why the features could not be read.
  public internal(set) var featuresError: CoreError?
  /// The linked pull requests for the composer's chip.
  public private(set) var pullRequests: CreationLoad<SessionPullRequests> = .idle
  /// The workspace-scoped PR info, shared by chat reference readers.
  public internal(set) var referenceInfo: PullRequestInfo?
  @ObservationIgnored private var readingReferenceInfo = false
  /// Each linked pull request's condition as its host last read it, for the composer's chip.
  public internal(set) var liveConditions: [String: PullRequestCondition] = [:]
  /// Each linked pull request's checks as its host last read them.
  public internal(set) var liveChecks: [String: PullRequestChecks] = [:]
  /// The last read of the linked pull requests found the session's host offline.
  public internal(set) var linkedHostOffline = false
  /// The browser the session's agent drives, once read.
  public internal(set) var browserTarget: BrowserTarget?
  /// Why the browser choice could not be read.
  public internal(set) var browserTargetError: CoreError?
  let core: ClientCore
  private var generation = 0
  @ObservationIgnored private var watchers = 0
  @ObservationIgnored private var pollTask: Task<Void, Never>?
  @ObservationIgnored private var pollRests = false
  let pollTimer: any PullRequestPollTimer
  init(
    sessionID: String, core: ClientCore,
    pollTimer: any PullRequestPollTimer = SystemPullRequestPollTimer()
  ) { (self.sessionID, self.core, self.pollTimer) = (sessionID, core, pollTimer) }
  /// Reads the checkout identity only when a message contains a PR reference.
  public func loadChatReferenceInfo() async {
    guard referenceInfo == nil, !readingReferenceInfo else { return }
    readingReferenceInfo = true
    defer { readingReferenceInfo = false }
    referenceInfo = try? await core.pullRequestInfo(sessionId: sessionID, prUrl: nil)
  }
  /// Whether the server stores pull requests; `false` until the features are read.
  public var offersPullRequests: Bool { features?.pullRequests == true }
  /// Whether the server lets session agents drive a browser through Chrome DevTools.
  public var offersAgentBrowser: Bool { features?.agentBrowserDevtools == true }
  /// Reads the panel features once; a failure is kept and retried on the next call.
  public func loadFeatures() async {
    let scope = featureScope()
    do {
      _ = try await readFeatures()
      featuresError = nil
    } catch is CancellationError { return } catch {
      if featureScope() == scope { featuresError = coreError(error) }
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
    inspectorReadFeatures = !forJournal || (loadedFeatureScope == scope && inspectorReadFeatures)
    (loadedFeatureScope, featuresReadAt, advertisedFeatures) = (scope, .now, advertised)
    return advertised
  }
  /// Reads which browser the session's agent drives, where the server offers the agent browser.
  public func loadBrowserTarget() async {
    await loadFeatures()
    guard offersAgentBrowser else { return }
    await run(error: \.browserTargetError) {
      set(\.browserTarget, try await $0.browserTarget(sessionId: sessionID))
    }
  }
  /// Points the session's agent at `target`.
  public func setBrowserTarget(_ target: BrowserTarget) async -> CoreError? {
    let prev = browserTarget
    browserTarget = target
    do {
      try await core.setBrowserTarget(sessionId: sessionID, target: target)
      return nil
    } catch {
      if browserTarget == target { browserTarget = prev }
      return coreError(error)
    }
  }
  /// Reads the linked pull requests when the server stores them.
  public func reloadPullRequests() async {
    await readPullRequests()
    if pollRests { restartPolling() }
  }
  @discardableResult private func readPullRequests() async -> Bool {
    await loadFeatures()
    guard offersPullRequests else { return false }
    let cur = generation + 1
    await load(\.pullRequests, .keep, gen: \.generation) {
      try await $0.sessionPullRequests(sessionId: sessionID)
    }
    guard cur == generation else { return false }
    return await refreshLiveConditions()
  }
  /// Reads each open linked PR's live condition (checks, conflicts) for the composer's chip.
  @discardableResult public func refreshLiveConditions() async -> Bool {
    guard let linked = pullRequests.value?.pullRequests else { return false }
    let open = linked.filter {
      $0.status != .merged && $0.status != .closed && liveConditions[$0.url] != .merged
        && liveConditions[$0.url] != .closed
    }
    var offline = false
    for url in open.map(\.url) {
      do {
        if let pr = try await core.pullRequestInfo(sessionId: sessionID, prUrl: url).pullRequest,
          pr.url == url
        {
          if liveConditions[url] != pr.condition { liveConditions[url] = pr.condition }
          let checks = pr.checksSupported ? pr.checks : nil
          if liveChecks[url] != checks { liveChecks[url] = checks }
        }
      } catch { offline = offline || coreError(error).isHostOffline }
    }
    if !open.isEmpty { set(\.linkedHostOffline, offline) }
    return offline
  }
  /// Keeps the composer's linked PRs fresh until the calling task is cancelled.
  public func watchComposer(resumed: Bool = false) async {
    if resumed, !Task.isCancelled, pullRequests != .idle { await reloadPullRequests() }
    guard !Task.isCancelled else { return }
    watchers += 1
    restartPolling()
    let (stream, continuation) = AsyncStream<Never>.makeStream()
    await withTaskCancellationHandler(
      operation: { for await _ in stream {} }, onCancel: { continuation.finish() })
    watchers = max(0, watchers - 1)
    restartPolling()
  }
  private func restartPolling() {
    pollTask?.cancel()
    (pollTask, pollRests) = (nil, false)
    guard watchers > 0 else { return }
    let timer = pollTimer
    pollTask = Task { [weak self] in
      var offlineRetries: UInt32 = 0
      while let self {
        let delay: Duration? =
          offlineRetries > 0
          ? pullRequestHostOfflineRetryMs(attempt: offlineRetries - 1).map { .milliseconds($0) }
          : listPollInterval
        guard let delay else { break }
        await timer.wait(delay)
        guard !Task.isCancelled else { return }
        let offline = await readPullRequests()
        offlineRetries = offline ? offlineRetries + 1 : 0
      }
      if !Task.isCancelled { self?.pollRests = true }
    }
  }
  private var listPollInterval: Duration? {
    guard watchers > 0, offersPullRequests else { return nil }
    let statuses: [PullRequestStatus] = (pullRequests.value?.pullRequests ?? []).map {
      switch liveConditions[$0.url] {
      case .merged: .merged
      case .closed: .closed
      default: $0.status
      }
    }
    return pullRequestLinkedPollMs(statuses: statuses).map { .milliseconds($0) }
  }
}
struct PanelFeatureScope: Equatable {
  var server: ConnectedServer?
  var revision: UInt64 = 0
}
/// What the poll waits on; a test passes one it fires by hand.
nonisolated public protocol PullRequestPollTimer: Sendable { func wait(_ duration: Duration) async }
nonisolated struct SystemPullRequestPollTimer: PullRequestPollTimer {
  func wait(_ duration: Duration) async { await sleepUnlessCancelled(for: duration) }
}
extension ConnectionStore {
  /// The session metadata store for `sessionID`.
  public func makePanelStore(_ sessionID: String) -> SessionPanelStore? {
    guard let core else { return nil }
    let store = SessionPanelStore(sessionID: sessionID, core: core)
    store.featureScope = { [weak self] in
      guard let self, let server = connectedServer else { return nil }
      return PanelFeatureScope(server: server, revision: panelFeatureRevision)
    }
    return store
  }
}
