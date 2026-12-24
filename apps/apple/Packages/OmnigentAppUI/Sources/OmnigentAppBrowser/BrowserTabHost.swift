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

/// The app's browser tabs over `OmnigentBrowser`: one `BrowserTabModel` per tab, app-wide.
@MainActor
public final class BrowserTabHost: BrowserTabHosting {
  /// The browser's profiles, history and prompts.
  public let environment: BrowserEnvironment
  private let agent: AgentBrowserController?
  let logger: Logger
  private let keyboardShortcuts: Bool
  private(set) var models: [UUID: BrowserTabModel] = [:]
  private(set) var windows: [UUID: SessionTabGroups] = [:]
  var designOutboxes: [UUID: DesignRequestOutbox] = [:]
  var encodeState: (BrowserTabRestoreState) throws -> Data = { try JSONEncoder().encode($0) }
  var devToolsTargets: [UUID: String] = [:]

  /// Creates the host.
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

  /// Creates a new browser page and returns its identifier and initial restore state.
  public func makePage(url: URL?) -> (id: UUID, state: Data?) {
    makePage(url: url, engine: nil)
  }

  func makePage(url: URL?, engine: BrowserEngineKind?) -> (id: UUID, state: Data?) {
    let model = environment.makeTab(url: url, engine: engine)
    models[model.id] = model
    return (model.id, encode(model))
  }

