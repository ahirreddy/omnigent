public import CoreGraphics
internal import Foundation
internal import os

#if os(macOS)
  internal import AppKit
#endif

/// Runs agent browser actions. Stores call this when the core delivers a
/// `browser.action_request` event this client claimed, then post the result with the claim
/// token. See OmnigentWebLayer/DESIGN.md, "Agent browser actions".
public protocol AgentBrowserActing: AnyObject {
  /// Runs one action and returns the result to post. Never throws: failures are
  /// `{ok: false, error}` results.
  func perform(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult
  /// Closes the conversation's agent pages and discards their profile's tabs.
  func close(conversationID: String)
}

/// The agent browser: one agent tab per conversation, in an ephemeral or isolated profile,
/// driven with the engine's agent input path (renderer-direct on Chromium).
///
/// - Agent pages are never in an app window. On macOS each sits in a private off-screen panel
///   that ignores the mouse and never becomes key, so WebKit keeps rendering and no input from
///   the agent can reach app chrome. Chromium additionally tags agent input in the web host.
/// - The controller is each agent tab's delegate and answers every prompt itself without UI:
///   alerts are accepted, other dialogs dismissed, permissions, file choosers, downloads,
///   authentication, certificate errors and colors denied. Each is reported in the next
///   result's `data.dialogs`.
/// - The URL policy is set on the tab before its first load (engines enforce its rules for
///   redirects and page-initiated navigations) and checked before every `navigate`.
/// - Popups the agent page opens become extra pages in the same profile; the newest open page
///   receives the following actions.
public final class AgentBrowserController: AgentBrowserActing {
  /// Where agent tabs come from.
  public let provider: any BrowserEngineProvider
  /// The engine for agent tabs.
  public let engineKind: BrowserEngineKind
  /// Where agents may navigate.
  public let urlPolicy: any BrowserURLPolicy
  /// The longest a navigation or `wait_for_load` waits.
  public let actionTimeout: Duration
  /// The size of agent pages, in points.
  public let viewport: CGSize

  let profileForConversation: (String) -> BrowserProfile
  var sessions: [String: AgentSession] = [:]
  private var tails: [String: Task<AgentBrowserActionResult, Never>] = [:]
  let logger = Logger(subsystem: "ai.omnigent.browser", category: "agent")

  /// Creates a controller. Nothing starts until the first action.
  /// - Parameters:
  ///   - provider: Resolves `engine`.
  ///   - engine: The engine for agent tabs.
  ///   - urlPolicy: Where agents may navigate. The default allows http and https to public
  ///     hosts only.
  ///   - profile: The profile for a conversation's pages. The default is a fresh in-memory
  ///     profile per conversation.
  ///   - actionTimeout: The longest a load may take.
  ///   - viewport: The page size.
  public init(
    provider: any BrowserEngineProvider, engine: BrowserEngineKind,
    urlPolicy: any BrowserURLPolicy = BrowserURLRules(),
    profile: @escaping (String) -> BrowserProfile = { .ephemeral("agent:\($0)") },
    actionTimeout: Duration = .seconds(20), viewport: CGSize = CGSize(width: 1280, height: 800)
  ) {
    self.provider = provider
    engineKind = engine
    self.urlPolicy = urlPolicy
    profileForConversation = profile
    self.actionTimeout = actionTimeout
    self.viewport = viewport
  }

  /// The tab that receives the conversation's next action, if one exists.
  public func activeTab(conversationID: String) -> (any BrowserTab)? {
    sessions[conversationID]?.activePage?.tab
  }

