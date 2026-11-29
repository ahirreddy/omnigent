import Foundation
import OmnigentUIComponents

// Settings › General › Links and Sessions: in-app links and sub-agents in their own window.
extension WindowTabs {
  enum LinkSource {
    case conversation(String)
    case tab(String)

    func tabID(in store: TabStore) -> String? {
      switch self {
      case .conversation(let id): store.tabs.first { $0.content.conversationID == id }?.id
      case .tab(let id): store.tab(id)?.id
      }
    }
  }

  /// Routes web links beside the source tab when the window offers an in-app browser.
  func linkOpener(
    _ fallback: ExternalURLOpener, inApp: Bool, from source: LinkSource? = nil,
    in sessionID: String
  ) -> ExternalURLOpener {
    fallback.preferringInApp(inApp && browser != nil) { url in
      openLinkBeside(url, from: source, in: sessionID)
    }
  }

  /// Places the page beside the source pane, or in a tab on compact displays.
  func openLinkBeside(_ url: URL, from source: LinkSource? = nil, in sessionID: String) {
    guard supportsSplit, let browser else {
      openBrowser(url: url, in: sessionID)
      return
    }
    let store = groups.group(sessionID)
    let sourceID = (source ?? .conversation(sessionID)).tabID(in: store) ?? store.selectedID
    let page = browser.makePage(url: url)
    let tab = store.open(.browser(browserID: page.id), select: false, browserState: page.state)
    if let layout = store.layout, let anchor = sourceID, layout.keys.contains(anchor) {
      store.movePane(tab.id, beside: anchor, edge: .right)
    } else {
      let pane = sourceID.flatMap(store.pane(of:)) ?? store.split?.focused ?? .leading
      store.show(tab.id, in: pane.other)
    }
    groups.show(.session(sessionID))
  }

  /// The routes for `sessionID`'s conversation, shown in `ownerID`'s tabs (its own when `nil`).
  /// A sub-agent opens in a tab of that strip; with `subagentsApart`, in a window of its own
  /// where the platform has windows.
  func routes(for sessionID: String, in ownerID: String? = nil, subagentsApart: Bool)
    -> ConversationTabRoutes
  {
    var routes = routes(
      for: sessionID, in: ownerID, childrenApart: subagentsApart ? openInNewWindow : nil)
    // Settings › Default transcript view: Terminal shows the agent's TUI the first time the
    // session's chat shows in this window; after that the choice is the user's.
    let choice = groups.viewChoice(sessionID)
    routes.applyDefaultView = {
      guard choice.mode == nil else { return }
      choice.mode = TranscriptViewDefault.stored() == .terminal ? .terminal : .chat
    }
    return routes
  }
}
