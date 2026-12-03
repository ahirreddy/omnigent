#if os(macOS)
  import Foundation

  /// The section order and project membership for the rows installed in one native table.
  @MainActor
  final class MacSidebarGroups {
    @MainActor final class Snapshot {
      let sections: [SidebarSections.Section]
      let projectIndex: SidebarFamilies.Index

      fileprivate init(_ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar) {
        projectIndex = SidebarFamilies.Index(state.list.sessions)
        // Project lookups follow server order. The displayed sections honor pointer-held order.
        sections = SidebarSections.sections(
          behavior.holding(state), calendar: calendar,
          index: behavior.heldOrder.isEmpty ? projectIndex : nil)
      }
    }

    private struct Inputs: Equatable {
      var sessions: [SessionSummary]
      var rowInfo: [String: SessionRowInfo]
      var projects: [SessionProject]
      var grouping: SessionGrouping
      var unread: Set<String>
      var calendar: Calendar?
      var day: Date?
      var order: SessionSort
      var pinnedOrder: SessionGroupSort
      var heldOrder: [String: Int]
      var locale: Locale?
    }

    private var previous: (inputs: Inputs, snapshot: Snapshot)?

    func snapshot(
      _ state: SidebarViewState, behavior: SidebarBehavior, calendar: Calendar = .current
    ) -> Snapshot {
      let grouping = state.display.groupBy
      let dateGroups = grouping == .created || grouping == .updated
      let pinnedOrder = state.sort(of: .pinned)
      let inputs = Inputs(
        sessions: state.list.sessions, rowInfo: state.rowInfo, projects: state.projects,
        grouping: grouping, unread: grouping == .status ? state.list.unreadIds : [],
        calendar: dateGroups ? calendar : nil,
        day: dateGroups ? calendar.startOfDay(for: state.list.now ?? Date()) : nil,
        order: state.display.sortBy, pinnedOrder: pinnedOrder, heldOrder: behavior.heldOrder,
        locale: grouping == .harness || pinnedOrder == .name ? .current : nil)
      if let previous, previous.inputs == inputs { return previous.snapshot }
      let snapshot = Snapshot(state, behavior: behavior, calendar: calendar)
      previous = (inputs, snapshot)
      return snapshot
    }
  }
#endif
