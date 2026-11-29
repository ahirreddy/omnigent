import Foundation
import OmnigentPlatform
import SwiftUI

/// One sidebar session row, as the web's: the title on one line, an optional details line, and
/// on the right the session's attention (Needs you > Failed > Working > Unread, with a
/// disconnected ring before Unread), else a draft pencil, else the relative time. Hovering on Mac
/// reveals pin, archive and more buttons; the same actions are in the context menu and are VoiceOver
/// actions, so nothing needs hover.
struct SessionRow: View {
  let session: SessionSummary
  let info: SessionRowInfo
  let isUnread: Bool
  /// Pending decisions the user can answer, shown in the Needs you capsule when more than one.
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

  @State private var isHovered = false
  @Environment(\.defaultMinListRowHeight) private var rowHeight
  /// Hover shows Pin and Archive beside More; off, they stay in the menus.
  @AppStorage(InterfacePreferences.sessionRowQuickActionsKey) private var quickActions = true

  var body: some View {
    // One view of one type, whatever the family: a body that chooses between views makes the
    // list build every row to count them, on screen or not.
    HStack(spacing: SessionFamilyMetrics.gutterSpacing) {
      gutter
      content
    }
    .padding(.leading, family.indent)
    .sessionFamilyConnector(rowHeight: rowHeight, family: family)
  }

  /// The family chevron's place, empty on a row without one, so every row's icon and title line
  /// up with its siblings'.
  @ViewBuilder private var gutter: some View {
    if case .head(let isExpanded, let toggle) = family {
      // Its own button, outside the row's combined element, so VoiceOver reads it apart.
      SessionFamilyChevron(sessionID: session.id, isExpanded: isExpanded, toggle: toggle)
    } else {
      Color.clear
        .frame(width: SessionFamilyMetrics.gutter, height: SessionFamilyMetrics.gutter)
        .accessibilityHidden(true)
    }
  }

