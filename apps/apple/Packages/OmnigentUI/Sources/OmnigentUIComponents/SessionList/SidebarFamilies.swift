import Foundation

/// Session families (nested agents) as the sidebar lists them, as the web's `sessionFamilies.ts`:
/// a family stays together where its best-ranked member stands, its head first and the rest
/// nested under it.
nonisolated enum SidebarFamilies {
  /// How a grouped view keeps a family in one group.
  enum GroupRule: Hashable {
    /// The group of the family's head (Created, Harness).
    case head
    /// The group of its first member in the list's order (Updated).
    case first
    /// The earliest of its members' groups in this order (Status).
    case earliest(order: [String])
  }

  /// Each family's loaded members by family id, head first: the representative when it is
  /// loaded, then oldest first, the original source session, and id.
  static func groups(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64
  ) -> [String: [SessionSummary]] {
    var families: [String: [SessionSummary]] = [:]
    for session in sessions {
      if let family = session.family { families[family.id, default: []].append(session) }
    }
    return families.mapValues { members in
      members.sorted { leads($0, $1, createdAt: createdAt) }
    }
  }

  /// Whether `member` stands before `other` in their family.
  private static func leads(
    _ member: SessionSummary, _ other: SessionSummary, createdAt: (SessionSummary) -> Int64
  ) -> Bool {
    let isRepresentative = { (session: SessionSummary) in
      session.family?.representativeID == session.id
    }
    if isRepresentative(member) != isRepresentative(other) { return isRepresentative(member) }
    if createdAt(member) != createdAt(other) { return createdAt(member) < createdAt(other) }
    let isSource = { (session: SessionSummary) in session.family?.id == session.id }
    if isSource(member) != isSource(other) { return isSource(member) }
    return member.id < other.id
  }

  /// `sessions`, in the list's order, with each family gathered where its first member stands,
  /// head first.
  static func ordered(
    _ sessions: [SessionSummary], createdAt: (SessionSummary) -> Int64
  ) -> [SessionSummary] {
    let families = groups(sessions, createdAt: createdAt)
    var listed = Set<String>(minimumCapacity: sessions.count)
    var result: [SessionSummary] = []
    result.reserveCapacity(sessions.count)
    for session in sessions {
      if let family = session.family, let members = families[family.id] {
        guard !listed.contains(session.id) else { continue }
        for member in members where listed.insert(member.id).inserted {
          result.append(member)
        }
      } else if listed.insert(session.id).inserted {
        result.append(session)
      }
    }
    return result
  }

  /// The nests `session` can join, in the list's order: one row of each other family the viewer
  /// owns and hasn't archived, its representative when loaded (the web's `NestPickerMenu`).
  static func nestDestinations(
    for session: SessionSummary, among sessions: [SessionSummary], isShared: (String) -> Bool
  ) -> [SessionSummary] {
    var destinations: [SessionSummary] = []
    var indexes: [String: Int] = [:]
    for row in sessions {
      guard let family = row.family, family.id != session.family?.id, row.id != session.id,
        !row.isArchived, !isShared(row.id)
      else { continue }
      if let index = indexes[family.id] {
        if family.representativeID == row.id { destinations[index] = row }
      } else {
        indexes[family.id] = destinations.count
        destinations.append(row)
      }
    }
    return destinations
  }

  /// The rows of a family-ordered list that show: a collapsed family keeps its head (its first
  /// row) and hides the rest.
  static func visible(
    _ rows: some Sequence<SessionSummary>, isCollapsed: (String) -> Bool
  ) -> [SessionSummary] {
    var heads = Set<String>()
    return rows.filter { row in
      guard let family = row.family else { return true }
      return heads.insert(family.id).inserted || !isCollapsed(family.id)
    }
  }

  /// Share the snapshot's storage. Only the first position of each session needs indexing.
  struct LoadedSessions {
    private let sessions: [SessionSummary]
    private let positions: [String: Int]

    init(_ sessions: [SessionSummary]) {
      self.sessions = sessions
      positions = Dictionary(
        sessions.indices.lazy.map { (sessions[$0].id, $0) },
        uniquingKeysWith: { first, _ in first })
    }

    subscript(id: String) -> SessionSummary? {
      positions[id].map { sessions[$0] }
    }
  }

  /// One lookup for all the project folders drawn from the same list snapshot.
  struct Index {
    let loaded: LoadedSessions
    let pinnedIDs: Set<String>

    init(_ sessions: [SessionSummary]) {
      let loaded = LoadedSessions(sessions)
      self.loaded = loaded
      pinnedIDs = Set(sessions.lazy.filter { isShownPinned($0, loaded: loaded) }.map(\.id))
    }
  }

  /// The sessions shown pinned, by the core's `session_shows_pinned`: a nested member follows its
  /// loaded representative, else its family's pin, so a legacy pin of its own never pulls it out
  /// of its family; any other session shows its own pin.
  static func pinnedIDs(_ sessions: [SessionSummary]) -> Set<String> {
    Index(sessions).pinnedIDs
  }

  private static func isShownPinned(
    _ session: SessionSummary, loaded: LoadedSessions
  ) -> Bool {
    guard session.isNestedMember else { return session.isPinned }
    let representative = session.nestedUnder.flatMap { loaded[$0] }
    return representative?.isPinned ?? (session.family?.isPinned == true)
  }

  /// Each session's group by id, with every family moved into one group by `rule`.
  static func groupTitles(
    _ sessions: [SessionSummary], rule: GroupRule, createdAt: (SessionSummary) -> Int64,
    title: (SessionSummary) -> String
  ) -> [String: String] {
    let families = groups(sessions, createdAt: createdAt)
    var chosen: [String: String] = [:]
    for session in sessions {
      guard let familyID = session.family?.id else { continue }
      let candidate = title(session)
      switch rule {
      case .head:
        if chosen[familyID] == nil { chosen[familyID] = families[familyID]?.first.map(title) }
      case .first:
        if chosen[familyID] == nil { chosen[familyID] = candidate }
      case .earliest(let order):
        let rank = { (group: String) in order.firstIndex(of: group) ?? order.count }
        if chosen[familyID].map({ rank($0) > rank(candidate) }) ?? true {
          chosen[familyID] = candidate
        }
      }
    }
    return Dictionary(
      sessions.map { ($0.id, $0.family.flatMap { chosen[$0.id] } ?? title($0)) },
      uniquingKeysWith: { first, _ in first })
  }

  /// Whether `selected` can move together (the core's `sessions_can_move_together`): each
  /// nested member's representative is among them, since only that moves its family.
  static func canMoveTogether(_ selected: [SessionSummary]) -> Bool {
    let ids = Set(selected.map(\.id))
    return selected.allSatisfy { session in session.nestedUnder.map(ids.contains) ?? true }
  }
}

