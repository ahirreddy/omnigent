import Foundation

/// The upstream relay's optional tools, parsed before touching a page.
nonisolated enum AdvancedBrowserAction: Sendable, Hashable {
  enum History: String {
    case back = "go_back"
    case forward = "go_forward"
    case reload
  }
  enum Tabs: Hashable, Sendable {
    case list
    case new(URL?)
    case select(String)
    case close(String?)
  }
  enum Direction: String {
    case upwards = "up"
    case down, left, right
  }

  case history(History)
  case tabs(Tabs)
  case click(AgentElementTarget, BrowserAgentButton, count: Int)
  case hover(AgentElementTarget)
  case drag(AgentElementTarget, AgentElementTarget)
  case scroll(AgentElementTarget?, Direction, amount: Int?)
  case press(BrowserAgentKey, BrowserAgentModifiers, AgentElementTarget?)
  case select(AgentElementTarget, values: [String])
  case check(AgentElementTarget, checked: Bool)

  typealias Args = AgentAction.Args
  typealias Parser = @Sendable (Args) throws(BrowserError) -> Self

  static func parse(action: String, args: Args) throws(BrowserError) -> Self? {
    if let history = History(rawValue: action) {
      try validate(args, allowed: [])
      return .history(history)
    }
    if action == "click" && (args["button"] != nil || args["double_click"] != nil) {
      try validate(args, allowed: AgentAction.targetKeys + ["button", "double_click"])
      let name = try AgentAction.string(args, "button", maxLength: 6, required: false) ?? "left"
      guard let button = BrowserAgentButton(rawValue: name) else {
        throw .agentActionFailed("button must be left, right or middle.")
      }
      return .click(
        try AgentAction.requiredTarget(args), button,
        count: try flag(args, "double_click", default: false) ? 2 : 1)
    }
    if action == "scroll", args["direction"] == nil && args["amount"] == nil { return nil }
    guard let entry = grammar[action] else { return nil }
    try validate(args, allowed: entry.0)
    return try entry.1(args)
  }

  private static let grammar: [String: ([String], Parser)] = [
    "tabs": (["action", "tab_id", "url"], tabsAction),
    "hover": (
      AgentAction.targetKeys,
      { args throws(BrowserError) in
        .hover(try AgentAction.requiredTarget(args))
      }
    ),
    "drag": (
      ["start_ref", "start_selector", "end_ref", "end_selector", "snapshot_id"], dragAction
    ),
    "scroll": (AgentAction.targetKeys + ["direction", "amount"], scrollAction),
    "press_key": (AgentAction.targetKeys + ["key"], keyAction),
    "select_option": (AgentAction.targetKeys + ["values"], selectAction),
    "check": (
      AgentAction.targetKeys + ["checked"],
      { args throws(BrowserError) in
        .check(
          try AgentAction.requiredTarget(args), checked: try flag(args, "checked", default: true))
      }
    ),
  ]

  private static func validate(_ args: Args, allowed: [String]) throws(BrowserError) {
    if let unknown = args.keys.sorted().first(where: { !allowed.contains($0) }) {
      throw .agentActionFailed("Unsupported browser action argument \(unknown).")
    }
  }

  private static func flag(_ args: Args, _ key: String, default fallback: Bool) throws(BrowserError)
    -> Bool
  {
    guard let value = args[key] else { return fallback }
    guard case .bool(let enabled) = value else {
      throw .agentActionFailed("\(key) must be a boolean.")
    }
    return enabled
  }

  private static func tabsAction(_ args: Args) throws(BrowserError) -> Self {
    let id = try AgentAction.string(args, "tab_id", maxLength: 256, required: false)
    switch args["action"]?.stringValue {
    case "list": return .tabs(.list)
    case "new": return .tabs(.new(args["url"] == nil ? nil : try AgentAction.url(args)))
    case "select":
      guard let id, !id.isEmpty else {
        throw .agentActionFailed("tab_id is required to select a tab.")
      }
      return .tabs(.select(id))
    case "close": return .tabs(.close(id))
    default: throw .agentActionFailed("action must be list, new, select or close.")
    }
  }

  private static func dragAction(_ args: Args) throws(BrowserError) -> Self {
    func target(_ prefix: String) throws(BrowserError) -> AgentElementTarget {
      var fields: Args = [:]
      fields["ref"] = args[prefix + "ref"]
      fields["selector"] = args[prefix + "selector"]
      fields["snapshot_id"] = args["snapshot_id"]
      return try AgentAction.requiredTarget(fields)
    }
    return .drag(try target("start_"), try target("end_"))
  }

  private static func keyAction(_ args: Args) throws(BrowserError) -> Self {
    let combo = try AgentAction.string(args, "key", maxLength: 64, required: true) ?? ""
    var parts = combo.components(separatedBy: "+")
    var keyName = parts.removeLast()
    if keyName.isEmpty && parts.last?.isEmpty == true {
      keyName = "+"
      parts.removeLast()
    }
    guard let key = BrowserAgentKey(name: keyName),
      let modifiers = BrowserAgentModifiers(names: parts)
    else {
      throw .agentActionFailed("Unknown key combination \(combo).")
    }
    return .press(key, modifiers, try AgentAction.target(args))
  }

  private static func scrollAction(_ args: Args) throws(BrowserError) -> Self {
    guard let raw = args["direction"]?.stringValue, let direction = Direction(rawValue: raw) else {
      throw .agentActionFailed("direction must be up, down, left or right.")
    }
    var amount: Int?
    if let value = args["amount"] {
      guard case .number(let pixels) = value, let exact = Int(exactly: pixels), exact > 0 else {
        throw .agentActionFailed("amount must be a positive integer.")
      }
      amount = exact
    }
    return .scroll(try AgentAction.target(args), direction, amount: amount)
  }

  private static func selectAction(_ args: Args) throws(BrowserError) -> Self {
    guard case .array(let items) = args["values"], (1...100).contains(items.count) else {
      throw .agentActionFailed("values must contain between 1 and 100 options.")
    }
    var values: [String] = []
    for item in items {
      guard case .string(let value) = item, value.count <= 4096 else {
        throw .agentActionFailed("Each option must be a string of at most 4096 characters.")
      }
      values.append(value)
    }
    return .select(try AgentAction.requiredTarget(args), values: values)
  }
}
