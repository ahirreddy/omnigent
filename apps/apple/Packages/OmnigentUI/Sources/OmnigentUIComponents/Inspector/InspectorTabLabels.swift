/// The right panel's tabs and their labels with counts ("Changes (3)", "Agents (1/2)"), shared by
/// the panel's tab bar and the compact header menu that lists each tab.
struct InspectorTabLabels {
  let state: ConversationViewState
  let slots: WorkspaceSlots

  /// The tabs the panel shows, in order.
  var tabs: [InspectorTab] { InspectorTab.shown(slots) }

  /// The tab's title with its count, when it has one.
  func label(for tab: InspectorTab) -> String {
    let count: Int
    switch tab {
    case .changes:
      count = state.sections.reduce(into: 0) { total, section in
        if section.id.hasPrefix("files-") { total += section.details.count }
      }
    case .pullRequests:
      count = pullRequestCount
    case .agents:
      guard let group = SubagentGroup(state: state) else { return tab.title }
      let working = group.children.count { $0.status == .working }
      return "\(tab.title) (\(working)/\(group.children.count))"
    default: return tab.title
    }
    return count > 0 ? "\(tab.title) (\(count))" : tab.title
  }

  private var pullRequestCount: Int {
    if case .loaded(let pullRequests, _) = slots.pullRequests { return pullRequests.count }
    return slots.pullRequests == nil ? state.pullRequests.count : 0
  }
}
