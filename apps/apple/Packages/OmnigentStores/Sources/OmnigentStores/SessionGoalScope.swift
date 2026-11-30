public import OmnigentCoreFFI

/// Native goals belong to the terminal that reported them. Sparse legacy rows have no owner.
enum SessionGoalScope: Equatable {
  case unknown
  case unsupported
  case terminal(String)

  init(harness: String?, wrapper: String?) {
    if harness == nil && wrapper == nil {
      self = .unknown
      return
    }
    switch goalControl(wrapper: wrapper, harness: harness, agentName: nil, parentId: nil) {
    case .managed: self = .terminal("codex-native")
    case .command: self = .terminal("claude-native")
    case nil: self = .unsupported
    }
  }

  func accepts(_ source: String) -> Bool {
    self == .unknown || self == .terminal(source)
  }

  var source: String? {
    if case .terminal(let source) = self { return source }
    return nil
  }
}

extension SessionSummary {
  var goalScope: SessionGoalScope {
    .init(harness: configuration?.harness, wrapper: configuration?.wrapper)
  }

  /// The goal observation for the session's current terminal.
  public var currentGoalObservation: SessionGoalObservation? {
    goalObservation.flatMap { goalScope.accepts($0.source) ? $0 : nil }
  }
}
