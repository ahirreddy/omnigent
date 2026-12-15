import Foundation
import OmnigentPlatform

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
struct SidebarBottomBars {
  let state: SidebarViewState
  let actions: SidebarActions
  @NativeValue var bulk: SidebarBulkSelection
  let confirmDelete: ([SessionSummary]) -> Void

  var selection: BulkActionBar? {
    guard bulk.isActive else { return nil }
    return BulkActionBar(
      selected: state.list.sessions.filter { bulk.ids.contains($0.id) }, state: state,
      actions: actions, exit: { bulk.end() }, clear: { bulk.clear() }, confirmDelete: confirmDelete)
  }

  var notice: SidebarNativeBar? {
    switch state.savedListNotice {
    case .offline(let message):
      return SidebarNativeBar(.offline, message: message, retry: actions.sessions.retry)
    case .refreshing(let message):
      return SidebarNativeBar(.refreshing, message: message)
    case nil:
      guard case .failed(let message) = state.list.phase else { return nil }
      return SidebarNativeBar(.error, message: message, retry: actions.sessions.retry)
    }
  }
}

/// Actions for the selected sessions, including Archive,
/// Unarchive, Move to project and Delete, as the web's `BulkActionBar`. Ownership gates
/// Archive, Move and Delete; read state is per viewer, so it applies to every row.
struct BulkActionBar {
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
  var unread: [SessionSummary] { unreadRows(from: rows) }
  private func unreadRows(from rows: [SidebarRowContent]) -> [SessionSummary] {
    let mutedUnseen = actions.sessions.hasUnseenWhileMuted
    return rows.filter { row in
      row.isUnread || (row.session.isMuted && mutedUnseen?(row.session.id) == true)
    }
    .map(\.session)
  }
  var archived: [SessionSummary] { owned.filter(\.isArchived) }
  var active: [SessionSummary] { owned.filter { !$0.isArchived } }

  var bar: SidebarNativeBar {
    SidebarNativeBar(
      .bulk, message: String(localized: "\(selected.count) selected"), controls: controls
    )
  }

  var controls: [SidebarBarAction] {
    var result = [
      SidebarBarAction(
        id: "bulk-exit", title: String(localized: "Exit selection"), symbol: "xmark", run: exit)
    ]
    let rows = rows
    let owned = rows.filter { !$0.info.isShared }.map(\.session)
    if let set = actions.sessions.setUnread, !rows.isEmpty {
      let read = unreadRows(from: rows)
      if !read.isEmpty {
        result.append(
          .init(
            id: "bulk-mark-read", title: String(localized: "Mark as read"), symbol: "envelope.open",
            run: { mark(unread, false, using: set) }))
      } else {
        let flaggable = rows.map(\.session).filter { !$0.isMuted }
        result.append(
          .init(
            id: "bulk-mark-unread", title: String(localized: "Mark as unread"),
            symbol: "envelope.badge", enabled: !flaggable.isEmpty,
            run: { mark(flaggable, true, using: set) }))
      }
    }
    guard !owned.isEmpty else { return result }
    if let set = actions.setArchivedMany, let first = owned.first,
      owned.allSatisfy({ $0.isArchived == first.isArchived })
    {
      let restore = first.isArchived
      result.append(
        .init(
          id: restore ? "bulk-unarchive" : "bulk-archive",
          title: restore ? String(localized: "Unarchive") : String(localized: "Archive"),
          symbol: restore ? "tray.and.arrow.up" : "archivebox",
          run: { archive(restore ? archived : active, !restore, using: set) }))
    }
    if let move = moveControl(owned) { result.append(move) }
    if actions.sessions.delete != nil {
      let title = owned.count == selected.count ? "Delete" : "Delete \(owned.count)"
      result.append(
        .init(
          id: "bulk-delete", title: title, symbol: "trash", run: { confirmDelete(self.owned) }))
    }
    return result
  }

  private func moveControl(_ sessions: [SessionSummary]) -> SidebarBarAction? {
    guard let move = actions.moveMany, !state.filingProjects.isEmpty else { return nil }
    let allowed = actions.canMoveTogether(sessions)
    var choices = state.filingProjects.map { project in
      SidebarBarAction.Choice(id: project.id, title: project.name) {
        file(in: project, using: move)
      }
    }
    choices.append(
      .init(id: nil, title: String(localized: "Remove from project")) {
        file(in: nil, using: move)
      })
    return SidebarBarAction(
      id: "bulk-move-to-project", title: String(localized: "Move to project"), symbol: "folder",
      enabled: allowed,
      hint: allowed ? nil : "A nested agent moves with its parent session; select that too",
      choices: choices)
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

}
