import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The native cells on both platforms consume the same row data and actions.
@MainActor
struct SessionRow {
  let session: SessionSummary
  let info: SessionRowInfo
  let isUnread: Bool
  let attention: Int
  let details: Set<SessionRowDetail>
  var project: SessionProject?
  /// Whether the harness's mark leads the row, and in which colors (``isActive(_:info:)``).
  var harnessIcon = HarnessIconStyle.hidden
  /// The time the row's age is counted from; `nil` follows the clock.
  let now: Date?
  let menu: SessionRowMenu
  var creatorLookup: SessionCreatorLookup?
  /// Selecting sessions: the row shows a check mark instead of its hover buttons.
  var isSelecting = false
  /// Checked while selecting sessions.
  var isChecked = false
  /// The title being edited in place, after a double-click.
  var inlineRename: InlineRename?
  /// Starts editing the title in place; `nil` when it cannot be renamed here.
  /// Double-tap on iOS. On the Mac a tap gesture here would take the row's click from the list,
  /// so the list starts the rename (`SidebarView.renameOnDoubleClick`).
  var beginInlineRename: (() -> Void)?
  /// How it sits in its session family: a head's chevron fills its gutter, a nested row sits a
  /// step in.
  var family = SessionRowFamily.standalone
  /// Its tooltip's family line: "Nested sessions: 2" or "Nested in: Lead".
  var familyDetail: String?
  var standaloneSelection = false

  /// The component catalog renders a single row without a list or a live subscription.
  var standaloneSource: SidebarSessionSource {
    SidebarSessionSource(
      selected: standaloneSelection, drag: .init(id: session.id, payload: nil, joinsNest: false),
      snapshot: SidebarRowContent(session: session), row: { _ in self }, drop: { _, _ in false })
  }

  /// Whether the session is alive for its harness mark: a turn runs or waits on the user, or its
  /// sandbox is launching or up. An archived session never is.
  static func isActive(_ session: SessionSummary, info: SessionRowInfo) -> Bool {
    guard !session.isArchived else { return false }
    switch session.attention {
    case .needsYou, .working: return true
    case .failed, .unread, .idle: return info.hasLiveSandbox
    }
  }

  typealias Detail = (kind: SessionRowDetail, value: String)

  var visibleDetails: [Detail] {
    let fields: [(SessionRowDetail, String?)] = [
      (.environment, info.environment), (.repo, info.repo), (.branch, info.branch),
    ]
    return fields.compactMap { kind, value in
      guard details.contains(kind), let value, !value.isEmpty else { return nil }
      return (kind, value)
    }
  }

}

/// A title edited in place: Return or leaving the field saves it, Escape cancels.
struct InlineRename {
  /// The text being edited.
  let text: NativeValue<String>
  /// Saves the trimmed title (nothing for an empty or unchanged one).
  let commit: () -> Void
  /// Abandons the edit.
  let cancel: () -> Void
}

#if os(macOS)
  extension SessionRow: NativeControlConfiguration {
    typealias Coordinator = Void
    typealias Control = MacSidebarSessionCell
    func makeControl(context: Context) -> MacSidebarSessionCell {
      MacSidebarSessionCell()
    }

    func refresh(_ cell: MacSidebarSessionCell, context: Context) {
      cell.show(standaloneSource, id: .session(session.id), environment: context.environment)
    }

    func measure(
      _ proposal: ControlSizeLimit, control cell: MacSidebarSessionCell, context: Context
    )
      -> CGSize?
    {
      let height = cell.face.intrinsicContentSize.height
      let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? cell.fittingSize.width
      return CGSize(width: width, height: height)
    }
  }
#endif

/// The pink "Needs you" capsule, with the request count when there is more than one.
struct NeedsYouCapsule {
  static let title: LocalizedStringResource = "Needs you"
  static let verticalPadding: CGFloat = 1.5
  let requests: Int
  /// Shows its own tooltip. Inside a button, the button shows ``help(requests:)`` instead: on the
  /// Mac a tooltip takes the clicks on what it covers.
  var showsHelp = true

