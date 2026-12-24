internal import CoreGraphics
public import Foundation
public import Observation
internal import os

/// Find-in-page state for one tab.
@Observable
public final class BrowserFindModel {
  /// Whether the find bar shows.
  public var isVisible = false
  /// The text searched for.
  public var query = ""
  /// Whether matching is case-sensitive.
  public var caseSensitive = false
  /// The latest result.
  public internal(set) var result: BrowserFindResult?
  /// Increments when the find field should take focus.
  public internal(set) var focusRequest = 0
  /// Increments when the field should select its whole query, so typing replaces it.
  public internal(set) var selectAllRequest = 0
  /// Whether the find field has the keyboard.
  public internal(set) var isFieldFocused = false
  /// Counts Find requests, so a slow selection read never overrides a later one.
  var seedGeneration = 0

  /// Longest selection that seeds the query; longer ones leave it unchanged.
  static let maxSeedLength = 1000

  /// The query a page selection seeds, or `nil`: one trimmed line of at most
  /// ``maxSeedLength`` characters, since find doesn't match across lines.
  static func seed(fromSelection selection: String) -> String? {
    let text = selection.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.contains(where: \.isNewline), text.count <= maxSeedLength
    else { return nil }
    return text
  }

  /// Creates hidden find state.
  public init() {}
}

/// One browser tab as the app's tab strip hosts it: profile, title, favicon, URL, loading,
/// audio and history state, its engine tab (created lazily), and Codable restore state.
/// Create models with `BrowserEnvironment.makeTab` or `restoreTab`.
@Observable
public final class BrowserTabModel: Identifiable {
  /// Stable identity, kept across restore.
  public let id: UUID
  /// The tab's profile.
  public let profileID: UUID
  /// The engine storage identity of the profile.
  public let browserProfile: BrowserProfile
  /// Engine selection and the live engine tab.
  public let controller: BrowserController
  /// Find-in-page state.
  public let find = BrowserFindModel()
  /// Annotate and Draw on the page.
  public let designTools = BrowserDesignTools()
  /// Whether the tab is pinned. The tab strip owns its meaning; it is saved with the tab.
  public var isPinned: Bool {
    didSet { bumpRevision() }
  }
  /// Whether the engine tab exists (the content view has appeared once).
  public private(set) var isActivated = false
  /// Whether `close()` was called.
  public private(set) var isClosed = false
  /// Whether the tab is muted.
  public internal(set) var isMuted: Bool
  /// The page icon.
  public internal(set) var favicon: BrowserFavicon?
  /// Increments whenever `snapshotForRestore()` would return something different.
  public internal(set) var restoreRevision = 0
  /// The latest failure of a tab command (print, bookmark, DevTools, restore). Page load
  /// errors are in `pageError`.
  public internal(set) var lastError: BrowserError?
  /// Increments when the omnibox should take focus (new tab, ⌘L).
  public internal(set) var omniboxFocusRequest = 0
  /// The extension whose toolbar popup a keyboard command asked to open.
  public internal(set) var extensionPopupRequest: BrowserExtensionPopupRequest?
  /// Why the page icon could not be loaded, if it could not.
  public internal(set) var faviconError: BrowserError?
  /// What an agent driving the page over DevTools is doing; `nil` while none holds it. Set with
  /// `setAgentControl(_:)`.
  public internal(set) var agentControl: BrowserAgentControl?
  /// Runs after the agent strip's Take Over, Hand Back or Stop changed `agentControl`.
  @ObservationIgnored public var agentControlAction:
    (@MainActor (BrowserAgentControlAction) -> Void)?

  @ObservationIgnored let environment: BrowserEnvironment
  /// Saved state shown until the engine tab has rebuilt it.
  @ObservationIgnored var pending: BrowserTabRestoreState?
  @ObservationIgnored var restore = RestoreProgress.idle
  @ObservationIgnored var lastRecordedURL: URL?
  @ObservationIgnored var nextVisitTyped = false
  @ObservationIgnored var lastZoomHost: String?
  @ObservationIgnored var lastFaviconURL: URL?
  @ObservationIgnored var lastReplacedPlaceholder: URL?
  @ObservationIgnored var signature = ""
  @ObservationIgnored var skipSnapshotOnReplace = false

