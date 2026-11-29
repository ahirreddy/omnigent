import SwiftUI

#if os(macOS)
  import AppKit
#endif

/// The web's "Select sessions" mode: which rows are checked, and the anchor a Shift-click
/// extends from.
nonisolated struct SidebarBulkSelection: Hashable {
  /// Selection mode is on.
  var isActive = false
  /// The checked session ids.
  var ids: Set<String> = []
  /// The last row toggled without Shift.
  var anchor: String?

  /// Turns selection mode on with nothing checked.
  mutating func begin() {
    self = Self(isActive: true)
  }

  /// Leaves selection mode.
  mutating func end() {
    self = Self()
  }

  /// Unchecks everything, staying in selection mode.
  mutating func clear() {
    ids = []
    anchor = nil
  }

  /// Toggles `id`, or with `extending` checks every row from the anchor to `id` in `order` (the
  /// rows on screen), as the web's `computeShiftSelectRange`.
  mutating func toggle(_ id: String, extending: Bool, order: [String]) {
    if extending, let anchor, let from = order.firstIndex(of: anchor),
      let to = order.firstIndex(of: id)
    {
      ids.formUnion(order[min(from, to)...max(from, to)])
      return
    }
    if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
    anchor = id
  }

  /// Whether Shift is held, for a click that extends the selection.
  @MainActor static var isExtending: Bool {
    #if os(macOS)
      NSEvent.modifierFlags.contains(.shift)
    #else
      false
    #endif
  }
}

/// The bars under the sidebar's list: the bulk actions while selecting, Undo, and a load failure.
struct SidebarBottomBars: View {
  let state: SidebarViewState
  let actions: SidebarActions
  @Binding var bulk: SidebarBulkSelection
  let confirmDelete: ([SessionSummary]) -> Void

  var body: some View {
    VStack(spacing: 0) {
      if bulk.isActive {
        BulkActionBar(
          selected: state.list.sessions.filter { bulk.ids.contains($0.id) }, state: state,
          actions: actions, exit: { bulk.end() }, clear: { bulk.clear() },
          confirmDelete: confirmDelete)
      }
      if let undo = state.undo {
        UndoBar(banner: undo, actions: actions)
      }
      switch state.savedListNotice {
      case .offline(let message):
        SessionListOfflineBar(message: message, retry: actions.sessions.retry)
      case .refreshing(let message):
        SessionListRefreshingBar(message: message)
      case nil:
        if case .failed(let message) = state.list.phase {
          SessionListErrorBar(message: message, retry: actions.sessions.retry)
        }
      }
    }
    .frame(minWidth: 0, maxWidth: .infinity)
  }
}

/// The bulk action bar under the sidebar while selecting: Mark read or unread, Archive,
/// Unarchive, Move to project and Delete, as the web's `BulkActionBar`. Ownership gates
/// Archive, Move and Delete; read state is per viewer, so it applies to every row.
struct BulkActionBar: View {
  let selected: [SessionSummary]
  let state: SidebarViewState
  let actions: SidebarActions
  let exit: () -> Void
  let clear: () -> Void
  let confirmDelete: ([SessionSummary]) -> Void

  /// The selected rows as they are now: a row read or shared since the list was drawn counts.
  var rows: [SidebarRowContent] {
    selected.map { actions.live?.row($0.id, false) ?? state.rowContent($0) }
  }
  var owned: [SessionSummary] {
    rows.filter { !$0.info.isShared }.map(\.session)
  }
  /// The selected rows Mark as read applies to: unread, or muted with unseen activity.
  var unread: [SessionSummary] {
    let mutedUnseen = actions.sessions.hasUnseenWhileMuted
    return rows.filter { row in
      row.isUnread || (row.session.isMuted && mutedUnseen?(row.session.id) == true)
    }
    .map(\.session)
  }
  var archived: [SessionSummary] { owned.filter(\.isArchived) }
  var active: [SessionSummary] { owned.filter { !$0.isArchived } }

  var body: some View {
    HStack(spacing: Theme.Spacing.small) {
      Button("Exit selection", systemImage: "xmark", action: exit)
        .help("Exit selection")
        .accessibilityIdentifier("bulk-exit")
      Text("\(selected.count) selected")
        .font(.callout.weight(.medium))
        .lineLimit(1)
        .fixedSize()
      Spacer(minLength: 4)
      readButton
      if let setArchived = actions.setArchivedMany {
        if !active.isEmpty, archived.isEmpty {
          Button("Archive", systemImage: "archivebox") {
            archive(active, true, using: setArchived)
          }
          .help("Archive")
          .accessibilityIdentifier("bulk-archive")
        }
        if !archived.isEmpty, active.isEmpty {
          Button("Unarchive", systemImage: "tray.and.arrow.up") {
            archive(archived, false, using: setArchived)
          }
          .help("Unarchive")
          .accessibilityIdentifier("bulk-unarchive")
        }
      }
      moveMenu
      if actions.sessions.delete != nil, !owned.isEmpty {
        let label = owned.count == selected.count ? "Delete" : "Delete \(owned.count)"
        Button(label, systemImage: "trash") { confirmDelete(owned) }
          .help(label)
          .accessibilityIdentifier("bulk-delete")
      }
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.borderless)
    .padding(.horizontal, Theme.Spacing.medium)
    .padding(.vertical, Theme.Spacing.small)
    .glassSurface(in: RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous))
    .padding(Theme.Spacing.small)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("bulk-action-bar")
    .pagePaletteActions { paletteActions }
  }

  func archive(
    _ sessions: [SessionSummary], _ value: Bool, using set: ([SessionSummary], Bool) -> Void
  ) {
    set(sessions, value)
    clear()
  }

  func mark(_ sessions: [SessionSummary], _ value: Bool, using set: (SessionSummary, Bool) -> Void)
  {
    for session in sessions { set(session, value) }
    exit()
  }

  func file(in project: SessionProject?, using move: ([SessionSummary], SessionProject?) -> Void) {
    move(owned, project)
    exit()
  }

  @ViewBuilder private var readButton: some View {
    if let setUnread = actions.sessions.setUnread, !selected.isEmpty {
      if !unread.isEmpty {
        Button("Mark as read", systemImage: "envelope.open") {
          mark(unread, false, using: setUnread)
        }
        .help("Mark as read")
        .accessibilityIdentifier("bulk-mark-read")
      } else {
        // A muted session can't be flagged unread, as on the web.
        let flaggable = selected.filter { !$0.isMuted }
        Button("Mark as unread", systemImage: "envelope.badge") {
          mark(flaggable, true, using: setUnread)
        }
        .disabled(flaggable.isEmpty)
        .help("Mark as unread")
        .accessibilityIdentifier("bulk-mark-unread")
      }
    }
  }

  @ViewBuilder private var moveMenu: some View {
    if let move = actions.moveMany, !owned.isEmpty, !state.filingProjects.isEmpty {
      // Only a representative moves its family, so a nested member needs it selected too.
      let canMove = actions.canMoveTogether(owned)
      Menu {
        ForEach(state.filingProjects) { project in
          Button(project.name) {
            file(in: project, using: move)
          }
        }
        Divider()
        Button("Remove from project") {
          file(in: nil, using: move)
        }
      } label: {
        Label("Move to project", systemImage: "folder")
      }
      .menuIndicator(.hidden)
      .fixedSize()
      .disabled(!canMove)
      .help(
        canMove
          ? "Move to project" : "A nested agent moves with its parent session; select that too"
      )
      .accessibilityIdentifier("bulk-move-to-project")
    }
  }
}
