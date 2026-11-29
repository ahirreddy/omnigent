#if os(macOS)
  import Foundation
  import OmnigentBrowser
  import OmnigentWebLayer

  extension ChromiumAgentInput {
    func click(at point: CGPoint, button: BrowserAgentButton, count: Int) throws(BrowserError) {
      let native: AgentMouseButton =
        switch button {
        case .left: .left
        case .right: .right
        case .middle: .middle
        }
      let renderer = try renderer()
      do {
        for index in 1...count {
          try renderer.agentClick(at: point, button: native, clickCount: index)
        }
      } catch { throw ChromiumBrowserTab.convert(error) }
    }
    func hover(at point: CGPoint) throws(BrowserError) {
      let renderer = try renderer()
      do { try renderer.agentMove(to: point) } catch { throw ChromiumBrowserTab.convert(error) }
    }
    func drag(from start: CGPoint, to end: CGPoint, remeasure: () async throws -> CGPoint)
      async throws(BrowserError) -> Bool
    {
      guard let webView else { throw .tabClosed }
      do { return try await webView.agentDrag(from: start, to: end, remeasure: remeasure) } catch {
        throw ChromiumBrowserTab.convert(error)
      }
    }

  }
#endif