  /// See `AgentBrowserActing.perform(_:)`. Actions for one conversation run one at a time, in
  /// arrival order.
  public func perform(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult {
    let id = request.conversationID
    let previous = tails[id]
    let task = Task { [weak self] () -> AgentBrowserActionResult in
      if let previous {
        // Only ordering matters; the previous result was returned to its own caller.
        _ = await previous.value
      }
      guard let self else { return .failure("The agent browser was closed.") }
      return await self.execute(request)
    }
    tails[id] = task
    let result = await task.value
    if tails[id] == task {
      tails[id] = nil
    }
    return result
  }

  private func execute(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult {
    var session: AgentSession?
    do throws(BrowserError) {
      let action = try AgentAction(action: request.action, args: request.args)
      let current = try self.session(for: request.conversationID)
      session = current
      guard let page = current.activePage else { throw .tabClosed }
      let result = try await run(action, on: page.tab)
      return result.merging(current.takeEvents())
    } catch {
      logger.error(
        "Agent action \(request.action, privacy: .public) (\(request.actionID, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)"
      )
      return AgentBrowserActionResult(
        ok: false, error: error.localizedDescription, data: session?.takeEvents() ?? [:])
    }
  }

  /// See `AgentBrowserActing.close(conversationID:)`.
  public func close(conversationID: String) {
    sessions.removeValue(forKey: conversationID)?.close()
  }

  /// Closes every agent page.
  public func closeAll() {
    for session in sessions.values {
      session.close()
    }
    sessions.removeAll()
  }

  // MARK: Pages

  private func session(for conversationID: String) throws(BrowserError) -> AgentSession {
    let profile = sessions[conversationID]?.profile ?? profileForConversation(conversationID)
    // Agents never browse with a person's cookies.
    guard !BrowserUserProfile.isUserProfile(profile) else {
      throw .notAllowed("Agent pages cannot use the user's browser profile \(profile.identifier).")
    }
    let session = sessions[conversationID] ?? AgentSession(profile: profile)
    sessions[conversationID] = session
    session.pruneClosedPages()
    if session.activePage == nil {
      let engine = try provider.engine(for: engineKind)
      let tab = try engine.makeTab(profile: session.profile, initialURL: nil)
      session.pages.append(adopt(tab))
    }
    return session
  }

  /// Configures an agent tab before anything loads in it and hosts it off screen.
  func adopt(_ tab: any BrowserTab) -> AgentPage {
    tab.delegate = self
    tab.popupPolicy = .requireUserGesture
    tab.urlPolicy = urlPolicy
    return AgentPage(tab: tab, viewport: viewport)
  }

  func session(containing tab: any BrowserTab) -> AgentSession? {
    sessions.values.first { session in session.pages.contains { $0.tab === tab } }
  }
}

/// The pages of one conversation.
final class AgentSession {
  let profile: BrowserProfile
  var pages: [AgentPage] = []
  /// Prompts, popups and downloads the controller handled since the last result.
  var events: [AgentJSONValue] = []

  init(profile: BrowserProfile) {
    self.profile = profile
  }

  /// The newest page that is still open.
  var activePage: AgentPage? {
    pages.last { !$0.tab.state.isClosed }
  }

  func pruneClosedPages() {
    for page in pages where page.tab.state.isClosed {
      page.close()
    }
    pages.removeAll { $0.tab.state.isClosed }
  }

  func takeEvents() -> [String: AgentJSONValue] {
    defer { events.removeAll() }
    return events.isEmpty ? [:] : ["dialogs": .array(events)]
  }

  func close() {
    for page in pages {
      page.close()
    }
    pages.removeAll()
  }
}

/// One agent tab and, when its engine needs a window to render (WebKit on macOS), the
/// off-screen panel that hosts its view. Chromium agent pages render in the web host with no
/// window at all.
final class AgentPage {
  let id = UUID().uuidString
  let tab: any BrowserTab
  #if os(macOS)
    private let panel: NSPanel?
  #endif

  init(tab: any BrowserTab, viewport: CGSize) {
    self.tab = tab
    tab.agentInput.prepareForAgent(viewport: viewport)
    #if os(macOS)
      guard tab.agentInput.needsHostWindow else {
        panel = nil
        return
      }
      // An NSPanel, borderless and non-activating: it never becomes key or main, ignores the
      // mouse, and sits far off every screen. Window lists that skip panels skip it too.
      let panel = NSPanel(
        contentRect: NSRect(origin: CGPoint(x: -40_000, y: -40_000), size: viewport),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.ignoresMouseEvents = true
      panel.hidesOnDeactivate = false
      panel.isExcludedFromWindowsMenu = true
      panel.collectionBehavior = [.transient, .ignoresCycle]
      let view = tab.platformView
      view.frame = NSRect(origin: .zero, size: viewport)
      view.autoresizingMask = [.width, .height]
      panel.contentView = view
      panel.orderBack(nil)
      self.panel = panel
    #endif
  }

  func close() {
    tab.close()
    #if os(macOS)
      panel?.contentView = nil
      panel?.close()
    #endif
  }
}

extension AgentBrowserController {
  func runAdvanced(_ action: AdvancedBrowserAction, on tab: any BrowserTab)
    async throws(BrowserError) -> AgentBrowserActionResult
  {
    switch action {
    case .history(let command):
      return try await history(command, tab)
    case .tabs(let command):
      return try await manageTabs(command, tab)
    case .click(let target, let button, let count):
      let point = try await locate(target, tab).center
      try await tab.agentInput.click(at: point, button: button, count: count)
    case .hover(let target):
      try await tab.agentInput.hover(at: locate(target, tab).center)
    case .drag(let from, let to):
      let points = try await evaluateJSON(
        AgentBrowserScripts.dragPoints(from: from, to: to), DragPoints.self, tab)
      let html = try await tab.agentInput.drag(from: points.start, to: points.end) {
        try await self.evaluateJSON(
          AgentBrowserScripts.dropPoint(to), DropPoint.self, tab
        ).center
      }
      return .success(["html_drag": .bool(html)])
    case .press(let key, let modifiers, let target):
      if case .character(let letter) = key, ["v", "x", "c"].contains(String(letter).lowercased()),
        !modifiers.isDisjoint(with: [.command, .control])
      {
        throw .notAllowed("Agent keys cannot use the system clipboard.")
      }
      return try await run(.press(key, modifiers, target), on: tab)
    case .select(let target, let values):
      let data = try await evaluateJSON(
        AgentBrowserScripts.select(target, values: values), [String: AgentJSONValue].self, tab)
      return .success(data)
    case .check(let target, let checked):
      return try await check(target, checked: checked, tab)
    case .scroll(let target, let direction, let amount):
      return try await scroll(target, direction: direction, amount: amount, tab)
    }
    try await settleAfterInput(tab)
    return .success()
  }

  private func history(_ command: AdvancedBrowserAction.History, _ tab: any BrowserTab)
    async throws(BrowserError) -> AgentBrowserActionResult
  {
    guard let previous = tab.state.url else { throw .agentActionFailed("This tab has no page.") }
    switch command {
    case .back:
      guard tab.state.canGoBack else { throw .agentActionFailed("No previous page.") }
      tab.goBack()
    case .forward:
      guard tab.state.canGoForward else { throw .agentActionFailed("No next page.") }
      tab.goForward()
    case .reload: tab.reload()
    }
    // A history navigation begins on the engine's next turn.
    try await settleAfterInput(tab)
    let document = try await waitForLoad(tab, expecting: nil, timeout: actionTimeout)
    let address = URL(string: document.href) ?? previous
    if case .deny(let reason) = urlPolicy.evaluate(address) {
      throw .navigationBlocked(url: address, reason: reason)
    }
    return .success([
      "url": .string(document.href), "final_url": .string(document.href),
      "title": .string(document.title),
    ])
  }

  private func manageTabs(_ command: AdvancedBrowserAction.Tabs, _ tab: any BrowserTab)
    async throws(BrowserError) -> AgentBrowserActionResult
  {
    guard let session = session(containing: tab), let current = session.activePage else {
      throw .tabClosed
    }
    switch command {
    case .list:
      return .success([
        "current_tab_id": .string(current.id),
        "tabs": .array(
          session.pages.map { page in
            .object([
              "tab_id": .string(page.id), "current": .bool(page === current),
              "url": .string(page.tab.state.url?.absoluteString ?? "about:blank"),
              "title": .string(page.tab.state.title),
            ])
          }),
      ])
    case .new(let url):
      let engine = try provider.engine(for: engineKind)
      let page = adopt(try engine.makeTab(profile: session.profile, initialURL: nil))
      session.pages.append(page)
      do {
        guard let url else { return .success(["tab_id": .string(page.id)]) }
        return try await navigate(url, page.tab).merging(["tab_id": .string(page.id)])
      } catch {
        session.pages.removeAll { $0 === page }
        page.close()
        throw error
      }
    case .select(let id):
      let page = try session.page(id)
      session.pages.removeAll { $0 === page }
      session.pages.append(page)
      return .success(["tab_id": .string(id)])
    case .close(let id):
      let page = try session.page(id ?? current.id)
      session.pages.removeAll { $0 === page }
      page.close()
      return .success([
        "closed_tab_id": .string(page.id),
        "current_tab_id": session.activePage.map { .string($0.id) } ?? .null,
      ])
    }
  }

  private func check(_ target: AgentElementTarget, checked: Bool, _ tab: any BrowserTab)
    async throws(BrowserError) -> AgentBrowserActionResult
  {
    let script = try AgentBrowserScripts.checkState(target)
    var state = try await evaluateJSON(script, CheckState.self, tab)
    guard state.checked != checked else { return .success(["checked": .bool(checked)]) }
    if state.radio && !checked {
      throw .agentActionFailed("Select another radio button to uncheck this one.")
    }
    try await tab.agentInput.click(at: locate(target, tab).center, clickCount: 1)
    try await settleAfterInput(tab)
    state = try await evaluateJSON(script, CheckState.self, tab)
    guard state.checked == checked else {
      throw .agentActionFailed("The control did not change to the requested state.")
    }
    return .success(["checked": .bool(checked)])
  }

  private func scroll(
    _ target: AgentElementTarget?, direction: AdvancedBrowserAction.Direction, amount: Int?,
    _ tab: any BrowserTab
  ) async throws(BrowserError) -> AgentBrowserActionResult {
    if let target { _ = try await locate(target, tab) }
    let script = try AgentBrowserScripts.scrollState(target, direction: direction)
    let initial = try await evaluateJSON(script, ScrollState.self, tab)
    let magnitude = Double(amount ?? max(1, Int(initial.extent * 0.8)))
    let signed = direction == .upwards || direction == .left ? -magnitude : magnitude
    let vertical = direction == .upwards || direction == .down
    try await tab.agentInput.scroll(
      at: CGPoint(x: initial.centerX, y: initial.centerY), deltaX: vertical ? 0 : signed,
      deltaY: vertical ? signed : 0)
    try await settleAfterInput(tab)
    let state = try await evaluateJSON(script, ScrollState.self, tab)
    return .success([
      "scroll_x": .number(state.left), "scroll_y": .number(state.top),
      "container": .string(state.container), "at_end": .bool(state.atEnd),
    ])
  }
}

extension AgentSession {
  fileprivate func page(_ id: String) throws(BrowserError) -> AgentPage {
    guard let page = pages.first(where: { $0.id == id && !$0.tab.state.isClosed }) else {
      throw .agentActionFailed("No open session tab with id \(id).")
    }
    return page
  }
}

private struct DragPoints: Decodable {
  let startX, startY, endX, endY: Double
  var start: CGPoint { CGPoint(x: startX, y: startY) }
  var end: CGPoint { CGPoint(x: endX, y: endY) }
}
private struct CheckState: Decodable {
  let checked, radio: Bool
}
private struct ScrollState: Decodable {
  let centerX, centerY, left, top, extent: Double
  let container: String
  let atEnd: Bool
}

private struct DropPoint: Decodable {
  let centerX, centerY: Double
  var center: CGPoint { CGPoint(x: centerX, y: centerY) }
}

/// The controller answers everything an agent page asks for, without UI, and reports it.
extension AgentBrowserController: BrowserTabDelegate {
  /// Answers the prompt at once (see `autoAnswer(_:)`) and records it.
  public func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) {
    var event = Self.autoAnswer(prompt)
    event["kind"] = .string(prompt.kindName)
    record(event, from: tab)
  }

  /// Records that the engine withdrew a prompt.
  public func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) {
    record(["kind": .string(prompt.kindName), "response": .string("withdrawn")], from: tab)
  }

  /// Keeps the popup as the conversation's newest, active page.
  public func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) {
    guard let session = session(containing: tab) else {
      logger.error("A popup opened from a tab this controller does not own; closing it.")
      popup.tab.close()
      return
    }
    session.pages.append(adopt(popup.tab))
    record(
      ["kind": .string("popup"), "url": .string(popup.targetURL?.absoluteString ?? "")], from: tab)
  }

