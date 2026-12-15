import Foundation

extension TitlebarTrailingItems {
  /// The conversation screen's trailing toolbar items, in button widths: Agent info, the
  /// session menu, Share and the right-panel toggle, and a width for the gaps and margins of
  /// the glass group that holds them.
  static func count(
    _ state: ConversationViewState, hasShare: Bool, tabsInTitlebar: Bool, isRegular: Bool
  ) -> Int {
    var items = 2
    if let info = state.agentInfo, !(info.tools.isEmpty && info.policies.isEmpty) { items += 1 }
    if tabsInTitlebar { items += 1 }
    if hasShare, isRegular { items += 1 }
    #if os(macOS)
      if state.sandbox != nil { items += 1 }
      if let browser = state.browserTarget { items += BrowserTargetChip.width(browser.choice) }
    #endif
    return items + presence(state, isRegular: isRegular)
  }

  /// The Chat / Terminal switch leading the trailing items (82 points and the gap beside it),
  /// in button widths.
  static let viewSwitch = 3
}
