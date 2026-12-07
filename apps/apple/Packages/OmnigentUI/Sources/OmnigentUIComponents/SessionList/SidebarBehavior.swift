import Observation
import SwiftUI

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
  func disconnectedTint(contrast: ColorSchemeContrast) -> Color {
    let quiet = self == .sandboxOff && contrast != .increased
    #if os(macOS)
      return Color(nsColor: quiet ? .tertiaryLabelColor : .secondaryLabelColor)
    #else
      return Color(uiColor: quiet ? .tertiaryLabel : .secondaryLabel)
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
struct SidebarHiddenMarker: View {
  let sessions: [SessionSummary]
  let state: SidebarViewState
  let live: SidebarLive?
  /// Drawn only, inside a button that takes its clicks and shows ``help`` and
  /// ``accessibilityText`` itself.
  var isInButton = false

  var body: some View {
    if let marker {
      if isInButton {
        SidebarMarkerView(marker: marker, isInButton: true)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      } else {
        SidebarMarkerView(marker: marker)
      }
    }
  }

  /// The marker's tooltip, for a button the marker sits in.
  var help: String? {
    guard case .needsYou(let requests) = marker else { return nil }
    return NeedsYouCapsule.help(requests: requests)
  }

  /// What the marker says to VoiceOver, for a button the marker sits in.
  var accessibilityText: String? { marker?.accessibilityText }

  /// The same marker, drawn only, for a button it sits in.
  func inButton() -> Self {
    var marker = self
    marker.isInButton = true
    return marker
  }

  var marker: SidebarMarker? {
    SidebarMarker.strongest(sessions.map { live?.row($0.id, false) ?? state.rowContent($0) })
  }
}

/// One session's row, drawn from the session as it is now. Only this view reads the session, so
/// its new text, status or mark draws this row and leaves the list alone.
struct SidebarLiveRow<Content: View>: View {
  /// The row as the list's state has it, drawn when there is no live reader.
  let snapshot: SidebarRowContent
  let live: SidebarLive?
  /// The open session's composer already shows its draft, so its row does not.
  let showsDraft: Bool
  @ViewBuilder let content: (SidebarRowContent) -> Content

  var body: some View {
    content(snapshot.current(live: live, showsDraft: showsDraft))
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
struct SidebarMarkerView: View {
  let marker: SidebarMarker
  /// Inside a button: no tooltip of its own, and running drawn as a symbol, since a progress
  /// control would stand in for the button in accessibility.
  var isInButton = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let label = marker.accessibilityText
    switch marker {
    case .needsYou(let requests):
      NeedsYouCapsule(requests: requests, showsHelp: !isInButton)
    case .working:
      if isInButton {
        Image(systemName: "progress.indicator")
          .font(.caption)
          .foregroundStyle(.secondary)
          .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
          .accessibilityLabel(label)
      } else {
        ProgressView().controlSize(.mini)
          .accessibilityLabel(label)
      }
    case .background:
      Image(systemName: "terminal")
        .font(.caption).foregroundStyle(.secondary).accessibilityLabel(label)
    case .failed:
      Image(systemName: "exclamationmark.circle")
        .foregroundStyle(Theme.failure)
        .accessibilityLabel(label)
    case .disconnected, .sandboxOff:
      Image(systemName: SidebarMarker.disconnectedSymbol)
        .font(.caption)
        .foregroundStyle(marker.disconnectedTint(contrast: contrast))
        .accessibilityLabel(label)
    case .unread:
      Circle().fill(Theme.unread).frame(width: 6, height: 6)
        .accessibilityLabel(label)
    }
  }
}