  /// Records a popup the policy stopped.
  public func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) {
    record(
      [
        "kind": .string("popup_blocked"), "url": .string(popup.url?.absoluteString ?? ""),
        "reason": .string(popup.reason),
      ], from: tab)
  }

  /// Cancels the download and records it.
  public func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) {
    // Download prompts are cancelled, so this only runs if an engine starts one regardless.
    var event: [String: AgentJSONValue] = [
      "kind": .string("download"), "url": .string(download.url?.absoluteString ?? ""),
    ]
    do throws(BrowserError) {
      try download.cancel()
      event["response"] = .string("cancelled")
    } catch {
      logger.error(
        "Cancelling an agent download failed: \(error.localizedDescription, privacy: .public)")
      event["response"] = .string("cancel failed: \(error.localizedDescription)")
    }
    record(event, from: tab)
  }

  private func record(_ event: [String: AgentJSONValue], from tab: any BrowserTab) {
    guard let session = session(containing: tab) else {
      logger.error("A prompt arrived from a tab this controller does not own.")
      return
    }
    session.events.append(.object(event))
  }

  /// Answers `prompt` and describes it. Alerts are acknowledged; everything else is declined.
  static func autoAnswer(_ prompt: BrowserPrompt) -> [String: AgentJSONValue] {
    switch prompt {
    case .dialog(let dialog):
      if dialog.kind == .alert { dialog.accept() } else { dialog.cancel() }
      return [
        "type": .string(dialog.kind.rawValue), "message": .string(dialog.message),
        "response": .string(dialog.kind == .alert ? "accepted" : "dismissed"),
      ]
    case .permission(let permission):
      permission.deny()
      return [
        "origin": .string(permission.origin),
        "permissions": .array(permission.permissions.names.map(AgentJSONValue.string)),
        "response": .string("denied"),
      ]
    case .fileChooser(let chooser):
      chooser.cancel()
      return ["response": .string("cancelled")]
    case .download(let download):
      download.cancel()
      return ["url": .string(download.url?.absoluteString ?? ""), "response": .string("cancelled")]
    case .authentication(let auth):
      auth.cancel()
      return ["host": .string(auth.space.host), "response": .string("cancelled")]
    case .certificateError(let certificate):
      certificate.cancel()
      return [
        "url": .string(certificate.url?.absoluteString ?? ""),
        "message": .string(certificate.message), "response": .string("cancelled"),
      ]
    case .color(let color):
      color.cancel()
      return ["response": .string("cancelled")]
    }
  }
}