/// Pinned and each project have separate disclosures. A list family's choice follows it
/// between group headings as its activity, status or date changes.
nonisolated public struct SidebarFamilyScope: Hashable, Sendable {
  private let name: String

  /// A list section's scope.
  /// - Parameter title: The section's title.
  /// - Returns: The scope.
  public static func section(_ title: String) -> Self {
    Self(name: title == "Pinned" ? "section:Pinned" : "section:Sessions")
  }

  /// Restores a saved disclosure, including older entries keyed by a changing group heading.
  /// - Parameter key: A saved section or project disclosure.
  /// - Returns: The key used by the current sidebar.
  public static func restoredKey(_ key: String) -> String {
    let prefix = "section:"
    guard key.hasPrefix(prefix), let separator = key.firstIndex(of: "\n") else { return key }
    let title = key[..<separator].dropFirst(prefix.count)
    return section(String(title)).key(family: String(key[key.index(after: separator)...]))
  }

  /// A project folder's scope.
  /// - Parameter id: The folder's id.
  /// - Returns: The scope.
  public static func project(_ id: String) -> Self { Self(name: "project:\(id)") }

  /// The key ``SidebarViewState/collapsedFamilies`` holds for a family collapsed here.
  /// - Parameter family: The family's id.
  /// - Returns: The key.
  public func key(family: String) -> String { "\(name)\n\(family)" }
}

nonisolated extension SidebarViewState {
  /// Whether `family` is collapsed in `scope`.
  func isFamilyCollapsed(_ family: String, in scope: SidebarFamilyScope) -> Bool {
    collapsedFamilies.contains(scope.key(family: family))
  }

  /// When a session was created, Unix seconds; its last update when unknown.
  func createdAt(_ session: SessionSummary) -> Int64 {
    rowInfo[session.id]?.createdAt ?? session.updatedAt
  }

  /// `rows`, family-ordered, as `scope` shows them with its collapsed families.
  func visibleRows(_ rows: some Sequence<SessionSummary>, in scope: SidebarFamilyScope)
    -> [SessionSummary]
  {
    SidebarFamilies.visible(rows) { isFamilyCollapsed($0, in: scope) }
  }
}

nonisolated extension SidebarSections {
  /// A group's reorder units top to bottom: each family's head and every other row.
  static func units(of group: SessionGroup, in state: SidebarViewState) -> [SessionSummary] {
    var seen = Set<String>()
    return rows(of: group, in: state).filter { seen.insert($0.orderKey).inserted }
  }

  /// What a group's saved order holds for `rows`: Pinned's pin order its pins (a nested head's
  /// pin is its representative's), a project's order each family by its id.
  static func orderIDs(_ rows: [SessionSummary], in group: SessionGroup) -> [String] {
    switch group {
    case .pinned: rows.filter { !$0.isNestedMember }.map(\.id)
    case .project: rows.map(\.orderKey)
    }
  }
}
