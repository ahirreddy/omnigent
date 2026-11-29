import Foundation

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
