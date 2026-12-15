import OmnigentPlatform

// The compact (iPhone) header, as the web's mobile header: the title keeps its menu, which leads
// with Chat and Terminal and lists the right panel's tabs with their counts.

extension ConversationViewState {
  /// A sub-agent's parent session.
  var parentSessionID: String? {
    header.settings?.parentId.flatMap { $0.isEmpty || $0 == header.id ? nil : $0 }
  }

  /// The session a side chat was forked from.
  var sideChatSourceID: String? {
    header.settings?.sideChatSourceId.flatMap { $0.isEmpty || $0 == header.id ? nil : $0 }
  }
}

extension SessionChrome {
  /// Add Nested Agent (Option-Command-A) for the viewer's own top-level session that is not
  /// archived; `nil` disables it.
  public var addNestedAgentCommand: (@MainActor () -> Void)? {
    guard let summary = state.summary, let add = extras.sessionActions.addNestedAgent,
      !extras.menuContext.isShared, !summary.isArchived, state.parentSessionID == nil,
      state.sideChatSourceID == nil
    else { return nil }
    return { add(summary) }
  }
}

extension SessionViewMode {
  /// The mode's label.
  var title: String {
    switch self {
    case .chat: "Chat"
    case .terminal: "Terminal"
    }
  }

  /// The mode's SF Symbol.
  var systemImage: String {
    switch self {
    case .chat: "bubble.left.and.text.bubble.right"
    case .terminal: "apple.terminal"
    }
  }
}

/// Chat and Terminal at the top of the compact title menu, the current one checked.
struct CompactViewModeItems {
  @NativeValue var mode: SessionViewMode
  var entries: [TabMenuEntry] {
    SessionViewMode.allCases.map { choice in
      .action(
        .init(
          title: choice.title, symbol: choice == mode ? "checkmark" : choice.systemImage,
          identifier: "header-view-mode-\(choice.rawValue)"
        ) { mode = choice })
    }
  }
}

struct CompactPanelItems {
  let labels: InspectorTabLabels
  let show: (InspectorTab) -> Void

  var entries: [TabMenuEntry] {
    labels.tabs.map { tab in
      .action(
        .init(
          title: labels.label(for: tab), symbol: tab.systemImage,
          identifier: "header-panel-\(tab.rawValue)"
        ) { show(tab) })
    }
  }
}