  enum RestoreProgress {
    case idle
    case loadingStart(BrowserNavigationHistory)
    case rebuilding(BrowserNavigationHistory)
    case done
  }

  init(
    environment: BrowserEnvironment, id: UUID, profileID: UUID, url: URL?,
    restoring state: BrowserTabRestoreState?, engine: BrowserEngineKind? = nil
  ) {
    self.environment = environment
    self.id = id
    self.profileID = profileID
    browserProfile = Self.storageProfile(profileID, in: environment)
    isPinned = state?.isPinned ?? false
    isMuted = state?.isMuted ?? false
    pending = state
    favicon = state?.faviconPNG.map(BrowserFavicon.init(pngData:))
    controller = BrowserController(
      profile: browserProfile, preferences: environment.preferences, provider: environment.provider,
      initialURL: state == nil ? url : nil, presenter: environment.presenter,
      pinnedEngine: state?.engine ?? engine)
    installHooks()
    if state == nil, url == nil { omniboxFocusRequest = 1 }
  }

  /// Wraps a tab a page opened (popup, target=_blank, "Open Link in New Tab").
  init(environment: BrowserEnvironment, profileID: UUID, adopting tab: any BrowserTab) {
    self.environment = environment
    id = UUID()
    self.profileID = profileID
    browserProfile = tab.profile
    isPinned = false
    isMuted = false
    controller = BrowserController(
      adopting: tab, preferences: environment.preferences, provider: environment.provider,
      presenter: environment.presenter)
    isActivated = true
    restore = .done
    installHooks()
    observe(tab)
  }

  private static func storageProfile(_ id: UUID, in environment: BrowserEnvironment)
    -> BrowserProfile
  {
    environment.profiles.profile(id: id)?.browserProfile
      ?? BrowserUserProfile(id: id, name: "", color: .gray).browserProfile
  }

  func installHooks() {
    installDesignTools()
    controller.prepareTab = { [weak self] tab in self?.prepare(tab) }
    controller.willReplaceTab = { [weak self] tab in
      guard let self, !self.skipSnapshotOnReplace else { return }
      self.pending = self.snapshot(of: tab)
    }
  }

  // MARK: Display state

  /// The live engine tab.
  public var tab: (any BrowserTab)? { controller.tab }
  /// The tab's profile, nil when it was deleted.
  public var profile: BrowserUserProfile? { environment.profiles.profile(id: profileID) }
  /// The engine showing the tab, once activated.
  public var engineKind: BrowserEngineKind? { controller.activeEngine }

  /// The current page; restore placeholders are mapped to the page they stand for.
  public var url: URL? {
    guard let state = tab?.state else { return pending?.url ?? controller.requestedURL }
    if let url = state.url, BrowserRestorePlaceholder.isPlaceholder(url) {
      return BrowserRestorePlaceholder.entry(from: url)?.url ?? pending?.url
    }
    return state.url ?? pending?.url ?? controller.requestedURL
  }

  /// The page a conversation link can return to, including an initial navigation still on blank.
  public var urlForConversationLink: URL? {
    guard let tab else { return url }
    if let current = tab.state.url, current.absoluteString != "about:blank" { return url }
    return tab.state.isLoading ? pending?.url ?? controller.requestedURL : nil
  }

  /// The page title.
  public var title: String {
    guard let state = tab?.state else { return pending?.title ?? "" }
    if let url = state.url, BrowserRestorePlaceholder.isPlaceholder(url) {
      return BrowserRestorePlaceholder.entry(from: url)?.title ?? pending?.title ?? ""
    }
    return state.title
  }

  /// The title, or the host, or "New Tab".
  public var displayTitle: String {
    if !title.isEmpty { return title }
    if let host = url?.host(percentEncoded: false) { return host }
    if let url, url.absoluteString != "about:blank" { return url.absoluteString }
    return "New Tab"
  }

