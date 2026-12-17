import Foundation
import Observation
import OmnigentUIComponents

/// A desktop grid belongs to one confirmed server account. Its sessions keep their own chats.
nonisolated struct SessionGrid: Codable, Equatable, Identifiable {
  let id: String
  var name: String?
  var layout: PaneLayout<String>
  var terminalSessions: Set<String> = []
  var showsWorkspace = false
  var lastActive: String

  var sessions: [String] { layout.keys }

  func title(_ sessionTitle: (String) -> String?) -> String {
    name ?? sessions.map { sessionTitle($0) ?? $0 }.joined(separator: " + ")
  }
}

/// Shared between windows so an edit to one grid can't overwrite another window's edits.
@Observable
final class SessionGridLibrary {
  static let shared = SessionGridLibrary()
  private let defaults: UserDefaults
  private var accounts: [String: [SessionGrid]] = [:]

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func load(_ account: String) {
    guard accounts[account] == nil else { return }
    let saved =
      defaults.data(forKey: key(account)).flatMap {
        try? JSONDecoder().decode([SessionGrid].self, from: $0)
      } ?? []
    accounts[account] = saved.filter {
      $0.layout.isValid && (2...4).contains($0.sessions.count)
        && $0.sessions.contains($0.lastActive)
    }
  }

  func grids(_ account: String?) -> [SessionGrid] { account.flatMap { accounts[$0] } ?? [] }

  func add(_ grid: SessionGrid, to account: String) {
    load(account)
    accounts[account, default: []].append(grid)
    save(account)
  }

  func update(_ id: String, in account: String, _ edit: (inout SessionGrid) -> Void) {
    guard var rows = accounts[account], let index = rows.firstIndex(where: { $0.id == id }) else {
      return
    }
    edit(&rows[index])
    guard accounts[account] != rows else { return }
    accounts[account] = rows
    save(account)
  }

  func remove(_ id: String, from account: String) {
    accounts[account]?.removeAll { $0.id == id }
    save(account)
  }

  private func key(_ account: String) -> String { "OmnigentSessionGrids.\(account)" }

  private func save(_ account: String) {
    guard let rows = accounts[account], let data = try? JSONEncoder().encode(rows) else { return }
    defaults.set(data, forKey: key(account))
  }
}

extension SessionTabGroups {
  var savedGrids: [SessionGrid] { gridLibrary.grids(gridAccount) }

  var currentGrid: SessionGrid? {
    guard let id = currentGridID else { return nil }
    return savedGrids.first { $0.id == id }
  }

  func useGrids(account: String?) {
    if let account { gridLibrary.load(account) }
    guard gridAccount != account else { return }
    gridAccount = account
    restoreGridCells()
  }

  func restoreGridCells() {
    guard let grid = currentGrid else { return }
    for id in grid.sessions {
      _ = group(id)
      setViewMode(grid.terminalSessions.contains(id) ? .terminal : .chat, for: id)
    }
    chrome(grid.lastActive).panel.startsShown(grid.showsWorkspace)
  }

  func stepGridCell(_ step: Int) {
    guard let grid = currentGrid, let active = currentSessionID,
      let index = grid.sessions.firstIndex(of: active)
    else { return }
    focusGridCell(grid.sessions[(index + step + grid.sessions.count) % grid.sessions.count])
  }

