import Foundation
import OmnigentUIComponents

// Settings › General › Links and Sessions: in-app links and sub-agents in their own window.
extension WindowTabs {
  enum LinkSource {
    case conversation(String)
    case tab(String)

    func conversationID(in store: TabStore) -> String? {
      switch self {
      case .conversation(let id): return id
      case .tab(let id):
        let content = store.tab(id)?.content
        return content?.conversationID ?? content?.sessionID
      }
    }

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

  /// Focuses a matching live page, or opens one beside the link's source.
  func openLinkBeside(_ url: URL, from source: LinkSource? = nil, in sessionID: String) {
    guard let browser else { return }
    let store = groups.group(sessionID)
    let sourceID = (source ?? .conversation(sessionID)).tabID(in: store) ?? store.selectedID
    let conversationID = source?.conversationID(in: store)
    let nestedSessionID = conversationID == sessionID ? nil : conversationID
    if let key = Self.webPageKey(url),
      let tab = store.tabs.first(where: {
        guard $0.browserLinkSessionID == nestedSessionID, case .browser(let id) = $0.content,
          let current = browser.reusableLinkURL(of: id)
        else { return false }
        return Self.webPageKey(current) == key
      })
    {
      store.select(tab.id)
      groups.show(.session(sessionID))
      return
    }
    let page = browser.makePage(url: url)
    let tab = store.open(
      .browser(browserID: page.id), placement: .endOfStrip, select: !supportsSplit,
      browserState: page.state, browserLinkSessionID: nestedSessionID)
    if supportsSplit {
      if store.tilingEnabled, let sourceID,
        store.layout?.keys.contains(sourceID) == true || store.splitState?.trailingID == sourceID
      {
        store.movePane(tab.id, beside: sourceID, edge: .right)
      } else {
        store.show(tab.id, in: .trailing)
      }
    }
    groups.show(.session(sessionID))
  }

  /// Normalizes the origin and path while retaining the entire query and fragment.
  private static func webPageKey(_ url: URL) -> String? {
    guard ExternalURLOpener.opensInApp(url),
      var parts = URLComponents(url: url.standardized, resolvingAgainstBaseURL: true),
      let host = parts.host, !host.isEmpty
    else { return nil }
    parts.scheme = parts.scheme?.lowercased()
    parts.host = host.lowercased()
    if (parts.scheme == "http" && parts.port == 80)
      || (parts.scheme == "https" && parts.port == 443)
    {
      parts.port = nil
    }
    if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
    return parts.string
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