  /// Whether the page is loading (restoring counts).
  public var isLoading: Bool {
    if case .loadingStart = restore { return true }
    if case .rebuilding = restore { return true }
    return tab?.state.isLoading ?? false
  }
  /// Load progress in `0...1`.
  public var estimatedProgress: Double { tab?.state.estimatedProgress ?? 0 }
  /// Whether Back works.
  public var canGoBack: Bool {
    guard let state = tab?.state else { return (pending?.effectiveHistory.currentIndex ?? 0) > 0 }
    return state.canGoBack
  }
  /// Whether Forward works.
  public var canGoForward: Bool {
    guard let state = tab?.state else {
      let history = pending?.effectiveHistory ?? .empty
      return history.currentIndex < history.entries.count - 1
    }
    return state.canGoForward
  }
  /// Whether the page plays media with sound.
  public var isAudible: Bool { tab?.state.isAudible ?? false }
  /// Page zoom; 1 is 100%.
  public var zoomFactor: Double {
    tab?.state.zoomFactor ?? environment.zoom(for: profileID).factor(for: url)
  }
  /// The page's latest load error.
  public var pageError: BrowserError? { tab?.state.lastError }
  /// Whether the page is bookmarked in this profile.
  public var isBookmarked: Bool {
    guard let url else { return false }
    return environment.bookmarks(for: profileID).isBookmarked(url)
  }

  // MARK: Lifecycle

  /// Creates the engine tab on first call, restoring saved history; later calls switch to the
  /// preferred engine if it changed.
  public func activate() {
    guard !isClosed else { return }
    isActivated = true
    controller.activate()
  }

  /// Closes the engine tab, records the tab in `environment.recentlyClosed` and returns its
  /// restore state.
  @discardableResult
  public func close() -> BrowserTabRestoreState {
    let state = snapshotForRestore()
    guard !isClosed else { return state }
    isClosed = true
    controller.close()
    environment.didClose(self, state: state)
    return state
  }

  // MARK: Restore

  /// The tab's state for saving. Before activation it is the state the tab was restored from.
  public func snapshotForRestore() -> BrowserTabRestoreState {
    var state: BrowserTabRestoreState
    if let tab, case .done = restore {
      state = snapshot(of: tab)
    } else if var saved = pending {
      saved.isPinned = isPinned
      saved.isMuted = isMuted
      state = saved
    } else {
      let url = controller.requestedURL
      state = BrowserTabRestoreState(
        id: id, profileID: profileID, url: url,
        history: url.map {
          BrowserNavigationHistory(
            entries: [BrowserNavigationEntry(url: $0, title: "")], currentIndex: 0)
        } ?? .empty)
    }
    state.isPinned = isPinned
    state.isMuted = isMuted
    return state
  }

  /// Replaces the tab's content with `state` (its history, mute and pin). Loads at once when
  /// the tab is active, otherwise on activation.
  public func restore(from state: BrowserTabRestoreState) {
    pending = state
    isMuted = state.isMuted
    isPinned = state.isPinned
    favicon = state.faviconPNG.map(BrowserFavicon.init(pngData:))
    restore = .idle
    if tab != nil {
      skipSnapshotOnReplace = true
      controller.retry()
      skipSnapshotOnReplace = false
    }
    bumpRevision()
  }

  func snapshot(of tab: any BrowserTab) -> BrowserTabRestoreState {
    let history = tab.navigationHistory.normalizedForSaving()
    return BrowserTabRestoreState(
      id: id, profileID: profileID, url: url, title: title, faviconPNG: favicon?.pngData,
      history: history,
      webKitInteractionState: tab.engineKind == .system ? tab.engineRestoreData : nil,
      isPinned: isPinned, isMuted: isMuted, engine: controller.pinnedEngine)
  }

}

extension Logger {
  static let tabs = Logger(subsystem: "ai.omnigent.browser", category: "tabs")
}

