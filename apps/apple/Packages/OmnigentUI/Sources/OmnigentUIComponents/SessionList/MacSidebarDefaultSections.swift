#if os(macOS)
  import Foundation

  /// Default grouping is independent of disclosure and selection. Keep the ordered sections
  /// and the project membership index together for each native sidebar.
  @MainActor
  final class MacSidebarDefaultSections {
    @MainActor final class Snapshot {
      let sections: [SidebarSections.Section]
      let projectIndex: SidebarFamilies.Index

      fileprivate init(_ state: SidebarViewState, behavior: SidebarBehavior) {
        projectIndex = SidebarFamilies.Index(state.list.sessions)
        // Project lookups follow server order. The displayed sections honor pointer-held order.
        sections = SidebarSections.sections(
          behavior.holding(state), index: behavior.heldOrder.isEmpty ? projectIndex : nil)
      }
    }

    private struct Inputs: Equatable {
      var sessions: [SessionSummary]
      var rowInfo: [String: SessionRowInfo]
      var projects: [SessionProject]
      var order: SessionSort
      var pinnedOrder: SessionGroupSort
      var heldOrder: [String: Int]
      var locale: Locale?
    }

    private var previous: (inputs: Inputs, snapshot: Snapshot)?

    func snapshot(_ state: SidebarViewState, behavior: SidebarBehavior) -> Snapshot {
      let pinnedOrder = state.sort(of: .pinned)
      let inputs = Inputs(
        sessions: state.list.sessions, rowInfo: state.rowInfo, projects: state.projects,
        order: state.display.sortBy, pinnedOrder: pinnedOrder, heldOrder: behavior.heldOrder,
        locale: pinnedOrder == .name ? .current : nil)
      if let previous, previous.inputs == inputs { return previous.snapshot }
      let snapshot = Snapshot(state, behavior: behavior)
      previous = (inputs, snapshot)
      return snapshot
    }
  }
#endif