/// A validated agent action. Validation follows `buildBrowserActionScript` in
/// `web/electron/src/browserActionScript.mjs`: unknown keys are rejected, refs are positive
/// integers, selectors at most 4096 characters, snapshot IDs 128, text 100 000.
nonisolated enum AgentAction: Sendable, Hashable {
  case advanced(AdvancedBrowserAction)
  case navigate(URL)
  case snapshot
  case click(AgentElementTarget)
  case type(AgentElementTarget, text: String)
  case press(BrowserAgentKey, BrowserAgentModifiers, AgentElementTarget?)
  case scroll(deltaX: Double, deltaY: Double, AgentElementTarget?)
  case evaluate(String)
  case waitForLoad(timeout: Duration?)
  case screenshot

  static let targetKeys = ["ref", "snapshot_id", "selector"]

  typealias Args = [String: AgentJSONValue]

  /// Allowed argument keys and the parser, per action name.
  private static let grammar:
    [String: (keys: [String], parse: @Sendable (Args) throws(BrowserError) -> Self)] = [
      "navigate": (["url"], { args throws(BrowserError) in .navigate(try url(args)) }),
      "snapshot": ([], { _ in .snapshot }),
      "screenshot": ([], { _ in .screenshot }),
      "click": (targetKeys, { args throws(BrowserError) in .click(try requiredTarget(args)) }),
      "type": (targetKeys + ["text"], { args throws(BrowserError) in try typeAction(args) }),
      "press": (
        targetKeys + ["key", "modifiers"], { args throws(BrowserError) in try press(args) }
      ),
      "scroll": (
        targetKeys + ["delta_x", "delta_y"], { args throws(BrowserError) in try scroll(args) }
      ),
      "evaluate": (
        ["expression"],
        { args throws(BrowserError) in
          .evaluate(try string(args, "expression", maxLength: 100_000, required: true) ?? "")
        }
      ),
      "wait_for_load": (
        ["timeout_ms"], { args throws(BrowserError) in .waitForLoad(timeout: try timeout(args)) }
      ),
    ]

  /// Parses `action` and `args`; the error text is what the agent sees.
  init(action: String, args: Args) throws(BrowserError) {
    if let expanded = try AdvancedBrowserAction.parse(action: action, args: args) {
      self = .advanced(expanded)
      return
    }
    guard let entry = Self.grammar[action] else {
      throw .agentActionFailed("Unknown browser action: \(action)")
    }
    if let unknown = args.keys.sorted().first(where: { !entry.keys.contains($0) }) {
      throw .agentActionFailed("Unsupported argument \"\(unknown)\" for browser action \(action)")
    }
    self = try entry.parse(args)
  }

  private static func typeAction(_ args: Args) throws(BrowserError) -> Self {
    let text = try string(args, "text", maxLength: 100_000, required: true) ?? ""
    return .type(try requiredTarget(args), text: text)
  }

  static func url(_ args: [String: AgentJSONValue]) throws(BrowserError) -> URL {
    guard let text = try string(args, "url", maxLength: 8192, required: true), !text.isEmpty,
      let url = URL(string: text), url.scheme != nil
    else {
      throw .agentActionFailed("url is required and must be an absolute URL")
    }
    return url
  }

  static func string(
    _ args: [String: AgentJSONValue], _ key: String, maxLength: Int, required: Bool
  ) throws(BrowserError) -> String? {
    guard let value = args[key] else {
      if required { throw .agentActionFailed("\(key) is required") }
      return nil
    }
    guard case .string(let text) = value, text.count <= maxLength else {
      throw .agentActionFailed("\(key) must be a string of at most \(maxLength) characters")
    }
    return text
  }

  private static func number(_ args: [String: AgentJSONValue], _ key: String)
    throws(BrowserError) -> Double?
  {
    guard let value = args[key] else { return nil }
    guard case .number(let number) = value, number.isFinite else {
      throw .agentActionFailed("\(key) must be a number")
    }
    return number
  }

  /// The target, when the args name one. A ref wins over a selector, as on the desktop app.
  static func target(_ args: [String: AgentJSONValue]) throws(BrowserError) -> AgentElementTarget? {
    let snapshotID = try string(args, "snapshot_id", maxLength: 128, required: false)
    if let ref = args["ref"] {
      guard case .number(let number) = ref, number.rounded() == number, number > 0,
        number <= 9_007_199_254_740_991
      else {
        throw .agentActionFailed("ref must be a positive integer")
      }
      return .ref(Int(number), snapshotID: snapshotID)
    }
    if let selector = try string(args, "selector", maxLength: 4096, required: false) {
      guard !selector.isEmpty else { throw .agentActionFailed("A ref or selector is required") }
      return .selector(selector)
    }
    return nil
  }

  static func requiredTarget(_ args: [String: AgentJSONValue]) throws(BrowserError)
    -> AgentElementTarget
  {
    guard let target = try target(args) else {
      throw .agentActionFailed("A ref or selector is required")
    }
    return target
  }

  private static func press(_ args: [String: AgentJSONValue]) throws(BrowserError) -> Self {
    let name = try string(args, "key", maxLength: 64, required: true) ?? ""
    guard let key = BrowserAgentKey(name: name) else {
      throw .agentActionFailed("Unknown key \"\(name)\"")
    }
    var names: [String] = []
    if let value = args["modifiers"] {
      guard case .array(let items) = value else {
        throw .agentActionFailed("modifiers must be an array of strings")
      }
      for item in items {
        guard case .string(let modifier) = item else {
          throw .agentActionFailed("modifiers must be an array of strings")
        }
        names.append(modifier)
      }
    }
    guard let modifiers = BrowserAgentModifiers(names: names) else {
      throw .agentActionFailed("Unknown modifier in \(names); use Shift, Control, Alt or Meta")
    }
    return .press(key, modifiers, try target(args))
  }

  private static func scroll(_ args: [String: AgentJSONValue]) throws(BrowserError) -> Self {
    let deltaX = try number(args, "delta_x")
    let deltaY = try number(args, "delta_y")
    guard deltaX != nil || deltaY != nil else {
      throw .agentActionFailed("scroll needs delta_x or delta_y")
    }
    return .scroll(deltaX: deltaX ?? 0, deltaY: deltaY ?? 0, try target(args))
  }

  private static func timeout(_ args: [String: AgentJSONValue]) throws(BrowserError) -> Duration? {
    guard let milliseconds = try number(args, "timeout_ms") else { return nil }
    guard milliseconds > 0 else { throw .agentActionFailed("timeout_ms must be positive") }
    return .milliseconds(Int(milliseconds))
  }
}