/// What an agent driving a page over Chrome DevTools is doing to it.
nonisolated public enum BrowserAgentControl: Hashable, Sendable {
  /// The agent acted on the page in the last few seconds.
  case active
  /// The agent holds the page but has not acted recently.
  case idle
  /// The user took over; the agent's clicks, typing and navigation are refused until the user
  /// hands the page back.
  case user
}

/// The agent strip's buttons.
nonisolated public enum BrowserAgentControlAction: Hashable, Sendable {
  /// The user takes the page; the agent must wait.
  case takeOver
  /// The user gives the page back to the agent.
  case handBack
  /// The user takes the page and stops the agent's turn. The tab stays open.
  case stop
}

extension BrowserTabModel {
  /// Records what the agent is doing, and keeps the page rendering, running timers and taking
  /// input while an agent holds it, wherever its tab is (another tab, another session, a
  /// background or minimized window).
  /// - Parameter control: The agent's state; `nil` when no agent holds the page.
  public func setAgentControl(_ control: BrowserAgentControl?) {
    agentControl = control
    tab?.agentInput.holdForAgent(control != nil)
  }

  /// Runs one of the agent strip's buttons.
  /// - Parameter action: The button.
  public func performAgentControl(_ action: BrowserAgentControlAction) {
    switch action {
    case .takeOver, .stop: setAgentControl(.user)
    case .handBack: setAgentControl(.idle)
    }
    agentControlAction?(action)
  }

  // MARK: Commands

  /// Loads `url`.
  public func load(_ url: URL, typed: Bool = false) {
    guard !isClosed else { return }
    nextVisitTyped = typed
    pending = nil
    if tab != nil { restore = .done }
    controller.load(url)
    bumpRevision()
  }

  /// Loads what the omnibox holds: a URL, or a search with the chosen engine.
  /// - Throws: `.invalidURL` for empty text.
  public func submitOmnibox(_ text: String) throws(BrowserError) {
    guard
      let input = BrowserOmnibox.interpret(text, searchEngine: environment.settings.searchEngine)
    else {
      throw .invalidURL(text)
    }
    load(input.url, typed: true)
  }

  /// Asks the content view to focus the omnibox.
  public func focusOmnibox() { omniboxFocusRequest += 1 }

  /// Whether the tab is still on a new tab's empty page. There is nothing to type into, so the
  /// address field takes the keyboard when the tab shows; on any other page the page does.
  public var showsEmptyPage: Bool {
    guard let url else { return true }
    return !BrowserRestorePlaceholder.isRestorable(url)
  }

  /// Goes back.
  public func goBack() { tab?.goBack() }
  /// Goes forward.
  public func goForward() { tab?.goForward() }
  /// Reloads.
  public func reload() { tab?.reload(ignoringCache: false) }
  /// Reloads, revalidating every resource.
  public func reloadIgnoringCache() { tab?.reload(ignoringCache: true) }
  /// Stops loading.
  public func stopLoading() { tab?.stopLoading() }

  /// Mutes or unmutes the tab.
  public func toggleMute() {
    isMuted.toggle()
    tab?.setAudioMuted(isMuted)
    bumpRevision()
  }

  /// One zoom step in.
  public func zoomIn() { setZoom(BrowserZoomStore.step(from: zoomFactor, upward: true)) }
  /// One zoom step out.
  public func zoomOut() { setZoom(BrowserZoomStore.step(from: zoomFactor, upward: false)) }
  /// Back to 100%.
  public func resetZoom() { setZoom(1) }

  /// Sets the zoom and remembers it for the site.
  public func setZoom(_ factor: Double) {
    tab?.setZoomFactor(factor)
    environment.zoom(for: profileID).setFactor(factor, for: url)
  }

  /// Shows the find bar and focuses it.
  public func showFindBar() {
    find.isVisible = true
    find.focusRequest += 1
  }

