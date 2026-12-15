import OmnigentPlatform

/// A group's sort choices as a picker: a submenu in a menu, with a checkmark on the current one.
struct GroupSortPicker {
  var title = "Sort sessions by"
  let sort: SessionGroupSort
  let set: @MainActor (SessionGroupSort) -> Void

  var selection: NativeValue<SessionGroupSort> {
    NativeValue(get: { sort }, set: { if $0 != sort { set($0) } })
  }

}

/// A Move submenu (up, down, top, bottom) for one of `items`; a move that would leave it where
/// it is shows disabled.
struct MoveMenu<Item: Identifiable> {
  var title = "Move"
  /// The items in order, read when the menu opens.
  let items: () -> [Item]
  let id: Item.ID
  let save: @MainActor ([Item]) -> Void

}

/// A session row's place among its group's rows (Pinned, or a project), for its Reorder menu.
struct SessionRowMove {
  /// The group's rows top to bottom.
  let rows: () -> [SessionSummary]
  /// Saves the rows in a new order.
  let save: @MainActor ([SessionSummary]) -> Void
}

/// One group's sort as the menu bar offers it.
nonisolated struct GroupSortChoice: Hashable, Identifiable {
  let group: SessionGroup
  /// The project's name; Pinned needs none.
  let title: String
  let sort: SessionGroupSort

  var id: SessionGroup { group }

  /// The groups `state` shows: Pinned while something is pinned, then each project.
  static func choices(_ state: SidebarViewState) -> [Self] {
    let pinned = Self(group: .pinned, title: "Pinned", sort: state.sort(of: .pinned))
    return (state.pinnedCount > 0 ? [pinned] : [])
      + state.projects.map { project in
        let group = SessionGroup.project(project.id)
        return Self(group: group, title: project.name, sort: state.sort(of: group))
      }
  }
}
