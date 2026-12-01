import SwiftUI

/// Why each action on an automation shared with the caller is disabled (the web's
/// `OWNER_ONLY_REASONS`).
enum OwnerOnlyReason {
  static let runNow = "Only the automation\u{2019}s owner can run it."
  static let edit = "Only the automation\u{2019}s owner can edit it."
  static let share = "Only the automation\u{2019}s owner can share it."
  static let clone = "Only the automation\u{2019}s owner can clone it."
  static let pause = "Only the automation\u{2019}s owner can pause it."
  static let resume = "Only the automation\u{2019}s owner can resume it."
  static let delete = "Only the automation\u{2019}s owner can delete it."
}

/// One automation card: name, failure warning, Paused pill, schedule and next run (or that a
/// trigger runs when items match), and its menu. A shared one's actions show disabled.
struct AutomationRowView: View {
  struct Actions {
    var edit: (@MainActor () -> Void)?
    var togglePaused: (@MainActor () -> Void)?
    var runNow: (@MainActor () -> Void)?
    var delete: (@MainActor () -> Void)?
    var share: (@MainActor () -> Void)?
    var clone: (@MainActor () -> Void)?
    /// The server clones automations: Clone shows, disabled on one shared with the caller.
    var offersClone = false
    var openLastRun: (@MainActor () -> Void)?
    /// Opens the automation's page; without it a double click edits.
    var open: (@MainActor () -> Void)?
  }

  let row: AutomationRow
  let actions: Actions
  @State private var isHovered = false

  var body: some View {
    HStack(spacing: Theme.Spacing.medium) {
      VStack(alignment: .leading, spacing: Theme.Spacing.tiny) {
        HStack(spacing: Theme.Spacing.small) {
          Text(row.name).font(AutomationStyle.cardTitle).lineLimit(1)
          if row.lastRunFailed {
            Image(systemName: "exclamationmark.triangle.fill")
              .imageScale(.small)
              .foregroundStyle(.red)
              .help("Last run failed")
              .accessibilityLabel("Last run failed")
              .accessibilityIdentifier("automation-failed-\(row.id)")
          }
          if row.isPaused {
            Text("Paused").font(.caption.weight(.medium)).foregroundStyle(.secondary)
              .padding(.horizontal, 6).padding(.vertical, 1)
              .background(.quaternary, in: Capsule())
              .fixedSize()
              .accessibilityIdentifier("automation-paused-\(row.id)")
          }
        }
        Text(row.subtitle).font(AutomationStyle.detail).foregroundStyle(.secondary).lineLimit(1)
          .accessibilityIdentifier("automation-schedule-\(row.id)")
      }
      Spacer(minLength: 0)
      if row.isBusy { ProgressView().controlSize(.small) }
      // Always there, as a Mac list's action button; the row's context menu offers the same.
      Menu {
        menuItems
      } label: {
        Label("Actions", systemImage: "ellipsis.circle")
          .labelStyle(.iconOnly)
          .imageScale(.large)
          .foregroundStyle(isHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
          .frame(width: Theme.Control.target, height: Theme.Control.target)
          .contentShape(Rectangle())
      }
      .menuStyle(.button)
      .buttonStyle(.borderless)
      .menuIndicator(.hidden)
      .fixedSize()
      .disabled(row.isBusy)
      .help("Actions")
      .accessibilityLabel("Actions for \(row.name)")
      .accessibilityIdentifier("automation-menu-\(row.id)")
    }
    .padding(.vertical, Theme.Spacing.medium)
    .padding(.leading, Theme.Spacing.large)
    .padding(.trailing, Theme.Spacing.small)
    .automationCard(isHighlighted: isHovered)
    .contentShape(Rectangle())
    .onHover { isHovered = $0 }
    .onTapGesture(count: actions.open == nil ? 2 : 1) {
      if let open = actions.open {
        open()
      } else if !row.isReadOnly {
        actions.edit?()
      }
    }
    // As the row's own menu: a write is in flight, so nothing else can start on this row.
    .contextMenu {
      if !row.isBusy { menuItems }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("automation-\(row.id)")
  }

  @ViewBuilder private var menuItems: some View {
    ForEach(actions.commands(for: row)) { command in
      if command.destructive { Divider() }
      let item = Button(
        LocalizedStringKey(command.title), systemImage: command.symbol,
        role: command.destructive ? .destructive : nil
      ) { command.perform?() }
      .accessibilityIdentifier("automation-\(command.id)")
      if let reason = command.reason {
        item.disabled(true).help(reason)
      } else {
        item
      }
    }
  }
}