  /// The page's selection for seeding find: the focused text field's selected range, else the
  /// document selection; never a password field's.
  static let findSeedScript = """
    (() => {
      const active = document.activeElement;
      const types = ["text", "search", "url", "tel", "email"];
      const isControl = active instanceof HTMLTextAreaElement || active instanceof HTMLInputElement;
      const isField = active instanceof HTMLTextAreaElement
        || (active instanceof HTMLInputElement && types.includes(active.type));
      if (isField && active.selectionEnd > active.selectionStart) {
        return active.value.slice(active.selectionStart, active.selectionEnd);
      }
      return isControl ? "" : String(window.getSelection()?.toString() ?? "");
    })()
    """

  /// Find (Command-F) from a menu or key: shows the bar at once, then fills it from the page's
  /// selected line once the page answers (``showFindBarSeedingSelection()``).
  public func findSeedingSelection() {
    let inField = find.isVisible && find.isFieldFocused
    showFindBar()
    // The shown bar searches the seeded query itself.
    if !inField { Task { await seedFindQuery(searches: false) } }
  }

  /// Find (Command-F): shows the bar with the page's selected line as its query, searched and
  /// selected so typing replaces it. Pressed in the field, it keeps what was typed; a query typed
  /// while the selection is read wins, and a later Find replaces an earlier one's read.
  public func showFindBarSeedingSelection() async {
    if find.isVisible, find.isFieldFocused {
      showFindBar()
      return
    }
    await seedFindQuery(searches: !find.isVisible)
  }

  /// Reads the page's selection into the query and shows the bar; `searches` runs the search for
  /// a bar that won't run it itself.
  private func seedFindQuery(searches: Bool) async {
    find.seedGeneration += 1
    let generation = find.seedGeneration
    let typed = find.query
    var seed: String?
    if let tab {
      do {
        if case .string(let text) = try await tab.evaluateJavaScript(Self.findSeedScript) {
          seed = BrowserFindModel.seed(fromSelection: text)
        }
      } catch {
        lastError = error
      }
    }
    guard generation == find.seedGeneration else { return }
    let seeded = seed.flatMap { find.query == typed ? $0 : nil }
    if let seeded {
      find.query = seeded
      find.selectAllRequest += 1
    }
    showFindBar()
    // A shown bar searches its changed query itself; a newly shown one starts here.
    if seeded != nil, searches { await findNext(forward: true) }
  }

  /// Highlights the next (or previous) match of `find.query`.
  public func findNext(forward: Bool = true) async {
    guard let tab, !find.query.isEmpty else {
      find.result = nil
      tab?.stopFinding()
      return
    }
    do {
      find.result = try await tab.find(
        find.query, forward: forward, caseSensitive: find.caseSensitive)
    } catch {
      lastError = error
    }
  }

  /// Makes the page's selected text the text to find, for Find Next and Find Previous (Edit >
  /// Use Selection for Find). A page with nothing selected keeps the text it had.
  public func useSelectionForFind() async {
    guard let tab else { return }
    do {
      let selection = try await tab.evaluateJavaScript("window.getSelection().toString()")
      if case .string(let text) = selection, !text.isEmpty { find.query = text }
    } catch {
      lastError = error
    }
  }

  /// Hides the find bar and clears highlights.
  public func hideFindBar() {
    find.isVisible = false
    find.result = nil
    tab?.stopFinding()
  }

  /// Opens the engine's web inspector.
  public func showDevTools() {
    guard let tab else { return }
    do {
      try tab.showDevTools()
    } catch {
      lastError = error
    }
  }

  /// Shows the print panel.
  public func printPage() {
    guard let tab else { return }
    Task {
      do throws(BrowserError) {
        try await tab.printPage()
      } catch {
        lastError = error
      }
    }
  }

  /// Opens the page source in a new tab.
  public func viewSource() {
    guard let tab else { return }
    Task {
      do throws(BrowserError) {
        let source = try await tab.viewSourceURL()
        environment.openTab(url: source, profileID: profileID, opener: self)
      } catch {
        lastError = error
      }
    }
  }