  /// Place a second session beside the active chat, or split a cell in the active grid.
  func gridSplit(_ added: String, beside target: String, edge: TabPaneEdge) {
    guard let account = gridAccount, target != added else { return }
    if let grid = currentGrid {
      guard grid.sessions.contains(target), !grid.sessions.contains(added), grid.sessions.count < 4
      else { return }
      _ = group(added)
      let terminal = viewMode(added) == .terminal
      gridLibrary.update(grid.id, in: account) {
        $0.layout = $0.layout.splitting(target, with: added, axis: edge.axis, before: edge.isBefore)
        $0.lastActive = added
        if terminal { $0.terminalSessions.insert(added) }
      }
      focusGridCell(added)
    } else {
      guard currentSessionID == target else { return }
      let id = UUID().uuidString
      let terminals = Set([target, added].filter { viewMode($0) == .terminal })
      gridLibrary.add(
        SessionGrid(
          id: id,
          layout: PaneLayout.pane(target).splitting(
            target, with: added, axis: edge.axis, before: edge.isBefore),
          terminalSessions: terminals, showsWorkspace: chrome(target).panel.isShown,
          lastActive: added), to: account)
      show(.grid(id))
    }
  }

  func focusGridCell(_ id: String) {
    guard let grid = currentGrid, let account = gridAccount, grid.sessions.contains(id) else {
      return
    }
    let shown = currentSessionID.map { chrome($0).panel.isShown } ?? grid.showsWorkspace
    gridFocus = id
    let destination = chrome(id).panel
    destination.startsShown(shown)
    gridLibrary.update(grid.id, in: account) {
      $0.lastActive = id
      $0.showsWorkspace = destination.isShown
    }
  }

  /// Moving a cell to the center swaps positions; its edges split the new neighbor.
  func moveGridCell(_ source: String, beside target: String, edge: TabPaneEdge?) {
    guard let grid = currentGrid, source != target, grid.sessions.contains(target) else { return }
    arrangeGrid(grid.id, layout: grid.layout.moving(source, to: target, edge: edge), focus: source)
  }

  /// Keep a grid edit tied to the grid whose preview the user opened.
  func arrangeGrid(_ id: String, layout: PaneLayout<String>, focus: String) {
    guard let grid = currentGrid, grid.id == id, let account = gridAccount,
      layout.isValid, Set(layout.keys) == Set(grid.sessions), grid.sessions.contains(focus)
    else { return }
    gridLibrary.update(id, in: account) { $0.layout = layout }
    focusGridCell(focus)
  }

  func removeGridCell(_ id: String) {
    guard let grid = currentGrid else { return }
    trimGrid(grid, removing: [id])
  }

  /// Archived or deleted sessions leave every saved grid for this viewer.
  func trimGrids(removing ids: Set<String>) {
    for grid in savedGrids where !ids.isDisjoint(with: grid.sessions) {
      trimGrid(grid, removing: ids)
    }
  }

  private func trimGrid(_ grid: SessionGrid, removing ids: Set<String>) {
    guard let account = gridAccount else { return }
    let remaining = ids.reduce(Optional(grid.layout)) { $0?.removing($1) }
    let shown = page == .grid(grid.id)
    guard let remaining, remaining.keys.count >= 2 else {
      if shown { show(remaining?.keys.first.map(SidebarDestination.session)) }
      forgetGrid(grid.id, from: account)
      return
    }
    let closingFocus = shown ? currentSessionID.flatMap { ids.contains($0) ? $0 : nil } : nil
    let active = remaining.focus(retaining: closingFocus ?? grid.lastActive, from: grid.layout)
    var showsWorkspace = grid.showsWorkspace
    if let closingFocus {
      gridFocus = active
      let destination = chrome(active).panel
      destination.startsShown(chrome(closingFocus).panel.isShown)
      showsWorkspace = destination.isShown
    }
    gridLibrary.update(grid.id, in: account) {
      $0.layout = remaining
      $0.lastActive = active
      $0.showsWorkspace = showsWorkspace
      $0.terminalSessions.subtract(ids)
    }
  }

  func deleteGrid(_ id: String) {
    guard let account = gridAccount else { return }
    if currentGrid?.id == id { show(currentSessionID.map(SidebarDestination.session)) }
    forgetGrid(id, from: account)
  }

  func renameGrid(_ id: String, to name: String) {
    guard let account = gridAccount else { return }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    gridLibrary.update(id, in: account) { $0.name = trimmed.isEmpty ? nil : trimmed }
  }
}