/// Where an element is, from `AgentBrowserScripts.locate`.
struct ElementLocation: Decodable {
  let centerX: Double
  let centerY: Double
  let width: Double
  let height: Double
  let editable: Bool
  let inputType: String?
  let tag: String

  enum CodingKeys: String, CodingKey {
    case centerX = "x"
    case centerY = "y"
    case width
    case height
    case editable
    case inputType
    case tag
  }

  var center: CGPoint { CGPoint(x: centerX, y: centerY) }
}

private struct ScriptFailure: Decodable {
  let error: String?
}

private struct FocusResult: Decodable {
  let focused: Bool
}

private struct ValueResult: Decodable {
  let value: String
  let hasValue: Bool
}

private struct ViewportPoint: Decodable {
  let horizontal: Double
  let vertical: Double

  enum CodingKeys: String, CodingKey {
    case horizontal = "x"
    case vertical = "y"
  }
}

/// `{href, readyState, title}` of a page.
struct AgentDocumentState: Decodable {
  let href: String
  let readyState: String
  let title: String
}

private struct SnapshotResult: Decodable {
  let snapshotID: String
  let url: String
  let title: String
  let tree: String

  enum CodingKeys: String, CodingKey {
    case snapshotID = "snapshot_id"
    case url
    case title
    case tree
  }
}

