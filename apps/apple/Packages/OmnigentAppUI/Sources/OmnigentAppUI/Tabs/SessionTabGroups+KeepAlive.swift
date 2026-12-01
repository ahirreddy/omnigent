import Foundation
import OmnigentUIComponents

extension SessionTabGroups {
  /// A tab of any session, with its session.
  /// - Parameter id: The tab.
  /// - Returns: The session and the tab.
  public func tab(_ id: String) -> (sessionID: String, tab: AppTab)? {
    // A titlebar status reader for the shown group need only observe that group's tabs.
    let shownID = recentSessions.first
    if let shownID, let tab = groups[shownID]?.tab(id) { return (shownID, tab) }
    for (sessionID, group) in groups where sessionID != shownID {
      if let tab = group.tab(id) { return (sessionID, tab) }
    }
    return nil
  }

  func readingPlace(for tab: AppTab) -> TranscriptReadingPlace? {
    guard tab.content.conversationID != nil, let owner = tab.content.sessionID else { return nil }
    if let place = readingPlaces[owner]?[tab.id] { return place }
    let place = TranscriptReadingPlace()
    readingPlaces[owner, default: [:]][tab.id] = place
    return place
  }

  /// The tabs whose content stays built: the shown tab and the most recently shown chats and
  /// side chats of the live sessions (``liveSessionIDs``), this session's or another's, `limit`
  /// conversations at most. A split session shows two tabs, one in each pane. A shown tab of
  /// another kind takes no conversation's place, and under a session-less page they all stay
  /// hidden, ready for the way back.
  /// - Parameter limit: The most conversations to keep, a shown one included.
  /// - Returns: The tabs, in a stable order (by session, then strip order).
  public func keptAlive(limit: Int = TabStore.keptAliveLimit) -> [AppTab] {
    var places = KeptPlaces(conversations: limit)
    var kept: Set<String> = []
    var owners: Set<String> = []
    if let sessionID = currentSessionID, let group = groups[sessionID] {
      owners.insert(sessionID)
      for tab in group.shownTabs {
        kept.insert(tab.id)
        places.take(tab.content)
      }
    }
    if !places.isFull {
      let live = liveSessionIDs
      for recent in recentTabs {
        if places.isFull { break }
        guard !kept.contains(recent.id), live.contains(recent.sessionID),
          let tab = groups[recent.sessionID]?.tab(recent.id), places.take(tab.content)
        else { continue }
        owners.insert(recent.sessionID)
        kept.insert(tab.id)
      }
    }
    return owners.sorted().flatMap { sessionID in
      groups[sessionID]?.tabs.filter { kept.contains($0.id) } ?? []
    }
  }
}
