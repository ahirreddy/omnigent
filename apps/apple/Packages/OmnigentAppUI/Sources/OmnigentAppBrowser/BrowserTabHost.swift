public import Foundation
public import OSLog
public import OmnigentAppUI
public import OmnigentBrowser
public import OmnigentPlatform
public import OmnigentStores
import OmnigentUIComponents

#if os(macOS)
  public import AppKit
  import OmnigentTerminalUI
#else
  public import UIKit
#endif

/// The app's browser tabs over `OmnigentBrowser`: one `BrowserTabModel` per tab, app-wide. Pages
/// build when their tab is first shown, restoring from the tab's saved `BrowserTabRestoreState`.
///
/// Pages a page opens (popups, "Open Link in New Tab") become tabs beside the opener, in the
/// opener's session; without an opener, in the first window's shown session.
@MainActor
public final class BrowserTabHost: BrowserTabHosting {
  /// The browser's profiles, history and prompts.
  public let environment: BrowserEnvironment
  private let agent: AgentBrowserController?
  let logger: Logger
  private let keyboardShortcuts: Bool
  private(set) var models: [UUID: BrowserTabModel] = [:]
  private(set) var windows: [UUID: SessionTabGroups] = [:]
  /// Each window's design request outbox.
  var designOutboxes: [UUID: DesignRequestOutbox] = [:]
  /// Encodes a new page's state.
  var encodeState: (BrowserTabRestoreState) throws -> Data = { try JSONEncoder().encode($0) }
  /// Each page's Chrome DevTools target id, once an agent's directory asked for it.
  var devToolsTargets: [UUID: String] = [:]

  /// Creates the host.
  /// - Parameters:
  ///   - environment: The browser's profiles, history and prompts.
  ///   - agent: The agent browser, for read-only agent tabs; `nil` where the app runs no agent
  ///     browser (the App Store edition, iOS).
  ///   - logger: The app log.
  ///   - keyboardShortcuts: Pages install their own shortcuts (iPad keyboards); off where a menu
  ///     bar's Browser menu (`BrowserTabCommands`) owns them.
  public init(
    environment: BrowserEnvironment, agent: AgentBrowserController?, logger: Logger,
    keyboardShortcuts: Bool = false
  ) {
    self.environment = environment
    self.agent = agent
    self.logger = logger
    self.keyboardShortcuts = keyboardShortcuts
    environment.onOpenTab = { [weak self] model, context in self?.adopt(model, context) }
    environment.onSwitchToTab = { [weak self] id in self?.switchTo(modelID: id) }
    environment.onCloseTab = { [weak self] model in self?.pageClosed(model) }
    environment.designRequestSender = { [weak self] request, model throws(BrowserError) in
      guard let self else { throw .designToolFailed("The browser is closing.") }
      try self.queueDesignRequest(request, from: model)
    }
  }

  /// See ``BrowserTabHosting``.
  public func makePage(url: URL?) -> (id: UUID, state: Data?) {
    makePage(url: url, engine: nil)
  }

  /// A new page in `engine` whatever the preference, or the preferred engine when `nil`.
  func makePage(url: URL?, engine: BrowserEngineKind?) -> (id: UUID, state: Data?) {
    let model = environment.makeTab(url: url, engine: engine)
    models[model.id] = model
    return (model.id, encode(model))
  }

  /// See ``BrowserTabHosting``.
  public func content(
    for id: UUID, restoring state: Data?, navigation: BrowserTabNavigation?,
    in context: NativeViewContext = .init(), onChange: @escaping @MainActor () -> Void
  ) -> NativeView {
    let model: BrowserTabModel
    if let existing = models[id] {
      model = existing
    } else {
      do {
        model = try restore(id, from: state)
      } catch {
        logger.error(
          "A browser tab could not be restored: \(String(describing: error), privacy: .public)")
        return NativeStack(
          spacing: 8, insets: .init(16),
          views: [
            context.formHeading("Page Not Restored"),
            contentCaption(
              "The saved page could not be read: \(String(describing: error))",
              symbol: "exclamationmark.triangle", in: context, selectable: true),
          ])
      }
    }
    let controller = BrowserTabController(
      model: model, environment: environment, keyboardShortcuts: keyboardShortcuts,
      showSessions: navigation?.showSessions, tabsButton: navigation?.tabsButton(context))
    return BrowserHostPage(controller, in: context, onChange: onChange)
  }