/// Running the actions.
extension AgentBrowserController {
  func run(_ action: AgentAction, on tab: any BrowserTab) async throws(BrowserError)
    -> AgentBrowserActionResult
  {
    switch action {
    case .advanced(let action):
      return try await runAdvanced(action, on: tab)
    case .navigate(let url):
      return try await navigate(url, tab)
    case .snapshot:
      let snapshot = try await evaluateJSON(AgentBrowserScripts.snapshot, SnapshotResult.self, tab)
      return .success([
        "snapshot_id": .string(snapshot.snapshotID), "url": .string(snapshot.url),
        "title": .string(snapshot.title), "tree": .string(snapshot.tree),
      ])
    case .evaluate(let expression):
      return .success(["value": AgentJSONValue(try await tab.evaluateJavaScript(expression))])
    case .waitForLoad(let timeout):
      let document = try await waitForLoad(tab, expecting: nil, timeout: timeout ?? actionTimeout)
      return .success(["url": .string(document.href), "title": .string(document.title)])
    case .screenshot:
      let png = try await tab.takeSnapshotPNG()
      return .success(dataURL: "data:image/png;base64," + png.base64EncodedString())
    case .click, .type, .press, .scroll:
      try await runInput(action, tab)
      return .success()
    }
  }

  private func runInput(_ action: AgentAction, _ tab: any BrowserTab) async throws(BrowserError) {
    switch action {
    case .click(let target):
      let location = try await locate(target, tab)
      try await tab.agentInput.click(at: location.center, clickCount: 1)
    case .type(let target, let text):
      try await type(text, into: target, tab)
    case .press(let key, let modifiers, let target):
      if let target {
        let focus = try await evaluateJSON(AgentBrowserScripts.focus(target), FocusResult.self, tab)
        guard focus.focused else { throw .agentActionFailed("The element did not take focus.") }
      }
      try await tab.agentInput.press(key, modifiers: modifiers)
    case .scroll(let deltaX, let deltaY, let target):
      let point: CGPoint
      if let target {
        point = try await locate(target, tab).center
      } else {
        let center = try await evaluateJSON(
          AgentBrowserScripts.viewportCenter, ViewportPoint.self, tab)
        point = CGPoint(x: center.horizontal, y: center.vertical)
      }
      try await tab.agentInput.scroll(at: point, deltaX: deltaX, deltaY: deltaY)
    default:
      throw .agentActionFailed("Not an input action.")
    }
    try await settleAfterInput(tab)
  }

