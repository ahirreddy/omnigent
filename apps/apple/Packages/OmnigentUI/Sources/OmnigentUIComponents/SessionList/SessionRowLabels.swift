import SwiftUI

struct SessionRowLabels: Equatable {
  struct Caption: Equatable {
    var text: String
    var symbol: String?
  }

  var title: String
  var unread: Bool
  var muted: Bool
  var goal: Caption?
  var metadata: Caption?
}

extension SessionRow {
  func nativeText(_ metadata: [Detail]) -> SessionRowLabels {
    let goal = info.goal.map {
      SessionRowLabels.Caption(text: "\($0.statusLabel) · \($0.objective)", symbol: $0.symbol)
    }
    let detail = metadata.map(\.value).joined(separator: " · ")
    let projectTitle = project.map { project in
      project.icon.map { "\($0) \(project.name)" } ?? project.name
    }
    let caption = [projectTitle, detail].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: " · ")
    return SessionRowLabels(
      title: session.title, unread: isUnread, muted: session.isMuted, goal: goal,
      metadata: caption.isEmpty
        ? nil
        : .init(
          text: caption, symbol: project != nil && project?.icon == nil ? "folder" : nil))
  }
}

enum SessionQuietIndicator {
  case disconnected, unread, draft, muted, age, none
}

extension SessionRow {
  var quietIndicator: SessionQuietIndicator {
    if info.isDisconnected { return .disconnected }
    if session.attention == .unread { return .unread }
    if info.hasDraft { return .draft }
    if session.isMuted { return .muted }
    return details.contains(.updated) ? .age : .none
  }

  @ViewBuilder var quietTrailing: some View {
    switch quietIndicator {
    case .disconnected:
      Image(systemName: "bolt.horizontal.circle")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(info.disconnectedLabel)
        .accessibilityLabel(info.disconnectedLabel)
    case .unread:
      Circle().fill(Theme.unread).frame(width: 6, height: 6)
        .help("Unread")
        .accessibilityLabel("Unread")
    case .draft:
      Image(systemName: "pencil")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("Draft")
        .accessibilityLabel("Draft")
    case .muted:
      Image(systemName: "bell.slash")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("Muted")
        .accessibilityLabel("Muted")
        .accessibilityIdentifier("session-row-muted-\(session.id)")
    case .age:
      // A quiet row is not drawn again, so its age follows the clock by itself.
      TimelineView(.periodic(from: .now, by: 60)) { context in
        Text(RelativeTime.short(session.updatedDate, now: now ?? context.date))
          .font(.caption)
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
    case .none: EmptyView()
    }
  }
}
