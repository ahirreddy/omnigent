extension BulkActionBar {
  var paletteActions: [PagePaletteAction] {
    let key = selected.map(\.id).sorted().map { "\($0.utf8.count):\($0)" }.joined()
    func action(
      _ id: String, _ label: String, _ icon: String, enabled: Bool = true,
      run: @escaping @MainActor () -> Void
    ) -> PagePaletteAction {
      PagePaletteAction(
        "\(id)/\(key)", label, symbol: icon, detail: "\(selected.count) selected", enabled: enabled,
        run: run)
    }
    var commands = [action("exit", "Exit selection", "xmark") { exit() }]
    if let set = actions.sessions.setUnread, !selected.isEmpty {
      if unread.isEmpty {
        let rows = selected.filter { !$0.isMuted }
        commands.append(
          action("unread", "Mark selected as unread", "envelope.badge", enabled: !rows.isEmpty) {
            mark(rows, true, using: set)
          })
      } else {
        commands.append(
          action("read", "Mark selected as read", "envelope.open") {
            mark(unread, false, using: set)
          })
      }
    }
    if let set = actions.setArchivedMany {
      commands.append(
        action(
          "archive", "Archive selected", "archivebox", enabled: !active.isEmpty && archived.isEmpty
        ) { archive(active, true, using: set) })
      commands.append(
        action(
          "restore", "Unarchive selected", "tray.and.arrow.up",
          enabled: !archived.isEmpty && active.isEmpty
        ) { archive(archived, false, using: set) })
    }
    if let move = actions.moveMany, !owned.isEmpty, !state.filingProjects.isEmpty {
      let allowed = actions.canMoveTogether(owned)
      commands += state.filingProjects.map { project in
        action(
          "move-\(project.id)", "Move selected to project: \(project.name)", "folder",
          enabled: allowed
        ) { file(in: project, using: move) }
      }
      commands.append(
        action("remove", "Remove selected from project", "folder", enabled: allowed) {
          file(in: nil, using: move)
        })
    }
    if actions.sessions.delete != nil {
      commands.append(
        action("delete", "Delete selected…", "trash", enabled: !owned.isEmpty) {
          confirmDelete(owned)
        })
    }
    return commands
  }
}
