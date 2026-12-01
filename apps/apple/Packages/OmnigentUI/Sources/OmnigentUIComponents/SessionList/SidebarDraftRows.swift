/// The rows whose placement can depend on a draft mark in this sidebar snapshot.
nonisolated public struct SidebarDraftRows {
  private let index: SidebarFamilies.Index
  private let families: [String: [SessionSummary]]
  private let filters: SidebarSessionFilters
  private let projectIDs: [String: String]

  /// Builds a lookup when the current grouping or saved filter uses a session's status.
  public init?(_ state: SidebarViewState, filters: SidebarSessionFilters) {
    guard state.display.groupBy == .status || filters.status != nil else { return nil }
    index = SidebarFamilies.Index(state.list.sessions)
    self.filters = filters
    projectIDs = filters.projectIDs(in: state)
    var families: [String: [SessionSummary]] = [:]
    if state.display.groupBy == .status {
      for row in state.list.sessions where !index.pinnedIDs.contains(row.id) {
        if let family = row.family { families[family.id, default: []].append(row) }
      }
    }
    self.families = families
  }

  /// Whether the changed draft marks moved a visible row or changed its filter membership.
  public func moved(
    _ ids: Set<String>, from previous: SidebarViewState, to next: SidebarViewState
  ) -> Bool {
    var checkedFamilies = Set<String>()
    for id in ids {
      guard let row = index.loaded[id],
        SidebarSections.statusTitle(row, state: previous)
          != SidebarSections.statusTitle(row, state: next)
      else { continue }
      if filters.status != nil,
        filters.matches(row, in: previous, projectID: projectIDs[id])
          != filters.matches(row, in: next, projectID: projectIDs[id])
      {
        return true
      }
      guard next.display.groupBy == .status, !index.pinnedIDs.contains(id) else { continue }
      guard let family = row.family?.id, let members = families[family] else { return true }
      if checkedFamilies.insert(family).inserted,
        status(of: members, in: previous) != status(of: members, in: next)
      {
        return true
      }
    }
    return false
  }

  private func status(of members: [SessionSummary], in state: SidebarViewState) -> String? {
    let titles = Set(members.map { SidebarSections.statusTitle($0, state: state) })
    return SidebarSections.statusTitles.first(where: titles.contains)
  }
}