  /// Renderer-direct input reaches the page asynchronously, on another channel than script
  /// evaluation; give it a moment, then wait out any navigation it started, so the next action
  /// sees its effect.
  func settleAfterInput(_ tab: any BrowserTab) async throws(BrowserError) {
    do {
      try await Task.sleep(for: .milliseconds(tab.agentInput.isRendererDirect ? 150 : 30))
    } catch {
      throw .agentActionFailed("The action was cancelled.")
    }
    if tab.state.isLoading {
      _ = try await waitForLoad(tab, expecting: nil, timeout: actionTimeout)
    }
  }

  func navigate(_ url: URL, _ tab: any BrowserTab) async throws(BrowserError)
    -> AgentBrowserActionResult
  {
    if case .deny(let reason) = urlPolicy.evaluate(url) {
      throw .navigationBlocked(url: url, reason: reason)
    }
    tab.load(url)
    let document = try await waitForLoad(tab, expecting: url, timeout: actionTimeout)
    return .success(["final_url": .string(document.href), "title": .string(document.title)])
  }

  private func type(_ text: String, into target: AgentElementTarget, _ tab: any BrowserTab)
    async throws(BrowserError)
  {
    let location = try await locate(target, tab)
    if location.tag == "select" {
      _ = try await runAdvanced(.select(target, values: [text]), on: tab)
      return
    }
    if let input = location.inputType,
      ["date", "datetime-local", "month", "week", "time", "range", "color"].contains(input)
    {
      _ = try await evaluateJSON(
        AgentBrowserScripts.setFieldValue(target, text: text), ValueResult.self, tab)
      return
    }
    guard location.editable else {
      throw .agentActionFailed("The <\(location.tag)> element is not a text field.")
    }
    try await tab.agentInput.click(at: location.center, clickCount: 1)
    let focus = try await evaluateJSON(
      AgentBrowserScripts.focusAndSelect(target), FocusResult.self, tab)
    guard focus.focused else { throw .agentActionFailed("The element did not take focus.") }
    if text.isEmpty {
      try await tab.agentInput.press(.backspace, modifiers: [])
    } else {
      try await tab.agentInput.insertText(text)
    }
    var value = try await evaluateJSON(AgentBrowserScripts.value(target), ValueResult.self, tab)
    for _ in 0..<20 where value.hasValue && !value.value.contains(text) {
      // Inserted text lands asynchronously in the renderer; poll briefly before failing.
      do {
        try await Task.sleep(for: .milliseconds(25))
      } catch {
        throw .agentActionFailed("The action was cancelled.")
      }
      value = try await evaluateJSON(AgentBrowserScripts.value(target), ValueResult.self, tab)
    }
    if value.hasValue, !value.value.contains(text) {
      throw .agentActionFailed("The typed text did not reach the element.")
    }
  }