  /// Bookmarks the page in the bookmarks bar, or removes its bookmarks.
  public func toggleBookmark() {
    guard let url else { return }
    do {
      try environment.bookmarks(for: profileID).toggle(url: url, title: title)
    } catch {
      lastError = error
    }
  }

  /// Clears `lastError`.
  public func dismissError() { lastError = nil }

  // MARK: Design tools

  /// Whether the toolbar offers Annotate and Draw: the app takes their requests, and a page
  /// (not a new tab's empty one) is showing.
  public var offersDesignTools: Bool {
    environment.designRequestSender != nil && tab != nil && !showsEmptyPage
  }

  /// Whether the page's scripts can't see the element picker (it runs in an isolated world).
  public var designToolsAreIsolated: Bool { tab?.evaluatesInIsolatedWorld ?? false }

  func installDesignTools() {
    designTools.pageURL = { [weak self] in self?.url }
    designTools.page = BrowserDesignPageAccess(
      hitTest: { [weak self] point async throws(BrowserError) -> BrowserDesignHit? in
        guard let tab = self?.tab else { throw .tabNotReady }
        guard let script = BrowserDesignPicker.script(at: point) else { return nil }
        return try BrowserDesignPicker.hit(from: try await tab.evaluateIsolatedJavaScript(script))
      },
      snapshot: { [weak self] () async throws(BrowserError) -> CGImage in
        guard let tab = self?.tab else { throw .tabNotReady }
        return try BrowserDesignCapture.image(fromPNG: try await tab.takeSnapshotPNG())
      },
      viewport: { [weak self] () async throws(BrowserError) -> BrowserDesignViewport in
        guard let tab = self?.tab else { throw .tabNotReady }
        return try BrowserDesignViewport.viewport(
          from: try await tab.evaluateIsolatedJavaScript(BrowserDesignViewport.script))
      })
    designTools.send = { [weak self] request throws(BrowserError) in
      guard let self, let sender = self.environment.designRequestSender else {
        throw .designToolFailed("This window can't send design requests to a session.")
      }
      try sender(request, self)
    }
  }

  // MARK: Engine tab

  func prepare(_ tab: any BrowserTab) {
    if isMuted { tab.setAudioMuted(true) }
    // Views start hidden, so a replaced page keeps rendering for the agent only if held again.
    if agentControl != nil { tab.agentInput.holdForAgent(true) }
    lastRecordedURL = nil
    lastZoomHost = nil
    observe(tab)
    guard let state = pending else {
      restore = .done
      if let url = controller.requestedURL { tab.load(url) }
      return
    }
    if tab.engineKind == .system, let data = state.webKitInteractionState,
      tab.restoreEngineState(data)
    {
      restore = .done
      return
    }
    let history = state.effectiveHistory
    if history.entries.count <= 1 {
      restore = .done
      if let entry = history.current { tab.load(entry.url) }
      return
    }
    restore = .loadingStart(history)
    tab.load(BrowserRestorePlaceholder.startURL)
    let tabID = ObjectIdentifier(tab)
    Task { [weak self] in
      if await Self.restoreWaitRanOut() { self?.restoreTimedOut(tabID) }
    }
  }

  /// Whether a restore's wait ran its course; a cancelled wait times nothing out.
  static func restoreWaitRanOut(
    sleep: () async throws -> Void = { try await Task.sleep(for: .seconds(15)) }
  ) async -> Bool {
    do {
      try await sleep()
      return true
    } catch {
      return false
    }
  }

  func restoreTimedOut(_ tabID: ObjectIdentifier) {
    guard let tab, ObjectIdentifier(tab) == tabID else { return }
    switch restore {
    case .loadingStart(let history), .rebuilding(let history):
      restore = .done
      lastError = .navigationFailed(
        url: history.current?.url, code: 0,
        message: "Restoring the tab's history timed out; only the current page was loaded.")
      if let url = history.current?.url { tab.load(url) }
    case .idle, .done:
      break
    }
  }

