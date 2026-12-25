import Foundation
import OmnigentBrowser
import OmnigentCoreFFI
import OmnigentStores

final class AgentBrowserPerformer: BrowserActionPerforming {
  private let controller: any AgentBrowserActing
  init(controller: any AgentBrowserActing) { self.controller = controller }
  var agentController: AgentBrowserController? { controller as? AgentBrowserController }
  static func forEdition(provider: DefaultBrowserEngineProvider) -> AgentBrowserPerformer? {
    #if OMNIGENT_CHROMIUM
      AgentBrowserPerformer(
        controller: AgentBrowserController(provider: provider, engine: .chromium))
    #else
      nil
    #endif
  }
  func perform(_ request: BrowserActionRequest) async throws -> Data {
    let action = try AgentBrowserActionRequest(
      eventJSON: try request.eventJSON(), conversationID: request.sessionId)
    return try await controller.perform(action).jsonData()
  }
}
