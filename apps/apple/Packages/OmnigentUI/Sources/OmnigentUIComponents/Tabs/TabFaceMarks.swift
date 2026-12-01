import SwiftUI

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

/// Running, needs-you, loading and terminal activity marks.
struct TabStatusMark: View {
  let status: TabStatus

  var body: some View {
    switch status {
    case .none:
      EmptyView()
    case .needsYou:
      Circle().fill(Theme.attention).frame(width: 7, height: 7)
        .accessibilityLabel("Needs you")
    case .unread:
      // Calm, not the pink "needs you": activity the user has not seen, cleared on focus.
      Circle().fill(Theme.unread).frame(width: 7, height: 7)
        .accessibilityLabel("Unread")
    case .failed:
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.caption2)
        .foregroundStyle(Theme.failure)
        .accessibilityLabel("Failed")
    case .running, .loading:
      ProgressView().controlSize(.mini)
        .accessibilityLabel(status.label ?? "")
    case .terminalActivity:
      LiveIndicator()
    case .exited:
      Image(systemName: "stop.circle")
        .font(.caption2)
        .foregroundStyle(.secondary)
        .accessibilityLabel("Exited")
    }
  }
}
