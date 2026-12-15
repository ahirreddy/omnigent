import Observation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The web sidebar's behavior beyond its saved choices: every section opens while searching
/// (the user can still collapse one for that search), and rows hold still while the pointer is
/// over the list, so a session that updates doesn't jump out from under it.
@MainActor
@Observable
final class SidebarBehavior {
  /// Sections collapsed during the current search; the others are open while it lasts.
  var searchCollapsed: Set<String> = []
  /// Each session's position when the pointer entered the list; empty while it is outside.
  private(set) var heldOrder: [String: Int] = [:]

  /// The pointer entered or left the list.
  /// - Parameters:
  ///   - inside: Whether it is over the list now.
  ///   - sessions: The order to hold.
  func pointer(inside: Bool, sessions: [SessionSummary]) {
    if inside {
      guard heldOrder.isEmpty else { return }
      var order: [String: Int] = [:]
      for (index, session) in sessions.enumerated() where order[session.id] == nil {
        order[session.id] = index
      }
      heldOrder = order
    } else if !heldOrder.isEmpty {
      heldOrder = [:]
    }
  }

  /// `state` with its sessions in the held order, if any.
  func holding(_ state: SidebarViewState) -> SidebarViewState {
    guard !heldOrder.isEmpty else { return state }
    var state = state
    state.list.sessions = Self.holding(state.list.sessions, order: heldOrder)
    return state
  }

  /// Pins keep the core's order (they move only when dragged); the other sessions keep their
  /// held positions, and sessions that arrived since go first.
  nonisolated static func holding(_ sessions: [SessionSummary], order: [String: Int])
    -> [SessionSummary]
  {
    let pinned = sessions.filter(\.isPinned)
    let rest = sessions.filter { !$0.isPinned }.enumerated().sorted { left, right in
      let leftHeld = order[left.element.id] ?? -1
      let rightHeld = order[right.element.id] ?? -1
      return leftHeld != rightHeld ? leftHeld < rightHeld : left.offset < right.offset
    }
    return pinned + rest.map(\.element)
  }

  /// A loaded session became pinned. Discovering an existing pin during a list load keeps
  /// the user's disclosure choice.
  nonisolated static func addsPin(_ old: [SessionSummary], _ new: [SessionSummary]) -> Bool {
    guard !old.isEmpty else { return false }
    let previous = SidebarFamilies.Index(old)
    return SidebarFamilies.pinnedIDs(new).contains {
      previous.loaded[$0] != nil && !previous.pinnedIDs.contains($0)
    }
  }
}

/// The strongest state among a collapsed section's or folder's hidden rows, shown on its header
/// as the row itself would show it (the web's `projectMarkerState`).
nonisolated enum SidebarMarker: Hashable {
  case needsYou(requests: Int)
  case working
  case background
  case failed
  case disconnected
  case sandboxOff
  case unread

  static let disconnectedSymbol = "bolt.horizontal.circle"

  @MainActor
  func disconnectedTint(contrast: InterfaceContrast) -> NativeColor {
    let quiet = self == .sandboxOff && contrast != .increased
    #if os(macOS)
      return quiet ? .tertiaryLabelColor : .secondaryLabelColor
    #else
      return quiet ? .tertiaryLabel : .secondaryLabel
    #endif
  }

  static func work(backgroundOnly: Bool, unread: Bool) -> Self {
    guard backgroundOnly else { return .working }
    return unread ? .unread : .background
  }

  static func activity(
    _ state: SessionAttentionState, backgroundOnly: Bool, unread: Bool, requests: Int
  ) -> Self? {
    switch state {
    case .needsYou: .needsYou(requests: requests)
    case .failed: .failed
    case .working: .work(backgroundOnly: backgroundOnly, unread: unread)
    case .idle, .unread: nil
    }
  }

  /// The marker for `rows`, or `nil` when none has anything to show.
  static func strongest(_ rows: some Sequence<SidebarRowContent>) -> Self? {
    var totals = SidebarMarkerTotals()
    for row in rows { totals.add(hidden(row), count: 1) }
    return totals.strongest
  }

  /// What the marker says to VoiceOver.
  var accessibilityText: String {
    switch self {
    case .needsYou(let requests): requests > 1 ? "Needs you, \(requests) requests" : "Needs you"
    case .working: "Running"
    case .background: "Working in the background"
    case .failed: "Failed"
    case .disconnected, .sandboxOff: "Disconnected"
    case .unread: "Unread"
    }
  }
}

/// The marker of a collapsed section's or folder's hidden rows. It reads those rows as they are
/// now, so a hidden session's change draws the marker and not the list.
@MainActor
struct SidebarHiddenMarker {
  let sessions: [SessionSummary]
  let state: SidebarViewState
  let live: SidebarLive?

  var marker: SidebarMarker? {
    SidebarMarker.strongest(sessions.map { live?.row($0.id, false) ?? state.rowContent($0) })
  }
}

extension SidebarRowContent {
  func current(live: SidebarLive?, showsDraft: Bool) -> Self {
    var row = live?.row(session.id, showsDraft) ?? self
    row.info.hasDraft = row.info.hasDraft && showsDraft
    return row
  }
}

/// A ``SidebarMarker`` drawn as a row draws the same state.
struct SidebarMarkerView: NativeControlConfiguration {
  typealias Coordinator = Void
  let marker: SidebarMarker
  /// Inside a button: no tooltip of its own, and running drawn as a symbol, since a progress
  /// control would stand in for the button in accessibility.
  var isInButton = false

  #if os(macOS)
    typealias Control = MacSidebarSessionActivity

    func makeControl(context: Context) -> Control { Control() }

    func refresh(_ control: Control, context: Context) {
      let label = marker.accessibilityText
      var help = label
      if case .needsYou(let requests) = marker { help = NeedsYouCapsule.help(requests: requests) }
      control.show(marker, appearance: .init(marker, in: context.environment), help: help)
      if isInButton { control.toolTip = nil }
      control.setAccessibilityElement(!isInButton)
      control.setAccessibilityRole(.image)
      control.setAccessibilityLabel(label)
    }

    func measure(_ limit: ControlSizeLimit, control: Control, context: Context) -> CGSize? {
      control.idealSize
    }
  #else
    typealias Control = MobileSessionIndicatorView

    func makeControl(context: Context) -> Control { Control() }

    func refresh(_ control: Control, context: Context) {
      let environment = context.environment
      control.show(
        .init(marker: marker, in: environment), caption: environment.font(.caption1),
        small: environment.font(.caption2), bold: environment.legibilityWeight == .bold)
      control.isAccessibilityElement = !isInButton
      control.accessibilityLabel = marker.accessibilityText
    }
  #endif
}
