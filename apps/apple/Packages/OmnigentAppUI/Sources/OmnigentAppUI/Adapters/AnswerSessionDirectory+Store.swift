import OmnigentCoreFFI
import OmnigentStores
import OmnigentUIComponents

extension AnswerSessionDirectory {
  init(list: SessionListStore, current: String) {
    let eligible: @MainActor @Sendable (OmnigentCoreFFI.SessionSummary) -> AnswerSession? = { row in
      guard row.id != current, !row.id.hasPrefix("temp:"), !row.isArchived,
        row.configuration?.parentId == nil
      else {
        return nil
      }
      return AnswerSession(id: row.id, title: row.title)
    }
    self.init(
      loaded: {
        list.sessionsByID.values.sorted {
          $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
        }.compactMap(eligible)
      },
      search: { query in
        let page = try? await list.searchTitles(query, after: nil, limit: 50)
        return page?.sessions.compactMap(eligible) ?? []
      })
  }
}
