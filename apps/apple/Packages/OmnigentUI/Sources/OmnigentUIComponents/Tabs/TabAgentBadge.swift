extension TabAgentControl {
  var badgeSymbol: String {
    switch self {
    case .needsYou: "hand.raised.fill"
    case .user: "person.fill"
    case .active, .idle: "cursorarrow.rays"
    }
  }
}
