/// The same ordered rows feed the native Agents lists on all devices.
nonisolated enum AgentTreeListRow: Equatable, Identifiable, Sendable {
  case agent(AgentTreeNode)
  case error(String)
  case hint

  enum ID: Hashable, Sendable {
    case agent(String)
    case error
    case hint
  }

  var id: ID {
    switch self {
    case .agent(let node): .agent(node.id)
    case .error: .error
    case .hint: .hint
    }
  }

  var message: String? {
    switch self {
    case .error(let detail): "Couldn't refresh: \(detail)"
    case .hint: "Sub-agents this session starts appear here."
    case .agent: nil
    }
  }
}

extension AgentTreeState {
  func listRows(collapsed: Set<String>) -> [AgentTreeListRow] {
    var ids = Set<String>()
    var rows = visible(collapsed: collapsed).compactMap { node -> AgentTreeListRow? in
      ids.insert(node.id).inserted ? .agent(node) : nil
    }
    if let errorMessage { rows.insert(.error(errorMessage), at: 0) }
    if nodes.count == 1 { rows.append(.hint) }
    return rows
  }
}

extension AgentTreeNode {
  var canFold: Bool { depth > 0 && childCount > 0 }
  var rowIdentifier: String { depth == 0 ? "agents.main" : "agents.child-\(id)" }
  var routedModelHelp: String? { routedModel.map { "Smart routing picked \($0)" } }
  var costHelp: String? { costLabel.map { $0.hasPrefix("~") ? "Estimated cost" : "Cost" } }
  var accessibleCost: String? { costLabel.map { "\(costHelp ?? "Cost") \($0)" } }
  var showsActivitySpinner: Bool { activity == .working || (depth > 0 && activity == .launching) }

  var rowAccessibilityValue: String {
    [statusDetail, preview, routedModelHelp, accessibleCost].compactMap { $0 }.joined(
      separator: ", ")
  }

  func foldLabel(collapsed: Bool) -> String {
    collapsed ? "Expand sub-agents" : "Collapse sub-agents"
  }
}