  /// Returns the native view for browser tab `id`, restoring saved state when needed.
  public func content(
    for id: UUID, restoring state: Data?, navigation: BrowserTabNavigation?,
    in context: NativeViewContext = .init(), onChange: @escaping @MainActor () -> Void
  ) -> NativeView {
    let model: BrowserTabModel
    if let existing = models[id] {
      model = existing
    } else {
      do { model = try restore(id, from: state) } catch {
        logger.error(
          "A browser tab could not be restored: \(String(describing: error), privacy: .public)")
        return browserErrorView(
          "Page Not Restored", "The saved page could not be read: \(String(describing: error))",
          in: context)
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

  /// Returns whether browser tab `id` can step back or forward by `offset`.
  public func canStep(_ id: UUID, by offset: Int) -> Bool {
    models[id].map { offset < 0 ? $0.canGoBack : $0.canGoForward } ?? false
  }

  /// Steps browser tab `id` backward or forward by `offset`.
  public func step(_ id: UUID, by offset: Int) {
    guard let model = models[id] else { return }
    if offset < 0 { model.goBack() } else { model.goForward() }
  }

  /// Returns the current toolbar and tab-strip status for browser tab `id`.
  public func status(of id: UUID) -> BrowserTabStatus? {
    guard let model = models[id] else { return nil }
    // The profile dot only tells profiles apart, so it shows once there is more than one.
    let profileColor =
      environment.profiles.profiles.count > 1 ? model.profile?.color.platformColor : nil
    return BrowserTabStatus(
      title: model.displayTitle, url: model.url, isLoading: model.isLoading,
      isAudible: model.isAudible || model.isMuted,
      hasError: model.pageError.map { !$0.isCancellation } ?? false,
      favicon: model.favicon?.pngData, profileColor: profileColor,
      agentControl: model.agentControl.map(Self.badge))
  }

  /// Returns a reusable URL for conversation links when tab `id` is eligible.
  public func reusableLinkURL(of id: UUID) -> URL? {
    guard let model = models[id], model.profileID == environment.profiles.defaultProfileID,
      !model.isClosed, model.agentControl == nil, model.pageError?.isCancellation != false
    else { return nil }
    if case .engineUnavailable = model.controller.content { return nil }
    return model.urlForConversationLink
  }

  /// Encodes a restore snapshot for browser tab `id`.
  public func snapshot(of id: UUID) throws -> Data? {
    try models[id].map { try JSONEncoder().encode($0.snapshotForRestore()) }
  }

  /// Closes browser tab `id` and returns its encoded restore state.
  public func close(_ id: UUID) throws -> Data? {
    devToolsTargets[id] = nil
    return try models.removeValue(forKey: id).map { try JSONEncoder().encode(closeOwned($0)) }
  }

  /// The live page of a browser tab, for menu commands routed to it.
  public func page(_ id: UUID) -> BrowserTabModel? { models[id] }

  /// Returns the mirror view for an active agent-controlled browser tab, if any.
  public func agentContent(for sessionID: String, in context: NativeViewContext = .init())
    -> NativeView?
  {
    agent?.activeTab(conversationID: sessionID).map { AgentBrowserMirror(tab: $0, in: context) }
  }

  /// Registers `tabs` as the open tab groups for `window`.
  public func attach(window: UUID, tabs: SessionTabGroups) { windows[window] = tabs }

  /// Returns whether browser page `id` is open in another window.
  public func isPageShown(_ id: UUID, outside window: UUID) -> Bool {
    windows.contains { other, tabs in
      other != window
        && tabs.groups.values.contains {
          $0.tabs.contains { $0.content == .browser(browserID: id) }
        }
    }
  }

  /// Unregisters `window` and its design outbox from this host.
  public func detach(window: UUID) {
    windows[window] = nil
    designOutboxes[window] = nil
  }

  /// Associates `outbox` with `window` for browser design requests.
  public func attachDesignRequests(window: UUID, outbox: DesignRequestOutbox) {
    designOutboxes[window] = outbox
  }

  /// A window closed for good: its browser pages close with it.
  public func windowClosed(_ window: UUID) {
    designOutboxes[window] = nil
    guard let tabs = windows.removeValue(forKey: window) else { return }
    for id in tabs.groups.values.flatMap(\.tabs).compactMap(\.browserPageID) {
      if let model = models.removeValue(forKey: id) { closeOwned(model) }
    }
  }

  // MARK: Internals

  @discardableResult
  private func closeOwned(_ model: BrowserTabModel) -> BrowserTabRestoreState {
    let state = model.close()
    // The page was pushed by `close()` just now; the tab store's entry replaces it.
    if environment.recentlyClosed.states.last?.id == state.id {
      _ = environment.recentlyClosed.popLast()
    }
    return state
  }

  func restore(_ id: UUID, from state: Data?) throws -> BrowserTabModel {
    let model: BrowserTabModel
    if let state {
      var decoded = try JSONDecoder().decode(BrowserTabRestoreState.self, from: state)
      decoded.id = id
      model = environment.restoreTab(decoded)
    } else {
      // A tab saved before its page had any state: start it fresh at the new-tab page.
      model = environment.makeTab()
    }
    models[id] = model
    return model
  }

  func encode(_ model: BrowserTabModel) -> Data? {
    do { return try encodeState(model.snapshotForRestore()) } catch {
      // The tab still opens; it saves once the page reports a state that encodes.
      logger.error(
        "A new browser tab's state did not encode: \(String(describing: error), privacy: .public)")
      return nil
    }
  }

  func pageID(of model: BrowserTabModel) -> UUID? { models.first { $0.value === model }?.key }

  func location(of pageID: UUID) -> (
    windowID: UUID, window: SessionTabGroups, sessionID: String, tab: AppTab
  )? {
    for (windowID, tabs) in windows {
      for (sessionID, group) in tabs.groups {
        if let tab = group.tabs.first(where: { $0.content == .browser(browserID: pageID) }) {
          return (windowID, tabs, sessionID, tab)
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
    if let pageID = models.first(where: { $0.value.id == modelID })?.key,
      let location = location(of: pageID)
    {
      location.window.select(location.tab.id)
    }
  }

  private func pageClosed(_ model: BrowserTabModel) {
    guard let pageID = pageID(of: model), let location = location(of: pageID) else {
      model.close()
      return
    }
    location.window.close(location.tab.id)
  }
}

func browserErrorView(
  _ title: String, _ message: String, in context: NativeViewContext
) -> NativeView {
  NativeStack(
    spacing: 8, insets: .init(16),
    views: [
      context.formHeading(title),
      contentCaption(message, symbol: "exclamationmark.triangle", in: context, selectable: true),
    ])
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
  private let focusHost = BrowserPageFocusHost()

  init(
    _ controller: BrowserTabController, in context: NativeViewContext,
    onChange: @escaping @MainActor () -> Void
  ) {
    page = BrowserPageControl(controller: controller).makeView(in: context)
    super.init(frame: .zero)
    addSubview(page)
    focusHost.attach(to: self)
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

  func update(in context: NativeViewContext) {
    let controller = page.control
    page.apply(page.configuration, in: context)
    let model = controller.model
    focusHost.update(model: model, in: context)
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
  @MainActor private final class BrowserPageFocusHost {
    private let focus = PageFocusView()
    private let target = NativeObservation()

    func attach(to parent: NativeView) { parent.addSubview(focus) }

    func update(model: BrowserTabModel, in context: NativeViewContext) {
      target.bind {
        BrowserPageFocus.keyboardView(of: model)
      } update: { [weak focus] keyboard in
        focus?.update(
          target: keyboard, isShown: !context.isTabContentHidden, isActive: context.isActiveTabPane)
      }
    }
  }

  enum BrowserPageFocus {
    static func keyboardView(of model: BrowserTabModel) -> NSView? {
      model.showsEmptyPage ? nil : model.tab?.keyboardView
    }
  }
#else
  @MainActor private struct BrowserPageFocusHost {
    func attach(to parent: NativeView) {}
    func update(model: BrowserTabModel, in context: NativeViewContext) {}
  }
#endif

// MARK: - Design Requests

extension BrowserTabHost {
  func queueDesignRequest(_ request: BrowserDesignRequest, from model: BrowserTabModel)
    throws(BrowserError)
  {
    guard let pageID = pageID(of: model), let place = location(of: pageID),
      let outbox = designOutboxes[place.windowID]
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
}

enum DesignRequestMessage {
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

extension BrowserTabHost {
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
  public func devToolsTabs(sessionID: String) async -> [BrowserDevToolsTab] {
    var listed: [BrowserDevToolsTab] = []
    for tab in sessionBrowserTabs(sessionID) {
      guard let id = tab.browserPageID, let model = livePage(id, state: tab.browserState),
        let target = await devToolsTarget(of: id, model: model, waiting: false)
      else { continue }
      listed.append(record(tabID: tab.id, targetID: target, model: model))
    }
    return listed
  }

  /// Opens a background tab in `sessionID`'s tab set, in the user's default profile, for the agent.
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
  public func closeDevToolsTab(sessionID: String, targetID: String) throws(BrowserError) {
    let id = try page(target: targetID, sessionID: sessionID)
    guard let place = location(of: id) else { throw .tabClosed }
    place.window.close(place.tab.id)
    keepHeldSessionsOpen()
  }

  /// Records what the agent does on a page.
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

  func keepHeldSessionsOpen() {
    for groups in windows.values {
      let held = Set(
        groups.groups.compactMap { sessionID, tabs in
          tabs.tabs.contains { $0.browserPageID.flatMap { models[$0]?.agentControl } != nil }
            ? sessionID : nil
        })
      if groups.agentHeldSessions != held { groups.agentHeldSessions = held }
    }
  }

  // MARK: Internals

  private func sessionBrowserTabs(_ sessionID: String) -> [AppTab] {
    windows.values.compactMap { $0.groups[sessionID] }.flatMap(\.tabs).filter {
      $0.browserPageID != nil
    }
  }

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
      guard ContinuousClock.now < deadline,
        (try? await Task.sleep(for: Self.targetPoll)) != nil
      else { return nil }
    }
  }

  private func page(target: String, sessionID: String) throws(BrowserError) -> UUID {
    let inSession = Set(sessionBrowserTabs(sessionID).compactMap(\.browserPageID))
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

extension AppTab {
  fileprivate var browserPageID: UUID? {
    if case .browser(let id) = content { id } else { nil }
  }
}