  func observe(_ tab: any BrowserTab) {
    let tabID = ObjectIdentifier(tab)
    withObservationTracking {
      let state = tab.state
      _ = state.url
      _ = state.title
      _ = state.isLoading
      _ = state.faviconURL
      _ = state.canGoBack
      _ = state.canGoForward
      _ = state.isMuted
      _ = state.isClosed
    } onChange: { [weak self] in
      Task { @MainActor in
        guard let self, !self.isClosed, let current = self.tab, ObjectIdentifier(current) == tabID
        else {
          return
        }
        self.stateChanged(current)
        self.observe(current)
      }
    }
  }

  func stateChanged(_ tab: any BrowserTab) {
    let state = tab.state
    advanceRestore(tab)
    if state.isClosed {
      // window.close() from the page.
      environment.pageClosed(self)
      return
    }
    guard case .done = restore, let url = state.url else {
      bumpRevisionIfChanged()
      return
    }
    if BrowserRestorePlaceholder.isPlaceholder(url) {
      replacePlaceholder(url, in: tab)
      return
    }
    pending = nil
    recordHistory(url: url, title: state.title)
    applySiteZoom(url, tab: tab)
    loadFavicon(state.faviconURL, pageURL: url)
    bumpRevisionIfChanged()
  }

  func advanceRestore(_ tab: any BrowserTab) {
    switch restore {
    case .loadingStart(let history):
      guard tab.state.url == BrowserRestorePlaceholder.startURL, !tab.state.isLoading else {
        return
      }
      restore = .rebuilding(history)
      Task { [weak self] in
        do throws(BrowserError) {
          let script = try BrowserRestorePlaceholder.rebuildScript(for: history)
          _ = try await tab.evaluateJavaScript(script)
        } catch {
          self?.restoreFailed(error, history: history, tab: tab)
        }
      }
    case .rebuilding:
      guard let url = tab.state.url, !BrowserRestorePlaceholder.isPlaceholder(url),
        url.absoluteString != "about:blank"
      else {
        return
      }
      restore = .done
    case .idle, .done:
      break
    }
  }

  func restoreFailed(
    _ error: BrowserError, history: BrowserNavigationHistory, tab: any BrowserTab
  ) {
    Logger.tabs.error("History restore failed: \(error.localizedDescription, privacy: .public)")
    lastError = error
    restore = .done
    if let url = history.current?.url { tab.load(url) }
  }

  /// The user went back or forward onto an entry that has not loaded since restore.
  func replacePlaceholder(_ url: URL, in tab: any BrowserTab) {
    guard !tab.state.isLoading, url != lastReplacedPlaceholder,
      BrowserRestorePlaceholder.entry(from: url) != nil
    else {
      return
    }
    lastReplacedPlaceholder = url
    Task { [weak self] in
      do throws(BrowserError) {
        _ = try await tab.evaluateJavaScript(BrowserRestorePlaceholder.replaceScript)
      } catch {
        self?.lastError = error
        if let target = BrowserRestorePlaceholder.entry(from: url)?.url { tab.load(target) }
      }
    }
  }

  func recordHistory(url: URL, title: String) {
    let history = environment.history(for: profileID)
    if url != lastRecordedURL {
      lastRecordedURL = url
      history.recordVisit(url: url, title: title, typed: nextVisitTyped)
      nextVisitTyped = false
    } else {
      history.updateTitle(title, for: url)
    }
  }

  func applySiteZoom(_ url: URL, tab: any BrowserTab) {
    let host = url.host(percentEncoded: false)?.lowercased()
    guard host != lastZoomHost else { return }
    lastZoomHost = host
    let factor = environment.zoom(for: profileID).factor(for: url)
    if abs(factor - tab.state.zoomFactor) > 0.001 { tab.setZoomFactor(factor) }
  }