  /// The tooltip.
  static func help(requests: Int) -> String {
    requests > 1 ? "\(requests) requests need your response" : "Needs your response"
  }

  func makeView(in context: NativeViewContext = .init()) -> NativeView {
    SidebarMarkerView(marker: .needsYou(requests: requests), isInButton: !showsHelp).makeView(
      in: context)
  }
}

/// The web's short relative time: `now`, `5m`, `3h`, `2d`, `1w`, `2mo`, `1y`.
nonisolated enum RelativeTime {
  static func short(_ date: Date, now: Date) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    let minutes = Int(seconds / 60)
    let hours = minutes / 60
    let days = hours / 24
    switch true {
    case minutes < 1: return "now"
    case hours < 1: return "\(minutes)m"
    case days < 1: return "\(hours)h"
    case days < 7: return "\(days)d"
    case days < 30: return "\(days / 7)w"
    case days < 365: return "\(max(1, days / 30))mo"
    default: return "\(days / 365)y"
    }
  }
}

// MARK: - SessionRow+Accessibility

struct SessionRowAccessibilityText {
  let summary: String
  let updated: Date

  func label(at date: Date) -> String {
    "\(summary), updated \(RelativeTime.short(updated, now: date)) ago"
  }
}

extension SessionRow {
  func accessibilityText(for metadata: [Detail]) -> String {
    accessibilityDescription(for: metadata).label(at: now ?? Date())
  }

  func accessibilityDescription(for metadata: [Detail]) -> SessionRowAccessibilityText {
    var parts = [session.title]
    if let project { parts.append(project.name) }
    let status = accessibilityStatus
    if let status { parts.append(status) }
    if isUnread, status != SessionAttentionState.unread.label {
      parts.append(SessionAttentionState.unread.label)
    }
    if let goal = info.goal { parts.append(goal.detail) }
    if info.isDisconnected { parts.append(info.disconnectedLabel) }
    if session.isPinned { parts.append("Pinned") }
    if session.isMuted { parts.append("Muted") }
    if info.isShared { parts.append("Shared") }
    parts.append(contentsOf: metadata.map { "\($0.kind.title) \($0.value)" })
    return .init(summary: parts.joined(separator: ", "), updated: session.updatedDate)
  }

  var activityMarker: SidebarMarker? {
    SidebarMarker.activity(
      session.attention, backgroundOnly: info.backgroundOnly, unread: isUnread, requests: attention)
  }

  func help(for marker: SidebarMarker) -> String {
    switch marker {
    case .needsYou(let count): NeedsYouCapsule.help(requests: count)
    case .failed: session.failureMessage.map { "Failed: \($0)" } ?? marker.accessibilityText
    default: marker.accessibilityText
    }
  }

  private var accessibilityStatus: String? {
    if let marker = activityMarker { return marker.accessibilityText }
    if session.attention == .unread { return SessionAttentionState.unread.label }
    return info.hasDraft && !info.isDisconnected ? "Draft" : nil
  }
}

// MARK: - SessionRowLabels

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
}

// MARK: - SessionCreatorTooltip

/// Reads metadata through the active connection, scoped to this account’s current access.
public struct SessionCreatorLookup {
  let owner: ObjectIdentifier
  let read: @MainActor (String) async -> String?

  /// Creates a reader that is invalidated when the connection replaces its store.
  public init(owner: AnyObject, read: @escaping @MainActor (String) async -> String?) {
    self.owner = ObjectIdentifier(owner)
    self.read = read
  }
}

extension SessionCreatorLookup {
  struct Request: Equatable {
    let owner: ObjectIdentifier
    let session: String
    let creator: String
  }

  func request(for session: String, creator: String?, hovered: Bool) -> Request? {
    guard hovered, let creator else { return nil }
    return Request(owner: owner, session: session, creator: creator)
  }

  @MainActor func title(afterHover request: Request) async -> String? {
    do { try await Task.sleep(for: .milliseconds(200)) } catch { return nil }
    return await read(request.creator)
  }
}
