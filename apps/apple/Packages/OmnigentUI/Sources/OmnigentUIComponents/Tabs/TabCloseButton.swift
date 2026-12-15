enum TabCloseButton {
  static let help = "Close tab (Command-W)"
  static func label(_ title: String) -> String { "Close \(title)" }
  static func identifier(_ id: String) -> String { "tab-close-\(id)" }

}
