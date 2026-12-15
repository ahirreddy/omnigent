import Observation
public import OmnigentCoreFFI

/// Told after each change to a ``SessionListStore``'s rows, attention, read marks or drafts.
public protocol SessionListFollower: AnyObject {
  /// The list changed; its values are already the new ones.
  /// - Parameter list: The list.
  func sessionListChanged(_ list: SessionListStore)
  /// Only the draft marks for these sessions changed.
  /// - Parameters:
  ///   - list: The updated list.
  ///   - ids: Sessions that gained or lost a draft.
  func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>)
}

extension SessionListFollower {
  /// Forwards draft changes to followers that refresh the whole list.
  public func sessionDraftsChanged(_ list: SessionListStore, ids: Set<String>) {
    sessionListChanged(list)
  }
}

/// A follower the list does not keep alive.
struct WeakSessionListFollower {
  weak var follower: (any SessionListFollower)?
}

/// A ``SessionListStore``'s rows and marks at one moment.
public struct SessionListContents: Equatable, Sendable {
  /// The sessions matching the search and filter, in display order.
  public var visible: [SessionSummary]
  /// Each known session's attention, by id.
  public var attention: [String: SessionAttention]
  /// Totals across every known session.
  public var totals: AttentionTotals
  /// Sessions with activity the user has not seen.
  public var unreadIDs: Set<String>
  /// Sessions whose composer holds an unsent draft.
  public var draftSessionIDs: Set<String>
}

extension SessionListStore {
  /// The sessions whose summary, attention or marks a change altered.
  struct ChangedSessions {
    var summaries: [String] = []
    var withoutActivity: [String] = []
    var membership: [String] = []
    var attention: [String] = []
    var marks: [KeyPath<SessionListStore, Bool>] = []

    mutating func record(_ id: String, from previous: SessionSummary?, to row: SessionSummary?) {
      summaries.append(id)
      if row?.withoutActivity != previous?.withoutActivity { withoutActivity.append(id) }
      if row?.isArchived != previous?.isArchived { membership.append(id) }
    }

    func updateMembership(_ archivedByID: inout [String: Bool], from rows: [String: SessionSummary])
    {
      for id in membership { archivedByID[id] = rows[id]?.isArchived }
    }

    func notifying(_ list: SessionListStore, registrar: ObservationRegistrar, _ change: () -> Void)
    {
      let summaryKeys: [KeyPath<SessionListStore, SessionSummary?>] =
        summaries.map { \.[summaryOf: $0] }
        + withoutActivity.map { \.[withoutActivityOf: $0] }
      let attentionKeys: [KeyPath<SessionListStore, SessionAttention?>] =
        attention.map { \.[attentionOf: $0] }
      for keyPath in summaryKeys { registrar.willSet(list, keyPath: keyPath) }
      for keyPath in attentionKeys { registrar.willSet(list, keyPath: keyPath) }
      for keyPath in marks { registrar.willSet(list, keyPath: keyPath) }
      change()
      for keyPath in summaryKeys { registrar.didSet(list, keyPath: keyPath) }
      for keyPath in attentionKeys { registrar.didSet(list, keyPath: keyPath) }
      for keyPath in marks { registrar.didSet(list, keyPath: keyPath) }
    }
  }

  /// Tells `follower` after each change, for a reader that decides for itself what a change
  /// means to it. The list holds it weakly.
  /// - Parameter follower: Who to tell.
  public func follow(_ follower: any SessionListFollower) {
    followers.removeAll { $0.follower == nil || $0.follower === follower }
    followers.append(WeakSessionListFollower(follower: follower))
  }

  func tellFollowers(_ notify: (any SessionListFollower) -> Void) {
    for entry in followers {
      if let follower = entry.follower { notify(follower) }
    }
  }
}
