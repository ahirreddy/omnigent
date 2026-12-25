public import CoreGraphics
internal import Foundation
internal import os
/// Runs agent browser actions.
public protocol AgentBrowserActing: AnyObject {
  func perform(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult
  func close(conversationID: String)
}
/// Manages per-conversation isolated agent tabs driven via engine agent input.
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
  let profileForConversation: (String) -> BrowserProfile, logger = Logger.browser("agent")
  var sessions: [String: AgentSession] = [:]
  private var tails: [String: Task<AgentBrowserActionResult, Never>] = [:]
  /// Creates a lazy controller with URL policy and per-conversation ephemeral profiles.
  public init(provider: any BrowserEngineProvider, engine: BrowserEngineKind, urlPolicy: any BrowserURLPolicy = BrowserURLRules(), profile: @escaping (String) -> BrowserProfile = { .ephemeral("agent:\($0)") }, actionTimeout: Duration = .seconds(20), viewport: CGSize = CGSize(width: 1280, height: 800)) { (self.provider, engineKind, self.urlPolicy, profileForConversation, self.actionTimeout, self.viewport) = (provider, engine, urlPolicy, profile, actionTimeout, viewport) }
  /// The tab that receives the conversation's next action, if one exists.
  public func activeTab(conversationID: String) -> (any BrowserTab)? { sessions[conversationID]?.activePage?.tab }
  /// Serializes and runs `request` in the conversation's isolated session.
  public func perform(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult {
    let (id, previous) = (request.conversationID, tails[request.conversationID])
    let task = Task { [weak self] () -> AgentBrowserActionResult in
      if let previous { _ = await previous.value }
      guard let self else { return .failure("The agent browser was closed.") }
      return await self.execute(request)
    }
    tails[id] = task
    let result = await task.value
    if tails[id] == task { tails[id] = nil }
    return result
  }
  private func execute(_ request: AgentBrowserActionRequest) async -> AgentBrowserActionResult {
    var session: AgentSession?
    do throws(BrowserError) {
      let (action, current) = (try AgentAction(action: request.action, args: request.args), try self.session(for: request.conversationID))
      session = current
      guard let page = current.activePage else { throw .tabClosed }
      return try await run(action, on: page.tab).merging(current.takeEvents())
    } catch {
      logger.error("Agent action \(request.action, privacy: .public) (\(request.actionID, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
      return AgentBrowserActionResult(ok: false, error: error.localizedDescription, data: session?.takeEvents() ?? [:])
    }
  }
  /// Closes the conversation's tabs and removes its session.
  public func close(conversationID: String) { sessions.removeValue(forKey: conversationID)?.close() }
  /// Closes every agent page.
  public func closeAll() {
    sessions.values.forEach { $0.close() }
    sessions.removeAll()
  }
  private func session(for conversationID: String) throws(BrowserError) -> AgentSession {
    let profile = sessions[conversationID]?.profile ?? profileForConversation(conversationID)
    guard !BrowserUserProfile.isUserProfile(profile) else { throw .notAllowed("Agent pages cannot use the user's browser profile \(profile.identifier).") }
    let session = sessions[conversationID] ?? AgentSession(profile: profile)
    sessions[conversationID] = session
    session.pruneClosedPages()
    if session.activePage == nil { session.pages.append(adopt(try provider.engine(for: engineKind).makeTab(profile: session.profile, initialURL: nil))) }
    return session
  }
  func adopt(_ tab: any BrowserTab) -> AgentPage {
    (tab.delegate, tab.popupPolicy, tab.urlPolicy) = (self, .requireUserGesture, urlPolicy)
    return AgentPage(tab: tab, viewport: viewport)
  }
  func session(containing tab: any BrowserTab) -> AgentSession? { sessions.values.first { $0.pages.contains { $0.tab === tab } } }
  func run(_ action: AgentAction, on tab: any BrowserTab) async throws(BrowserError) -> AgentBrowserActionResult {
    switch action {
    case .advanced(let action): return try await runAdvanced(action, on: tab)
    case .navigate(let url): return try await navigate(url, tab)
    case .snapshot:
      let snap = try await evaluateJSON(AgentBrowserScripts.snapshot, SnapshotResult.self, tab)
      return .success(["snapshot_id": .string(snap.snapshotID), "url": .string(snap.url), "title": .string(snap.title), "tree": .string(snap.tree)])
    case .evaluate(let expression): return .success(["value": AgentJSONValue(try await tab.evaluateJavaScript(expression))])
    case .waitForLoad(let timeout):
      let doc = try await waitForLoad(tab, expecting: nil, timeout: timeout ?? actionTimeout)
      return .success(["url": .string(doc.href), "title": .string(doc.title)])
    case .screenshot: return .success(dataURL: "data:image/png;base64," + (try await tab.takeSnapshotPNG()).base64EncodedString())
    case .click(let target): try await tab.agentInput.click(at: locate(target, tab).center, clickCount: 1)
    case .type(let target, let text): try await type(text, into: target, tab)
    case .press(let key, let modifiers, let target): try await press(key, modifiers: modifiers, target: target, on: tab)
    case .scroll(let deltaX, let deltaY, let target): try await scrollDirect(deltaX: deltaX, deltaY: deltaY, target: target, on: tab)
    }
    try await settleAfterInput(tab)
    return .success()
  }
  private func press(_ key: BrowserAgentKey, modifiers: BrowserAgentModifiers, target: AgentElementTarget?, on tab: any BrowserTab) async throws(BrowserError) {
    if let target { guard try await evaluateJSON(AgentBrowserScripts.focus(target), FocusResult.self, tab).focused else { throw .agentActionFailed("The element did not take focus.") } }
    try await tab.agentInput.press(key, modifiers: modifiers)
  }
  private func scrollDirect(deltaX: Double, deltaY: Double, target: AgentElementTarget?, on tab: any BrowserTab) async throws(BrowserError) {
    let point = if let target { try await locate(target, tab).center } else { try await evaluateJSON(AgentBrowserScripts.viewportCenter, DropPoint.self, tab).center }
    try await tab.agentInput.scroll(at: point, deltaX: deltaX, deltaY: deltaY)
  }
  func runAdvanced(_ action: AdvancedBrowserAction, on tab: any BrowserTab) async throws(BrowserError) -> AgentBrowserActionResult {
    switch action {
    case .history(let command): return try await history(command, tab)
    case .tabs(let command): return try await manageTabs(command, tab)
    case .click(let target, let button, let count): try await tab.agentInput.click(at: locate(target, tab).center, button: button, count: count)
    case .hover(let target): try await tab.agentInput.hover(at: locate(target, tab).center)
    case .drag(let from, let to):
      let points = try await evaluateJSON(AgentBrowserScripts.dragPoints(from: from, to: to), DragPoints.self, tab)
      return .success(["html_drag": .bool(try await tab.agentInput.drag(from: points.start, to: points.end) { try await self.evaluateJSON(AgentBrowserScripts.dropPoint(to), DropPoint.self, tab).center })])
    case .press(let key, let modifiers, let target):
      if case .character(let letter) = key, ["v", "x", "c"].contains(String(letter).lowercased()), !modifiers.isDisjoint(with: [.command, .control]) { throw .notAllowed("Agent keys cannot use the system clipboard.") }
      return try await run(.press(key, modifiers, target), on: tab)
    case .select(let target, let values): return .success(try await evaluateJSON(AgentBrowserScripts.select(target, values: values), [String: AgentJSONValue].self, tab))
    case .check(let target, let checked): return try await check(target, checked: checked, tab)
    case .scroll(let target, let direction, let amount): return try await scroll(target, direction: direction, amount: amount, tab)
    }
    try await settleAfterInput(tab)
    return .success()
  }
  private func history(_ command: AdvancedBrowserAction.History, _ tab: any BrowserTab) async throws(BrowserError) -> AgentBrowserActionResult {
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
    try await settleAfterInput(tab)
    let doc = try await waitForLoad(tab, expecting: nil, timeout: actionTimeout)
    let address = URL(string: doc.href) ?? previous
    if case .deny(let reason) = urlPolicy.evaluate(address) { throw .navigationBlocked(url: address, reason: reason) }
    return .success(["url": .string(doc.href), "final_url": .string(doc.href), "title": .string(doc.title)])
  }
  private func manageTabs(_ command: AdvancedBrowserAction.Tabs, _ tab: any BrowserTab) async throws(BrowserError) -> AgentBrowserActionResult {
    guard let session = session(containing: tab), let current = session.activePage else { throw .tabClosed }
    switch command {
    case .list:
      return .success(["current_tab_id": .string(current.id), "tabs": .array(session.pages.map { .object(["tab_id": .string($0.id), "current": .bool($0 === current), "url": .string($0.tab.state.url?.absoluteString ?? "about:blank"), "title": .string($0.tab.state.title)]) })])
    case .new(let url):
      let page = adopt(try provider.engine(for: engineKind).makeTab(profile: session.profile, initialURL: nil))
      session.pages.append(page)
      guard let url else { return .success(["tab_id": .string(page.id)]) }
      do { return try await navigate(url, page.tab).merging(["tab_id": .string(page.id)]) } catch {
        session.remove(page, closing: true)
        throw error
      }
    case .select(let id):
      let page = try session.page(id)
      session.remove(page, closing: false)
      session.pages.append(page)
      return .success(["tab_id": .string(id)])
    case .close(let id):
      let page = try session.page(id ?? current.id)
      session.remove(page, closing: true)
      return .success(["closed_tab_id": .string(page.id), "current_tab_id": session.activePage.map { .string($0.id) } ?? .null])
    }
  }
  private func check(_ target: AgentElementTarget, checked: Bool, _ tab: any BrowserTab) async throws(BrowserError) -> AgentBrowserActionResult {
    let script = try AgentBrowserScripts.checkState(target)
    var state = try await evaluateJSON(script, CheckState.self, tab)
    guard state.checked != checked else { return .success(["checked": .bool(checked)]) }
    if state.radio && !checked { throw .agentActionFailed("Select another radio button to uncheck this one.") }
    try await tab.agentInput.click(at: locate(target, tab).center, clickCount: 1)
    try await settleAfterInput(tab)
    state = try await evaluateJSON(script, CheckState.self, tab)
    guard state.checked == checked else { throw .agentActionFailed("The control did not change to the requested state.") }
    return .success(["checked": .bool(checked)])
  }
  private func scroll(_ target: AgentElementTarget?, direction: AdvancedBrowserAction.Direction, amount: Int?, _ tab: any BrowserTab) async throws(BrowserError) -> AgentBrowserActionResult {
    if let target { _ = try await locate(target, tab) }
    let script = try AgentBrowserScripts.scrollState(target, direction: direction)
    let initial = try await evaluateJSON(script, ScrollState.self, tab)
    let magnitude = Double(amount ?? max(1, Int(initial.extent * 0.8)))
    let (signed, vertical) = (direction == .upwards || direction == .left ? -magnitude : magnitude, direction == .upwards || direction == .down)
    try await tab.agentInput.scroll(at: CGPoint(x: initial.centerX, y: initial.centerY), deltaX: vertical ? 0 : signed, deltaY: vertical ? signed : 0)
    try await settleAfterInput(tab)
    let state = try await evaluateJSON(script, ScrollState.self, tab)
    return .success(["scroll_x": .number(state.left), "scroll_y": .number(state.top), "container": .string(state.container), "at_end": .bool(state.atEnd)])
  }
  private func sleep(_ duration: Duration) async throws(BrowserError) { do { try await Task.sleep(for: duration) } catch { throw .agentActionFailed("The action was cancelled.") } }
  func settleAfterInput(_ tab: any BrowserTab) async throws(BrowserError) {
    try await sleep(.milliseconds(tab.agentInput.isRendererDirect ? 150 : 30))
    if tab.state.isLoading { _ = try await waitForLoad(tab, expecting: nil, timeout: actionTimeout) }
  }
  func navigate(_ url: URL, _ tab: any BrowserTab) async throws(BrowserError) -> AgentBrowserActionResult {
    if case .deny(let reason) = urlPolicy.evaluate(url) { throw .navigationBlocked(url: url, reason: reason) }
    tab.load(url)
    let doc = try await waitForLoad(tab, expecting: url, timeout: actionTimeout)
    return .success(["final_url": .string(doc.href), "title": .string(doc.title)])
  }
  private func type(_ text: String, into target: AgentElementTarget, _ tab: any BrowserTab) async throws(BrowserError) {
    let location = try await locate(target, tab)
    if location.tag == "select" {
      _ = try await runAdvanced(.select(target, values: [text]), on: tab)
      return
    }
    if let input = location.inputType, ["date", "datetime-local", "month", "week", "time", "range", "color"].contains(input) {
      _ = try await evaluateJSON(AgentBrowserScripts.setFieldValue(target, text: text), ValueResult.self, tab)
      return
    }
    guard location.editable else { throw .agentActionFailed("The <\(location.tag)> element is not a text field.") }
    try await tab.agentInput.click(at: location.center, clickCount: 1)
    guard try await evaluateJSON(AgentBrowserScripts.focusAndSelect(target), FocusResult.self, tab).focused else { throw .agentActionFailed("The element did not take focus.") }
    if text.isEmpty { try await tab.agentInput.press(.backspace, modifiers: []) } else { try await tab.agentInput.insertText(text) }
    var value = try await evaluateJSON(AgentBrowserScripts.value(target), ValueResult.self, tab)
    for _ in 0..<20 where value.hasValue && !value.value.contains(text) {
      try await sleep(.milliseconds(25))
      value = try await evaluateJSON(AgentBrowserScripts.value(target), ValueResult.self, tab)
    }
    if value.hasValue, !value.value.contains(text) { throw .agentActionFailed("The typed text did not reach the element.") }
  }
  func locate(_ target: AgentElementTarget, _ tab: any BrowserTab) async throws(BrowserError) -> ElementLocation {
    let location = try await evaluateJSON(AgentBrowserScripts.locate(target), ElementLocation.self, tab)
    guard location.width > 0, location.height > 0 else { throw .agentActionFailed("The <\(location.tag)> element has no visible box to act on.") }
    return location
  }
  func evaluateJSON<Value: Decodable>(_ script: String, _ type: Value.Type, _ tab: any BrowserTab) async throws(BrowserError) -> Value {
    let value = try await tab.evaluateJavaScript(script)
    guard case .string(let json) = value else { throw .agentActionFailed("The page script returned \(value) instead of JSON.") }
    let data = Data(json.utf8)
    do {
      if let message = try JSONDecoder().decode(ScriptFailure.self, from: data).error { throw BrowserError.agentActionFailed(message) }
      return try JSONDecoder().decode(type, from: data)
    } catch let error as BrowserError { throw error } catch { throw .agentActionFailed("The page script returned malformed JSON: \(error)") }
  }
  func waitForLoad(_ tab: any BrowserTab, expecting url: URL?, timeout: Duration) async throws(BrowserError) -> AgentDocumentState {
    let start = ContinuousClock.now
    var sawLoading = false
    repeat {
      let state = tab.state
      if state.isClosed { throw .tabClosed }
      if let error = state.lastError, !error.isCancellation { throw error }
      sawLoading = sawLoading || state.isLoading
      if !state.isLoading, let doc = try await documentState(tab), doc.readyState == "complete", url == nil || sawLoading || doc.href == url?.absoluteString || ContinuousClock.now - start > .seconds(2) { return doc }
      try await sleep(.milliseconds(50))
    } while ContinuousClock.now - start <= timeout
    throw .agentActionFailed("The page did not finish loading within \(timeout.components.seconds) seconds.")
  }
  private func documentState(_ tab: any BrowserTab) async throws(BrowserError) -> AgentDocumentState? { do { return try await evaluateJSON(AgentBrowserScripts.documentState, AgentDocumentState.self, tab) } catch .tabNotReady { return nil } }
}
extension AgentBrowserController: BrowserTabDelegate {
  /// Answers the prompt at once (see `autoAnswer(_:)`) and records it.
  public func tab(_ tab: any BrowserTab, didRequest prompt: BrowserPrompt) {
    var event = Self.autoAnswer(prompt)
    event["kind"] = .string(prompt.kindName)
    record(event, from: tab)
  }
  /// Records that the engine withdrew a prompt.
  public func tab(_ tab: any BrowserTab, didCancel prompt: BrowserPrompt) { record(["kind": .string(prompt.kindName), "response": "withdrawn"], from: tab) }
  /// Keeps the popup as the conversation's newest, active page.
  public func tab(_ tab: any BrowserTab, didOpen popup: BrowserPopup) {
    guard let session = session(containing: tab) else {
      logger.error("A popup opened from a tab this controller does not own; closing it.")
      popup.tab.close()
      return
    }
    session.pages.append(adopt(popup.tab))
    record(["kind": "popup", "url": .string(popup.targetURL?.absoluteString ?? "")], from: tab)
  }
  /// Records a popup the policy stopped.
  public func tab(_ tab: any BrowserTab, didBlock popup: BrowserBlockedPopup) { record(["kind": "popup_blocked", "url": .string(popup.url?.absoluteString ?? ""), "reason": .string(popup.reason)], from: tab) }
  /// Cancels the download and records it.
  public func tab(_ tab: any BrowserTab, didStart download: BrowserDownload) {
    var event: [String: AgentJSONValue] = ["kind": "download", "url": .string(download.url?.absoluteString ?? "")]
    do throws(BrowserError) {
      try download.cancel()
      event["response"] = "cancelled"
    } catch {
      logger.error("Cancelling an agent download failed: \(error.localizedDescription, privacy: .public)")
      event["response"] = .string("cancel failed: \(error.localizedDescription)")
    }
    record(event, from: tab)
  }
  private func record(_ event: [String: AgentJSONValue], from tab: any BrowserTab) {
    if let session = session(containing: tab) { session.events.append(.object(event)) } else { logger.error("A prompt arrived from a tab this controller does not own.") }
  }
  static func autoAnswer(_ prompt: BrowserPrompt) -> [String: AgentJSONValue] {
    if case .dialog(let dialog) = prompt, dialog.kind == .alert {
      dialog.accept()
      return ["type": .string(dialog.kind.rawValue), "message": .string(dialog.message), "response": "accepted"]
    }
    prompt.cancelOrDeny()
    return switch prompt {
    case .dialog(let dialog): ["type": .string(dialog.kind.rawValue), "message": .string(dialog.message), "response": "dismissed"]
    case .permission(let permission): ["origin": .string(permission.origin), "permissions": .array(permission.permissions.names.map(AgentJSONValue.string)), "response": "denied"]
    case .download(let download): ["url": .string(download.url?.absoluteString ?? ""), "response": "cancelled"]
    case .authentication(let auth): ["host": .string(auth.space.host), "response": "cancelled"]
    case .certificateError(let cert): ["url": .string(cert.url?.absoluteString ?? ""), "message": .string(cert.message), "response": "cancelled"]
    case .fileChooser, .color: ["response": "cancelled"]
    }
  }
}
final class AgentSession {
  let profile: BrowserProfile
  var pages: [AgentPage] = [], events: [AgentJSONValue] = []
  init(profile: BrowserProfile) { self.profile = profile }
  var activePage: AgentPage? { pages.last { !$0.tab.state.isClosed } }
  func pruneClosedPages() {
    pages.filter { $0.tab.state.isClosed }.forEach { $0.close() }
    pages.removeAll { $0.tab.state.isClosed }
  }
  func takeEvents() -> [String: AgentJSONValue] {
    defer { events.removeAll() }
    return events.isEmpty ? [:] : ["dialogs": .array(events)]
  }
  func remove(_ page: AgentPage, closing: Bool) {
    pages.removeAll { $0 === page }
    if closing { page.close() }
  }
  func close() {
    pages.forEach { $0.close() }
    pages.removeAll()
  }
  fileprivate func page(_ id: String) throws(BrowserError) -> AgentPage {
    guard let page = pages.first(where: { $0.id == id && !$0.tab.state.isClosed }) else { throw .agentActionFailed("No open session tab with id \(id).") }
    return page
  }
}
final class AgentPage {
  let id = UUID().uuidString, tab: any BrowserTab
  private let host = BrowserOffscreenHost()
  init(tab: any BrowserTab, viewport: CGSize) {
    self.tab = tab
    tab.agentInput.prepareForAgent(viewport: viewport)
    if tab.agentInput.needsHostWindow { host.mount(tab.platformView, viewport: viewport) }
  }
  func close() {
    tab.close()
    host.close()
  }
}
nonisolated enum AgentAction: Sendable, Hashable {
  case advanced(AdvancedBrowserAction)
  case navigate(URL)
  case snapshot, screenshot
  case click(AgentElementTarget)
  case type(AgentElementTarget, text: String)
  case press(BrowserAgentKey, BrowserAgentModifiers, AgentElementTarget?)
  case scroll(deltaX: Double, deltaY: Double, AgentElementTarget?)
  case evaluate(String)
  case waitForLoad(timeout: Duration?)
  static let targetKeys = ["ref", "snapshot_id", "selector"]
  typealias Args = [String: AgentJSONValue]
  private static let grammar: [String: (keys: [String], parse: @Sendable (Args) throws(BrowserError) -> Self)] = [
    "navigate": (["url"], { args throws(BrowserError) in .navigate(try url(args)) }), "snapshot": ([], { _ in .snapshot }), "screenshot": ([], { _ in .screenshot }),
    "click": (targetKeys, { args throws(BrowserError) in .click(try requiredTarget(args)) }),
    "type": (targetKeys + ["text"], { args throws(BrowserError) in .type(try requiredTarget(args), text: try string(args, "text", maxLength: 100_000, required: true) ?? "") }),
    "press": (targetKeys + ["key", "modifiers"], { args throws(BrowserError) in try press(args) }),
    "scroll": (targetKeys + ["delta_x", "delta_y"], { args throws(BrowserError) in try scroll(args) }),
    "evaluate": (["expression"], { args throws(BrowserError) in .evaluate(try string(args, "expression", maxLength: 100_000, required: true) ?? "") }),
    "wait_for_load": (["timeout_ms"], { args throws(BrowserError) in .waitForLoad(timeout: try timeout(args)) })]
  init(action: String, args: Args) throws(BrowserError) {
    if let expanded = try AdvancedBrowserAction.parse(action: action, args: args) {
      self = .advanced(expanded)
      return
    }
    guard let entry = Self.grammar[action] else { throw .agentActionFailed("Unknown browser action: \(action)") }
    try Self.validate(args, allowed: entry.keys, action: action)
    self = try entry.parse(args)
  }
  static func validate(_ args: Args, allowed: [String], action: String? = nil) throws(BrowserError) {
    guard let unknown = args.keys.sorted().first(where: { !allowed.contains($0) }) else { return }
    throw .agentActionFailed(action.map { "Unsupported argument \"\(unknown)\" for browser action \($0)" } ?? "Unsupported browser action argument \(unknown).")
  }
  static func url(_ args: Args) throws(BrowserError) -> URL {
    guard let text = try string(args, "url", maxLength: 8192, required: true), !text.isEmpty, let url = URL(string: text), url.scheme != nil else { throw .agentActionFailed("url is required and must be an absolute URL") }
    return url
  }
  static func string(_ args: Args, _ key: String, maxLength: Int, required: Bool) throws(BrowserError) -> String? {
    guard let value = args[key] else {
      if required { throw .agentActionFailed("\(key) is required") }
      return nil
    }
    guard case .string(let text) = value, text.count <= maxLength else { throw .agentActionFailed("\(key) must be a string of at most \(maxLength) characters") }
    return text
  }
  static func stringArray(_ value: AgentJSONValue, maxLength: Int = .max, invalid: String) throws(BrowserError) -> [String] {
    guard case .array(let items) = value else { throw .agentActionFailed(invalid) }
    var values: [String] = []
    for item in items {
      guard case .string(let text) = item, text.count <= maxLength else { throw .agentActionFailed(invalid) }
      values.append(text)
    }
    return values
  }
  private static func number(_ args: Args, _ key: String) throws(BrowserError) -> Double? {
    guard let value = args[key] else { return nil }
    guard case .number(let number) = value, number.isFinite else { throw .agentActionFailed("\(key) must be a number") }
    return number
  }
  static func target(_ args: Args) throws(BrowserError) -> AgentElementTarget? {
    let snapshotID = try string(args, "snapshot_id", maxLength: 128, required: false)
    if let ref = args["ref"] {
      guard case .number(let number) = ref, number.rounded() == number, number > 0, number <= 9_007_199_254_740_991 else { throw .agentActionFailed("ref must be a positive integer") }
      return .ref(Int(number), snapshotID: snapshotID)
    }
    guard let selector = try string(args, "selector", maxLength: 4096, required: false) else { return nil }
    guard !selector.isEmpty else { throw .agentActionFailed("A ref or selector is required") }
    return .selector(selector)
  }
  static func requiredTarget(_ args: Args) throws(BrowserError) -> AgentElementTarget {
    guard let target = try target(args) else { throw .agentActionFailed("A ref or selector is required") }
    return target
  }
  private static func press(_ args: Args) throws(BrowserError) -> Self {
    let name = try string(args, "key", maxLength: 64, required: true) ?? ""
    guard let key = BrowserAgentKey(name: name) else { throw .agentActionFailed("Unknown key \"\(name)\"") }
    let names = try args["modifiers"].map { value throws(BrowserError) in try stringArray(value, invalid: "modifiers must be an array of strings") } ?? []
    guard let modifiers = BrowserAgentModifiers(names: names) else { throw .agentActionFailed("Unknown modifier in \(names); use Shift, Control, Alt or Meta") }
    return .press(key, modifiers, try target(args))
  }
  private static func scroll(_ args: Args) throws(BrowserError) -> Self {
    let (deltaX, deltaY) = (try number(args, "delta_x"), try number(args, "delta_y"))
    guard deltaX != nil || deltaY != nil else { throw .agentActionFailed("scroll needs delta_x or delta_y") }
    return .scroll(deltaX: deltaX ?? 0, deltaY: deltaY ?? 0, try target(args))
  }
  private static func timeout(_ args: Args) throws(BrowserError) -> Duration? {
    guard let milliseconds = try number(args, "timeout_ms") else { return nil }
    guard milliseconds > 0 else { throw .agentActionFailed("timeout_ms must be positive") }
    return .milliseconds(Int(milliseconds))
  }
}
private struct DragPoints: Decodable {
  let startX, startY, endX, endY: Double
  var start: CGPoint { CGPoint(x: startX, y: startY) }
  var end: CGPoint { CGPoint(x: endX, y: endY) }
}
private struct CheckState: Decodable { let checked, radio: Bool }
private struct ScrollState: Decodable {
  let centerX, centerY, left, top, extent: Double
  let container: String
  let atEnd: Bool
}
private struct DropPoint: Decodable {
  let centerX, centerY: Double
  var center: CGPoint { CGPoint(x: centerX, y: centerY) }
}
struct ElementLocation: Decodable {
  let centerX, centerY, width, height: Double
  let editable: Bool
  let inputType: String?
  let tag: String
  var center: CGPoint { CGPoint(x: centerX, y: centerY) }
}
private struct ScriptFailure: Decodable { let error: String? }
private struct FocusResult: Decodable { let focused: Bool }
private struct ValueResult: Decodable {
  let value: String
  let hasValue: Bool
}
struct AgentDocumentState: Decodable { let href, readyState, title: String }
private struct SnapshotResult: Decodable {
  let snapshotID, url, title, tree: String
  enum CodingKeys: String, CodingKey { case snapshotID = "snapshot_id", url, title, tree }
}
