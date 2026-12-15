import Foundation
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