  /// Updates pane visibility and command routing while keeping the browser's page alive.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? BrowserHostPage)?.update(in: context)
    (view as? AgentBrowserMirror)?.update(in: context)
  }

  /// See ``BrowserTabHosting``.
  public func canStep(_ id: UUID, by offset: Int) -> Bool {
    guard let model = models[id] else { return false }
    return offset < 0 ? model.canGoBack : model.canGoForward
  }

  /// See ``BrowserTabHosting``.
  public func step(_ id: UUID, by offset: Int) {
    guard let model = models[id] else { return }
    if offset < 0 { model.goBack() } else { model.goForward() }
  }

  /// See ``BrowserTabHosting``.
  public func status(of id: UUID) -> BrowserTabStatus? {
    guard let model = models[id] else { return nil }
    let error = model.pageError.map { !$0.isCancellation } ?? false
    // The profile dot only tells profiles apart, so it shows once there is more than one.
    let profileColor =
      environment.profiles.profiles.count > 1 ? model.profile?.color.platformColor : nil
    return BrowserTabStatus(
      title: model.displayTitle, url: model.url, isLoading: model.isLoading,
      isAudible: model.isAudible || model.isMuted, hasError: error,
      favicon: model.favicon?.pngData, profileColor: profileColor,
      agentControl: model.agentControl.map(Self.badge))
  }

  /// See ``BrowserTabHosting``.
  public func reusableLinkURL(of id: UUID) -> URL? {
    guard let model = models[id], model.profileID == environment.profiles.defaultProfileID,
      !model.isClosed, model.agentControl == nil, model.pageError?.isCancellation != false
    else { return nil }
    if case .engineUnavailable = model.controller.content { return nil }
    return model.urlForConversationLink
  }

  /// See ``BrowserTabHosting``.
  public func snapshot(of id: UUID) throws -> Data? {
    guard let model = models[id] else { return nil }
    return try JSONEncoder().encode(model.snapshotForRestore())
  }

  /// See ``BrowserTabHosting``.
  public func close(_ id: UUID) throws -> Data? {
    devToolsTargets[id] = nil
    guard let model = models.removeValue(forKey: id) else { return nil }
    return try JSONEncoder().encode(closeOwned(model))
  }

  /// The live page of a browser tab, for menu commands routed to it.
  /// - Parameter id: The page.
  /// - Returns: The page, or `nil` before it is built.
  public func page(_ id: UUID) -> BrowserTabModel? {
    models[id]
  }

  /// See ``BrowserTabHosting``.
  public func agentContent(for sessionID: String, in context: NativeViewContext = .init())
    -> NativeView?
  {
    guard let agent, let tab = agent.activeTab(conversationID: sessionID) else { return nil }
    return AgentBrowserMirror(tab: tab, in: context)
  }

  /// See ``BrowserTabHosting``.
  public func attach(window: UUID, tabs: SessionTabGroups) {
    windows[window] = tabs
  }

  /// See ``BrowserTabHosting``.
  public func isPageShown(_ id: UUID, outside window: UUID) -> Bool {
    windows.contains { other, tabs in
      other != window
        && tabs.groups.values.contains { group in
          group.tabs.contains { $0.content == .browser(browserID: id) }
        }
    }
  }

  /// See ``BrowserTabHosting``.
  public func detach(window: UUID) {
    windows[window] = nil
    designOutboxes[window] = nil
  }

  /// See ``BrowserTabHosting``.
  public func attachDesignRequests(window: UUID, outbox: DesignRequestOutbox) {
    designOutboxes[window] = outbox
  }

  /// A window closed for good: its browser pages close with it.
  /// - Parameter window: The window.
  public func windowClosed(_ window: UUID) {
    designOutboxes[window] = nil
    guard let tabs = windows.removeValue(forKey: window) else { return }
    for tab in tabs.groups.values.flatMap(\.tabs) {
      guard case .browser(let id) = tab.content, let model = models.removeValue(forKey: id) else {
        continue
      }
      closeOwned(model)
    }
  }

  // MARK: Internals

  /// Closes a page that belongs to a window's tab. The window's ``TabStore`` keeps the closed
  /// tab (with this state) for Reopen Closed Tab, so the browser's own recently-closed list
  /// drops it: one stack, and a reopened page never comes back twice.
  @discardableResult
  private func closeOwned(_ model: BrowserTabModel) -> BrowserTabRestoreState {
    let state = model.close()
    let closed = environment.recentlyClosed
    if closed.states.last?.id == state.id {
      // The page was pushed by `close()` just now; the tab store's entry replaces it.
      _ = closed.popLast()
    }
    return state
  }

  func restore(_ id: UUID, from state: Data?) throws -> BrowserTabModel {
    guard let state else {
      // A tab saved before its page had any state: start it fresh at the new-tab page.
      let model = environment.makeTab()
      models[id] = model
      return model
    }
    var decoded = try JSONDecoder().decode(BrowserTabRestoreState.self, from: state)
    decoded.id = id
    let model = environment.restoreTab(decoded)
    models[id] = model
    return model
  }

  func encode(_ model: BrowserTabModel) -> Data? {
    do {
      return try encodeState(model.snapshotForRestore())
    } catch {
      // The tab still opens; it saves once the page reports a state that encodes.
      logger.error(
        "A new browser tab's state did not encode: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  func pageID(of model: BrowserTabModel) -> UUID? {
    models.first { $0.value === model }?.key
  }

  /// The window and session group holding `pageID`, and its tab.
  private func location(of pageID: UUID) -> (window: SessionTabGroups, tab: AppTab)? {
    for tabs in windows.values {
      for group in tabs.groups.values {
        if let tab = group.tabs.first(where: { $0.content == .browser(browserID: pageID) }) {
          return (tabs, tab)
        }
      }
    }
    return nil
  }

  private func adopt(_ model: BrowserTabModel, _ context: BrowserTabOpenContext) {
    let opener = context.opener.flatMap(pageID(of:)).flatMap(location(of:))
    guard let tabs = opener?.window ?? windows.values.first(where: { $0.current != nil }) else {
      logger.error("A page opened a tab, but no session can show it; it was closed.")
      model.close()
      return
    }
    models[model.id] = model
    // The opener's session is shown, so the new tab joins it.
    if let opener { tabs.select(opener.tab.id) }
    tabs.open(
      .browser(browserID: model.id), select: context.disposition != .backgroundTab,
      browserState: encode(model), browserLinkSessionID: opener?.tab.browserLinkSessionID)
  }

  private func switchTo(modelID: UUID) {
    guard let pageID = models.first(where: { $0.value.id == modelID })?.key,
      let location = location(of: pageID)
    else { return }
    location.window.select(location.tab.id)
  }

  private func pageClosed(_ model: BrowserTabModel) {
    guard let pageID = pageID(of: model), let location = location(of: pageID) else {
      model.close()
      return
    }
    location.window.close(location.tab.id)
  }
}

extension NativeViewContext {
  /// Resolved when the menu is used so a hidden or closed tab cannot receive a command.
  public var activeBrowserTab: BrowserTabController? { self[ActiveBrowser.self]?() }

  fileprivate enum ActiveBrowser: NativeContextKey {
    static let defaultValue: (@MainActor () -> BrowserTabController?)? = nil
  }
}

private struct BrowserPageControl: NativeControlConfiguration {
  typealias Control = BrowserTabController
  typealias Coordinator = Void
  let controller: BrowserTabController

  func makeControl(context: Context) -> BrowserTabController {
    refresh(controller, context: context)
    return controller
  }

  func refresh(_ control: BrowserTabController, context: Context) {
    let values = context.environment
    control.commandsActive = values.isActiveTabPane && !values.isTabContentHidden
  }
}

private final class BrowserHostPage: NativeLayoutView {
  private let page: BoundControl<BrowserPageControl>
  private let revision = NativeObservation()
  private let title = NativeObservation()
  #if os(macOS)
    private let focus = PageFocusView()
    private let target = NativeObservation()
  #endif

  init(
    _ controller: BrowserTabController, in context: NativeViewContext,
    onChange: @escaping @MainActor () -> Void
  ) {
    page = BrowserPageControl(controller: controller).makeView(in: context)
    super.init(frame: .zero)
    addSubview(page)
    #if os(macOS)
      addSubview(focus)
    #endif
    let model = controller.model
    var last = model.restoreRevision
    revision.bind {
      model.restoreRevision
    } update: { next in
      if next != last {
        last = next
        onChange()
      }
    }
    update(in: context)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func update(in context: NativeViewContext) {
    let controller = page.control
    page.apply(page.configuration, in: context)
    let model = controller.model
    #if os(macOS)
      target.bind {
        BrowserPageFocus.keyboardView(of: model)
      } update: { [weak self] keyboard in
        self?.focus.update(
          target: keyboard, isShown: !context.isTabContentHidden, isActive: context.isActiveTabPane)
      }
    #endif
    title.cancel()
    guard controller.commandsActive else { return }
    var output = context
    output[NativeViewContext.ActiveBrowser.self] = { [weak self, weak controller] in
      guard let controller, self?.contentIsAttached == true, controller.commandsActive,
        !controller.model.isClosed
      else { return nil }
      return controller
    }
    output.workspaceCommands?(output)
    title.bind {
      model.displayTitle
    } update: { name in
      context.sessionTitle?(name, "")
    }
  }
}

#if os(macOS)
  enum BrowserPageFocus {
    static func keyboardView(of model: BrowserTabModel) -> NSView? {
      model.showsEmptyPage ? nil : model.tab?.keyboardView
    }
  }
#endif

// MARK: - Design Requests

/// Annotate and Draw: a page's request goes to its window's outbox, for the session whose tabs
/// hold the page, worded as the web's messages; the page hears how it went.
extension BrowserTabHost {
  /// Queues `request` from `model`'s page for the session the page's tab belongs to.
  /// - Throws: `BrowserError.designToolFailed` when the page is in no session's tabs.
  func queueDesignRequest(_ request: BrowserDesignRequest, from model: BrowserTabModel)
    throws(BrowserError)
  {
    guard let pageID = pageID(of: model), let place = session(holding: pageID),
      let outbox = designOutboxes[place.window]
    else {
      throw .designToolFailed(
        "This page isn't in a session's tabs, so there's no agent to send it to.")
    }
    let tools = model.designTools
    let message = DesignOutboxRequest.Message(
      tool: request.tool == .annotate ? .annotate : .draw, label: request.label,
      text: DesignRequestMessage.text(request), files: DesignRequestMessage.files(request))
    outbox.queue(message, to: place.sessionID) { [weak tools] outcome in
      switch outcome {
      case .sent: tools?.show(DesignRequestOutbox.Copy.sent, isError: false)
      case .failed(let message): tools?.show(message, isError: true)
      }
    }
  }

  /// The window and session whose tabs hold `pageID`.
  func session(holding pageID: UUID) -> (window: UUID, sessionID: String)? {
    for (window, tabs) in windows {
      for (sessionID, group) in tabs.groups
      where group.tabs.contains(where: { $0.content == .browser(browserID: pageID) }) {
        return (window, sessionID)
      }
    }
    return nil
  }
}

/// A design tool request as the session receives it: the web's words and the screenshot.
enum DesignRequestMessage {
  /// The message, as the web's `buildDesignModePrompt` or `buildDrawPrompt` words it.
  static func text(_ request: BrowserDesignRequest) -> String {
    switch request.content {
    case .element(let element, let words):
      DesignToolPrompt.annotate(
        element: DesignPromptElement(
          tag: element.tag, id: element.id, classes: element.classes, text: element.text,
          testID: element.testID, ariaLabel: element.ariaLabel, role: element.role),
        request: words, screenshotAttached: request.screenshotPNG != nil)
    case .drawing(let note, _):
      DesignToolPrompt.draw(note: note, url: request.pageURL)
    }
  }

  /// The screenshot, named as the web names it.
  static func files(_ request: BrowserDesignRequest) -> [DesignOutboxRequest.File] {
    guard let png = request.screenshotPNG else { return [] }
    let name = request.tool == .annotate ? "design-element.png" : "design-drawing.png"
    return [DesignOutboxRequest.File(name: name, mediaType: "image/png", data: png)]
  }
}

// MARK: - DevTools

/// A page an agent may drive over Chrome DevTools, as the runner's proxy lists it.
nonisolated public struct BrowserDevToolsTab: Encodable, Equatable, Sendable {
  /// The app tab's id.
  public let tabID: String
  /// The page's DevTools target id.
  public let targetID: String
  /// The committed URL.
  public let url: String
  /// The title.
  public let title: String
  /// `user` while the user holds the page, else `agent`.
  public let owner: String

  enum CodingKeys: String, CodingKey {
    case tabID = "tab_id"
    case targetID = "target_id"
    case url, title, owner
  }
}

/// The session's browser pages for an agent's DevTools proxy: listing them with their target
/// ids, opening background tabs in the session's tab set, closing them, and the agent's state
/// for each page's badge and strip. Pages live in `models` whatever window or session shows,
/// and a held page keeps rendering while hidden.
extension BrowserTabHost {
  /// How long a new page may take to report its DevTools target.
  private static let targetWait = Duration.seconds(5)
  private static let targetPoll = Duration.milliseconds(100)

  static func badge(_ control: BrowserAgentControl) -> TabAgentControl {
    switch control {
    case .active: .active
    case .idle: .idle
    case .user: .user
    }
  }

  /// Lists `sessionID`'s browser tabs in every window, building pages it has not shown yet.
  /// A page that has not reported its target yet joins a later listing.
  /// - Parameter sessionID: The session.
  /// - Returns: The tabs.
  public func devToolsTabs(sessionID: String) async -> [BrowserDevToolsTab] {
    var listed: [BrowserDevToolsTab] = []
    for tab in sessionBrowserTabs(sessionID) {
      guard case .browser(let id) = tab.content, let model = livePage(id, state: tab.browserState),
        let target = await devToolsTarget(of: id, model: model, waiting: false)
      else { continue }
      listed.append(record(tabID: tab.id, targetID: target, model: model))
    }
    return listed
  }

  /// Opens a background tab in `sessionID`'s tab set, in the user's default profile, for the
  /// agent. It never takes the window's selection, and it stays on Chromium (the engine with
  /// DevTools) whatever the user's engine preference.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - url: The first page; `nil` opens a blank page.
  ///   - stopTurn: Stops the session's turn, for the agent strip's Stop.
  /// - Returns: The new tab.
  /// - Throws: When no window can hold the tab or the page does not start.
  public func openDevToolsTab(
    sessionID: String, url: URL?, stopTurn: @escaping @MainActor () -> Void
  ) async throws(BrowserError) -> BrowserDevToolsTab {
    if url?.scheme?.lowercased() == "chrome-extension",
      environment.extensions?.agentsMayUseExtensions != true
    {
      throw .notAllowed("Agents may not open browser extension pages.")
    }
    guard
      let tabs = windows.values.first(where: { $0.groups[sessionID] != nil })
        ?? windows.values.first
    else { throw .notAllowed("No window is open to hold the agent's tab.") }
    let page = makePage(url: url, engine: .chromium)
    guard let model = models[page.id] else { throw .tabClosed }
    model.activate()
    let appTab = tabs.group(sessionID).open(
      .browser(browserID: page.id), select: false, browserState: page.state)
    guard let target = await devToolsTarget(of: page.id, model: model, waiting: true) else {
      // A page the agent cannot reach is no use to it; it never shows as a stray tab.
      tabs.close(appTab.id)
      throw .devToolsFailed(
        method: "Target.getTargetInfo",
        message: "The new tab did not start in time, or the browser engine has no DevTools.")
    }
    holdForAgent(model, control: .active, stopTurn: stopTurn)
    keepHeldSessionsOpen()
    return record(tabID: appTab.id, targetID: target, model: model)
  }

  /// Closes `sessionID`'s tab whose page is `targetID`.
  /// - Throws: `tabClosed` when the session has no such page.
  public func closeDevToolsTab(sessionID: String, targetID: String) throws(BrowserError) {
    let id = try page(target: targetID, sessionID: sessionID)
    for tabs in windows.values {
      for group in tabs.groups.values {
        if let tab = group.tabs.first(where: { $0.content == .browser(browserID: id) }) {
          tabs.close(tab.id)
          keepHeldSessionsOpen()
          return
        }
      }
    }
    throw .tabClosed
  }

  /// Records what the agent does on a page: `active`, `idle`, or `released` when its
  /// connection ended. The user's own control is never overridden by the agent's reports.
  /// - Parameters:
  ///   - sessionID: The session.
  ///   - targetID: The page's DevTools target.
  ///   - state: `active`, `idle` or `released`.
  ///   - stopTurn: Stops the session's turn, for the agent strip's Stop.
  /// - Throws: `tabClosed` for an unknown page, `notAllowed` for an unknown state.
  public func setDevToolsAgentState(
    sessionID: String, targetID: String, state: String,
    stopTurn: @escaping @MainActor () -> Void
  ) throws(BrowserError) {
    let id = try page(target: targetID, sessionID: sessionID)
    guard let model = models[id] else { throw .tabClosed }
    switch state {
    case "active", "idle":
      guard model.agentControl != .user else { return }
      holdForAgent(model, control: state == "active" ? .active : .idle, stopTurn: stopTurn)
    case "released":
      model.setAgentControl(nil)
    default:
      throw .notAllowed("Unknown agent state \(state).")
    }
    keepHeldSessionsOpen()
  }

  /// Returns user control to the agent after a handoff completed in the page.
  public func finishHandoff(on id: UUID) {
    if let model = models[id], model.agentControl == .user {
      model.performAgentControl(.handBack)
    }
  }

  /// Keeps each window's sessions open while an agent holds one of their browser tabs.
  func keepHeldSessionsOpen() {
    for groups in windows.values {
      let held = Set(
        groups.groups.compactMap { sessionID, tabs -> String? in
          let holds = tabs.tabs.contains { tab in
            guard case .browser(let id) = tab.content else { return false }
            return models[id]?.agentControl != nil
          }
          return holds ? sessionID : nil
        })
      if groups.agentHeldSessions != held { groups.agentHeldSessions = held }
    }
  }

  // MARK: Internals

  private func sessionBrowserTabs(_ sessionID: String) -> [AppTab] {
    windows.values.compactMap { $0.groups[sessionID] }.flatMap(\.tabs).filter {
      if case .browser = $0.content { true } else { false }
    }
  }

  /// The page, built from its saved state when the session never showed it.
  private func livePage(_ id: UUID, state: Data?) -> BrowserTabModel? {
    if let model = models[id] {
      if !model.isActivated { model.activate() }
      return model
    }
    do {
      let model = try restore(id, from: state)
      model.activate()
      return model
    } catch {
      logger.error(
        "An agent's browser tab could not be restored: \(String(describing: error), privacy: .public)"
      )
      return nil
    }
  }

  private func devToolsTarget(of id: UUID, model: BrowserTabModel, waiting: Bool) async -> String? {
    if let known = devToolsTargets[id] { return known }
    let deadline = ContinuousClock.now + (waiting ? Self.targetWait : .zero)
    while true {
      if let tab = model.tab {
        do {
          guard let target = try await tab.agentInput.devToolsTargetID() else { return nil }
          devToolsTargets[id] = target
          return target
        } catch {
          // A page that is still starting has no DevTools session yet.
          guard ContinuousClock.now < deadline else {
            logger.info(
              "A browser page has no DevTools target yet: \(String(describing: error), privacy: .public)"
            )
            return nil
          }
        }
      }
      guard ContinuousClock.now < deadline else { return nil }
      do {
        try await Task.sleep(for: Self.targetPoll)
      } catch {
        return nil
      }
    }
  }

  private func page(target: String, sessionID: String) throws(BrowserError) -> UUID {
    let inSession = Set(
      sessionBrowserTabs(sessionID).compactMap { tab -> UUID? in
        if case .browser(let id) = tab.content { id } else { nil }
      })
    guard
      let id = devToolsTargets.first(where: { $0.value == target && inSession.contains($0.key) })?
        .key
    else { throw .tabClosed }
    return id
  }

  private func holdForAgent(
    _ model: BrowserTabModel, control: BrowserAgentControl,
    stopTurn: @escaping @MainActor () -> Void
  ) {
    model.setAgentControl(control)
    model.agentControlAction = { action in
      if action == .stop { stopTurn() }
    }
  }

  private func record(tabID: String, targetID: String, model: BrowserTabModel)
    -> BrowserDevToolsTab
  {
    BrowserDevToolsTab(
      tabID: tabID, targetID: targetID, url: model.url?.absoluteString ?? "",
      title: model.displayTitle, owner: model.agentControl == .user ? "user" : "agent")
  }
}