  func locate(_ target: AgentElementTarget, _ tab: any BrowserTab)
    async throws(BrowserError) -> ElementLocation
  {
    let location = try await evaluateJSON(
      AgentBrowserScripts.locate(target), ElementLocation.self, tab)
    guard location.width > 0, location.height > 0 else {
      throw .agentActionFailed("The <\(location.tag)> element has no visible box to act on.")
    }
    return location
  }

  /// Runs a script that returns a JSON string, failing with its `{"error"}` when it has one.
  func evaluateJSON<T: Decodable>(_ script: String, _ type: T.Type, _ tab: any BrowserTab)
    async throws(BrowserError) -> T
  {
    let value = try await tab.evaluateJavaScript(script)
    guard case .string(let json) = value else {
      throw .agentActionFailed("The page script returned \(value) instead of JSON.")
    }
    let data = Data(json.utf8)
    do {
      if let message = try JSONDecoder().decode(ScriptFailure.self, from: data).error {
        throw BrowserError.agentActionFailed(message)
      }
      return try JSONDecoder().decode(type, from: data)
    } catch let error as BrowserError {
      throw error
    } catch {
      throw .agentActionFailed("The page script returned malformed JSON: \(error)")
    }
  }

  /// Waits until the document is complete and, after a navigation, until it is the new one.
  func waitForLoad(_ tab: any BrowserTab, expecting url: URL?, timeout: Duration)
    async throws(BrowserError) -> AgentDocumentState
  {
    let start = ContinuousClock.now
    var sawLoading = false
    repeat {
      let state = tab.state
      if state.isClosed { throw .tabClosed }
      if let error = state.lastError, !error.isCancellation { throw error }
      sawLoading = sawLoading || state.isLoading
      let elapsed = ContinuousClock.now - start
      if !state.isLoading, let document = try await documentState(tab),
        document.readyState == "complete",
        url == nil || sawLoading || document.href == url?.absoluteString || elapsed > .seconds(2)
      {
        return document
      }
      do {
        try await Task.sleep(for: .milliseconds(50))
      } catch {
        throw .agentActionFailed("The action was cancelled.")
      }
    } while ContinuousClock.now - start <= timeout
    throw .agentActionFailed(
      "The page did not finish loading within \(timeout.components.seconds) seconds.")
  }

  /// The document state, or nil while the engine is still creating the page.
  private func documentState(_ tab: any BrowserTab) async throws(BrowserError)
    -> AgentDocumentState?
  {
    do {
      return try await evaluateJSON(
        AgentBrowserScripts.documentState, AgentDocumentState.self, tab)
    } catch .tabNotReady {
      return nil
    }
  }
}