  func loadFavicon(_ iconURL: URL?, pageURL: URL) {
    guard iconURL != lastFaviconURL else { return }
    lastFaviconURL = iconURL
    guard let iconURL else { return }
    Task { [weak self] in
      guard let self else { return }
      do throws(BrowserError) {
        let icon = try await self.environment.faviconLoader.favicon(at: iconURL)
        guard self.lastFaviconURL == iconURL else { return }
        self.favicon = icon
        self.bumpRevision()
      } catch {
        // A missing icon is normal; the tab keeps the generic one and says why here.
        self.faviconError = error
      }
    }
  }

  func bumpRevisionIfChanged() {
    guard let state = tab?.state else { return }
    let current =
      "\(state.url?.absoluteString ?? "")|\(state.title)|\(state.canGoBack)|\(state.canGoForward)|\(isMuted)"
    guard current != signature else { return }
    signature = current
    restoreRevision += 1
  }

  func bumpRevision() {
    restoreRevision += 1
  }
}

/// A request to open an extension's toolbar popup; `serial` tells repeated requests apart.
nonisolated public struct BrowserExtensionPopupRequest: Equatable, Sendable {
  /// The extension.
  public let extensionID: String
  /// Increases with every request.
  public let serial: Int
}

/// One extension's keyboard command, for the menu bar.
nonisolated public struct BrowserExtensionCommandEntry: Identifiable, Sendable {
  /// The extension.
  public let item: BrowserExtension
  /// The command.
  public let command: BrowserExtensionCommand

  /// Unique across extensions.
  public var id: String { "\(item.id)/\(command.name)" }
}

/// Chrome extensions in this tab's toolbar and keyboard commands.
extension BrowserTabModel {
  /// The extensions with a toolbar popup that the running engine loaded, when this tab runs
  /// in that engine.
  public var toolbarExtensions: [BrowserExtension] {
    guard engineKind == .chromium, let store = environment.extensions,
      let engine = environment.provider.runningExtensionEngine
    else { return [] }
    let loaded = Set(engine.loadedExtensionFolders.map(\.path))
    return store.extensions.filter {
      $0.loads && $0.popupURL != nil && loaded.contains($0.folder.path)
    }
  }

  /// The loaded extensions' commands that have a shortcut, for the Browser menu.
  public var extensionCommands: [BrowserExtensionCommandEntry] {
    guard engineKind == .chromium, let store = environment.extensions,
      let engine = environment.provider.runningExtensionEngine
    else { return [] }
    let loaded = Set(engine.loadedExtensionFolders.map(\.path))
    return store.extensions.filter { $0.loads && loaded.contains($0.folder.path) }
      .flatMap { item in
        (item.manifest?.commands ?? []).filter { $0.shortcut != nil }
          .map { BrowserExtensionCommandEntry(item: item, command: $0) }
      }
  }

  /// Opens `extensionID`'s toolbar popup, as its `_execute_action` shortcut does.
  public func requestExtensionPopup(_ extensionID: String) {
    extensionPopupRequest = BrowserExtensionPopupRequest(
      extensionID: extensionID, serial: (extensionPopupRequest?.serial ?? 0) + 1)
  }

  /// Runs an extension's keyboard command in this tab's profile; a failure shows on the tab.
  public func runExtensionCommand(_ command: BrowserExtensionCommand, of item: BrowserExtension) {
    if command.opensPopup {
      requestExtensionPopup(item.id)
      return
    }
    guard let tab, let engine = environment.provider.runningExtensionEngine else {
      lastError = .extensionFailed("\(item.name) is not loaded in this tab's browser.")
      return
    }
    Task {
      do throws(BrowserError) {
        try await engine.runExtensionCommand(command.name, extensionID: item.id, in: tab)
      } catch {
        lastError = .extensionFailed(
          "\(item.name) could not run “\(command.name)”: \(error.localizedDescription)")
      }
    }
  }

  /// Opens an extension's options page in a new Chromium tab of this tab's profile.
  public func openExtensionOptions(_ item: BrowserExtension) {
    guard let url = item.optionsURL else { return }
    environment.openTab(url: url, profileID: profileID, opener: self, engine: .chromium)
  }
}
