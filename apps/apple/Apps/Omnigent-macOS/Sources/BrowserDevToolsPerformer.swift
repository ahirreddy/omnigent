import Foundation
import OSLog
import OmnigentAppBrowser
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentStores

final class BrowserDevToolsPerformer: BrowserActionPerforming {
  private static let logger = Logger(subsystem: "ai.omnigent.mac", category: "agent-devtools")
  private static let emptyReply = DevToolsReply(data: DevToolsEmpty())
  private let tabs: BrowserTabHost
  private let settings: BrowserSettings
  private weak var connection: ConnectionStore?
  private let gate: () throws(BrowserError) -> (any BrowserAgentDevToolsGate)?

  init(
    tabs: BrowserTabHost, settings: BrowserSettings, connection: ConnectionStore?,
    gate: @escaping () throws(BrowserError) -> (any BrowserAgentDevToolsGate)?
  ) { (self.tabs, self.settings, self.connection, self.gate) = (tabs, settings, connection, gate) }

  func perform(_ request: BrowserActionRequest) async throws -> Data {
    let operation = String(request.action.dropFirst(BrowserActionStore.devToolsActionPrefix.count))
    let args = try Self.arguments(request.argsJson)
    guard settings.agentDevTools else {
      closeGate()
      return try Self.encode(
        DevToolsRefusal(
          "agent_browsing_off", "Agent browsing is turned off in this Mac's browser settings."))
    }
    let sessionID = request.sessionId
    let reply: any Encodable
    do throws(BrowserError) {
      switch operation {
      case "attach": reply = try await attach(sessionID)
      case "tunnel": reply = try await tunnel(sessionID, ticket: args["ticket"] as? String ?? "")
      case "tabs.list":
        reply = DevToolsReply(
          data: DevToolsListing(tabs: await syncScope(sessionID, gate: try gate())))
      case "tabs.create":
        let url = (args["url"] as? String).flatMap(URL.init(string:))
        let tab = try await tabs.openDevToolsTab(
          sessionID: sessionID, url: url, stopTurn: stopTurn(sessionID))
        try gate()?.addAgentDevToolsTarget(tab.targetID, scope: sessionID)
        reply = DevToolsReply(data: tab)
      case "tabs.close":
        try tabs.closeDevToolsTab(sessionID: sessionID, targetID: Self.target(args))
        reply = Self.emptyReply
      case "tabs.agent_state":
        try tabs.setDevToolsAgentState(
          sessionID: sessionID, targetID: Self.target(args),
          state: args["state"] as? String ?? "", stopTurn: stopTurn(sessionID))
        reply = Self.emptyReply
      default: reply = DevToolsRefusal("unknown_op", "This app does not know \(operation).")
      }
    } catch { reply = DevToolsRefusal("browser_error", String(describing: error)) }
    return try Self.encode(reply)
  }
  private func syncScope(_ sessionID: String, gate: (any BrowserAgentDevToolsGate)?) async
    -> [BrowserDevToolsTab]
  {
    let listing = await tabs.devToolsTabs(sessionID: sessionID)
    gate?.setAgentDevToolsScope(sessionID, targets: Set(listing.map(\.targetID)))
    return listing
  }
  private func attach(_ sessionID: String) async throws(BrowserError) -> any Encodable {
    switch try await openGate(sessionID) {
    case .refused(let refusal): refusal
    case .open(_, let endpoint):
      DevToolsReply(data: DevToolsAttach(port: endpoint.port, path: endpoint.path))
    }
  }
  private func tunnel(_ sessionID: String, ticket: String) async throws(BrowserError)
    -> any Encodable
  {
    switch try await openGate(sessionID) {
    case .refused(let refusal): return refusal
    case .open(let core, let endpoint):
      do {
        try await BrowserDevToolsTunnel.open(
          server: try core.browserDevtoolsTunnelRequest(sessionId: sessionID, ticket: ticket),
          gate: endpoint)
      } catch {
        return DevToolsRefusal(
          "tunnel_failed",
          "This Mac could not open its browser tunnel: \(error.localizedDescription)")
      }
      return Self.emptyReply
    }
  }
  private enum GateOpening {
    case open(ClientCore, BrowserAgentDevToolsEndpoint)
    case refused(DevToolsRefusal)
    static func refuse(_ error: String, _ message: String) -> Self {
      .refused(DevToolsRefusal(error, message))
    }
  }
  private func openGate(_ sessionID: String) async throws(BrowserError) -> GateOpening {
    guard let core = connection?.core else {
      return .refuse("not_connected", "The app has no server connection.")
    }
    do {
      guard try await core.panelFeatures().agentBrowserDevtools else {
        return .refuse("feature_off", "The server does not offer agent browsing.")
      }
    } catch {
      return .refuse(
        "server_error",
        "The app could not read the server's features: \(error.localizedDescription)"
      )
    }
    guard let gate = try gate() else {
      return .refuse("endpoint_unavailable", "This Mac's browser has no agent DevTools.")
    }
    _ = await syncScope(sessionID, gate: gate)
    return .open(core, try await gate.agentDevToolsEndpoint(scope: sessionID))
  }
  private func closeGate() {
    do throws(BrowserError) { try gate()?.closeAgentDevToolsEndpoint() } catch {
      Self.logger.error(
        "The agent DevTools gate could not be closed: \(String(describing: error), privacy: .public)"
      )
    }
  }
  private func stopTurn(_ sessionID: String) -> @MainActor () -> Void {
    { [weak connection] in
      if let conversation = connection?.conversation(sessionID) {
        Task { await conversation.interrupt() }
      }
    }
  }
  private static func arguments(_ json: String) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
    else { throw BrowserError.agentActionFailed("The request's arguments are not an object.") }
    return object
  }
  private static func target(_ args: [String: Any]) throws(BrowserError) -> String {
    guard let target = args["target_id"] as? String, !target.isEmpty else {
      throw .agentActionFailed("The request names no target_id.")
    }
    return target
  }
  private static func encode(_ value: some Encodable) throws -> Data {
    try JSONEncoder().encode(value)
  }
}

private struct DevToolsReply<Payload: Encodable>: Encodable {
  var ok = true
  let data: Payload
}
private struct DevToolsRefusal: Encodable {
  var ok = false
  let error: String
  let message: String
  init(_ error: String, _ message: String) { (self.error, self.message) = (error, message) }
}
private struct DevToolsListing: Encodable { let tabs: [BrowserDevToolsTab] }
private struct DevToolsAttach: Encodable {
  let port: Int
  let path: String
}
private struct DevToolsEmpty: Encodable {}