  private var content: some View {
    HStack(alignment: .center, spacing: Theme.Spacing.small) {
      if isSelecting {
        Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(isChecked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          .accessibilityHidden(true)
      }
      if harnessIcon != .hidden {
        SessionHarnessMark(
          harness: info.harness,
          style: harnessIcon.resolved(isActive: Self.isActive(session, info: info))
        )
        .anchorPreference(key: SessionMarkAnchor.self, value: .bounds) { $0 }
      }
      VStack(alignment: .leading, spacing: 1) {
        if let inlineRename {
          InlineTitleField(rename: inlineRename)
        } else {
          Text(session.title)
            .lineLimit(1)
            .fontWeight(isUnread ? .semibold : .regular)
            .foregroundStyle(session.isMuted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .anchorPreference(key: SessionMarkAnchor.self, value: .bounds) { $0 }
        }
        if let goal = info.goal {
          Label("\(goal.statusLabel) · \(goal.objective)", systemImage: goal.symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityHidden(true)
        }
        if project != nil || detailLine != nil {
          HStack(spacing: Theme.Spacing.tiny) {
            if let project {
              if let icon = project.icon {
                Text(icon).accessibilityHidden(true)
              } else {
                Image(systemName: "folder").accessibilityHidden(true)
              }
              Text(project.name)
            }
            if let line = detailLine {
              if project != nil { Text("\u{00B7}") }
              Text(line)
            }
          }
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
      }
      Spacer(minLength: 4)
      if isHovered, menu.showsHoverActions, !isSelecting, inlineRename == nil {
        HStack(spacing: Theme.Spacing.tiny) {
          if quickActions, menu.offersPin {
            Button(
              session.isPinned ? "Unpin" : "Pin",
              systemImage: session.isPinned ? "pin.slash" : "pin"
            ) {
              menu.togglePin()
            }
            .help(session.isPinned ? "Unpin" : "Pin")
          }
          if quickActions, let setArchived = menu.actions.setArchived, session.canArchive {
            Button(
              session.isArchived ? "Unarchive" : "Archive",
              systemImage: session.isArchived ? "tray.and.arrow.up" : "archivebox"
            ) {
              setArchived(session, !session.isArchived)
            }
            .help(session.isArchived ? "Unarchive" : "Archive")
          }
          Menu {
            SessionRowMenuItems(menu: menu)
          } label: {
            Label("More", systemImage: "ellipsis")
          }
          .menuIndicator(.hidden)
          .fixedSize()
          .help("More actions")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
      } else {
        trailing
      }
    }
    // Height comes from the list's `defaultMinListRowHeight`, the same for every sidebar row.
    .contentShape(Rectangle())
    .countsRenders("session row")
    .onHover { isHovered = $0 }
    #if os(iOS)
      .simultaneousGesture(
        TapGesture(count: 2).onEnded { beginInlineRename?() },
        including: beginInlineRename == nil ? .subviews : .all
      )
    #endif
    .modifier(
      SessionCreatorTooltip(
        session: session, info: info, family: familyDetail, now: now,
        lookup: creatorLookup, hovered: isHovered)
    )
    .contextMenu { SessionRowMenuItems(menu: menu) }
    // One element for the row, except while its title is edited in place: a combined row
    // would hide the field from VoiceOver and from keyboard access.
    .accessibilityElement(children: Self.accessibilityChildren(isRenaming: inlineRename != nil))
    .accessibilityLabel(accessibilityLabel)
    .accessibilityAddTraits(isSelecting && isChecked ? .isSelected : [])
    .accessibilityActions { menu.accessibilityItems }
    .accessibilityIdentifier("session-row-\(session.id)")
  }

  /// How the row's parts read: as one element, or each on its own while the title is edited.
  static func accessibilityChildren(isRenaming: Bool) -> AccessibilityChildBehavior {
    isRenaming ? .contain : .combine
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

  @ViewBuilder private var trailing: some View {
    HStack(spacing: Theme.Spacing.extraSmall) {
      if info.isShared {
        Image(systemName: "person.2")
          .font(.caption2)
          .foregroundStyle(.secondary)
          .accessibilityLabel("Shared")
      }
      switch session.attention {
      case .needsYou:
        NeedsYouCapsule(requests: attention)
      case .failed:
        Image(systemName: "exclamationmark.circle")
          .foregroundStyle(Theme.failure)
          .help(session.failureMessage.map { "Failed: \($0)" } ?? "Failed")
          .accessibilityLabel("Failed")
      case .working:
        SidebarMarkerView(marker: workMarker)
          .help(workMarker.accessibilityText)
      case .unread, .idle:
        quietTrailing
      }
    }
  }

  @ViewBuilder private var quietTrailing: some View {
    if info.isDisconnected {
      Image(systemName: "bolt.horizontal.circle")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(info.disconnectedLabel)
        .accessibilityLabel(info.disconnectedLabel)
    } else if session.attention == .unread {
      Circle().fill(Theme.unread).frame(width: 6, height: 6)
        .help("Unread")
        .accessibilityLabel("Unread")
    } else if info.hasDraft {
      Image(systemName: "pencil")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("Draft")
        .accessibilityLabel("Draft")
    } else if session.isMuted {
      Image(systemName: "bell.slash")
        .font(.caption)
        .foregroundStyle(.secondary)
        .help("Muted")
        .accessibilityLabel("Muted")
        .accessibilityIdentifier("session-row-muted-\(session.id)")
    } else if details.contains(.updated) {
      // A quiet row is not drawn again, so its age follows the clock by itself.
      TimelineView(.periodic(from: .now, by: 60)) { context in
        Text(RelativeTime.short(session.updatedDate, now: now ?? context.date))
          .font(.caption)
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
    }
  }

  private var detailLine: String? {
    let parts = [
      details.contains(.environment) ? info.environment : nil,
      details.contains(.repo) ? info.repo : nil,
      details.contains(.branch) ? info.branch : nil,
    ].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
  }

  private var workMarker: SidebarMarker {
    .work(backgroundOnly: info.backgroundOnly, unread: isUnread)
  }

  private var accessibilityLabel: String {
    var parts = [session.title]
    if let project { parts.append(project.name) }
    switch session.attention {
    case .needsYou:
      parts.append(attention > 1 ? "Needs you, \(attention) requests" : "Needs you")
    case .failed, .unread: parts.append(session.attention.label)
    case .working: parts.append(workMarker.accessibilityText)
    case .idle: break
    }
    if let goal = info.goal { parts.append(goal.detail) }
    if info.isDisconnected { parts.append(info.disconnectedLabel) }
    if session.isPinned { parts.append("Pinned") }
    if session.isMuted { parts.append("Muted") }
    if info.isShared { parts.append("Shared") }
    parts.append("updated \(RelativeTime.short(session.updatedDate, now: now ?? Date())) ago")
    return parts.joined(separator: ", ")
  }
}

/// A title edited in place: Return or leaving the field saves it, Escape cancels.
struct InlineRename {
  /// The text being edited.
  let text: Binding<String>
  /// Saves the trimmed title (nothing for an empty or unchanged one).
  let commit: () -> Void
  /// Abandons the edit.
  let cancel: () -> Void
}

/// A row's harness mark, crossfading as the session comes and goes between color and one color.
private struct SessionHarnessMark: View {
  let harness: String?
  let style: HarnessIconStyle
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      HarnessIcon(harness: harness, style: style)
        .id(style)
        .transition(.opacity)
    }
    .animation(reduceMotion ? nil : Theme.Motion.feedback, value: style)
  }
}

private struct InlineTitleField: View {
  let rename: InlineRename
  @FocusState private var isFocused: Bool

  var body: some View {
    TextField("Title", text: rename.text)
      .textFieldStyle(.plain)
      .focused($isFocused)
      .onSubmit(rename.commit)
      #if os(macOS)
        .onExitCommand(perform: rename.cancel)
      #endif
      .task {
        // The list keeps the focus until the double-click that started this has finished.
        do {
          try await Task.sleep(for: Theme.Timing.pause(.milliseconds(100)))
        } catch {
          return
        }
        isFocused = true
      }
      .onChange(of: isFocused) { _, focused in
        if !focused { rename.commit() }
      }
      .accessibilityIdentifier("session-row-rename-field")
  }
}

/// The pink "Needs you" capsule, with the request count when there is more than one.
struct NeedsYouCapsule: View {
  let requests: Int
  /// Shows its own tooltip. Inside a button, the button shows ``help(requests:)`` instead: on the
  /// Mac a tooltip takes the clicks on what it covers.
  var showsHelp = true

  /// The tooltip.
  static func help(requests: Int) -> String {
    requests > 1 ? "\(requests) requests need your response" : "Needs your response"
  }

  var body: some View {
    let capsule = HStack(spacing: Theme.Spacing.tiny) {
      Text("Needs you")
      if requests > 1 {
        Text("\(requests)").monospacedDigit()
      }
    }
    .font(.caption2.weight(.semibold))
    .foregroundStyle(Theme.attention)
    .padding(.horizontal, Theme.Spacing.small)
    .padding(.vertical, 1.5)
    // An opaque base, so a selected row's tint never lowers the text's contrast.
    .background(ThemeColor.attentionFill, in: Capsule())
    .background(ThemeColor.surface, in: Capsule())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(requests > 1 ? "Needs you, \(requests) requests" : "Needs you")
    if showsHelp {
      capsule.help(Self.help(requests: requests))
    } else {
      capsule
    }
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
