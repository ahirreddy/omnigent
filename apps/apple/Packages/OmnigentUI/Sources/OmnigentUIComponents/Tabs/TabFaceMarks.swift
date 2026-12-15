extension TabStatus {
  var pinnedDotColor: ThemeColor? {
    switch self {
    case .needsYou: Theme.attention
    case .unread: Theme.unread
    case .failed: Theme.failure
    case .running, .loading, .terminalActivity: Theme.running
    case .none, .exited: nil
    }
  }
}

struct TabFaceMarks: Equatable {
  let audio: Bool
  let status: TabStatus
  let close: Bool

  init(tab: TabItemState, selected: Bool, hovered: Bool) {
    close = !tab.isPinned && tab.isClosable && (selected || hovered)
    status = !tab.isPinned && (selected || !close) ? tab.status : .none
    audio = !tab.isPinned && tab.isPlayingAudio && (selected || (!close && status == .none))
  }
}
