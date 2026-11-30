import Foundation

#if os(iOS)
  import OmnigentUIComponents
#endif

/// The strip edits made by a window. A peer retains its selection, pane assignments and
/// local browser pages, even when the editing window has a different split.
struct SharedTabChange {
  var removed: Set<String>
  var positioned: Set<String>
  var order: [String]
  var content: [String: AppTab]
  var pins: [String: Bool]
  var closed: [AppTab]
  var dismissed: Set<String>

  init?(from before: TabWindowSnapshot, to after: TabWindowSnapshot) {
    let stackChanged = before.closed != after.closed
    let dismissalChanged = before.dismissedSideChats != after.dismissedSideChats
    guard before.tabs != after.tabs || stackChanged || dismissalChanged else { return nil }
    closed = after.closed
    dismissed = after.dismissedSideChats
    let previous = Dictionary(uniqueKeysWithValues: before.tabs.map { ($0.id, $0) })
    order = after.tabs.map(\.id)
    let beforeIDs = before.tabs.map(\.id)
    let remaining = Set(order)
    removed = Set(beforeIDs).subtracting(remaining)
    positioned = remaining.subtracting(previous.keys)
    // Changing panes regroups the local strip. Only explicit order edits move existing peers.
    let common = remaining.intersection(previous.keys)
    let oldTrailing = Set(before.split?.trailingIDs ?? []).intersection(common)
    let newTrailing = Set(after.split?.trailingIDs ?? []).intersection(common)
    if oldTrailing == newTrailing, beforeIDs != order {
      for case .insert(_, let id, _) in order.difference(from: beforeIDs).insertions {
        positioned.insert(id)
      }
    }
    content = [:]
    pins = [:]
    for tab in after.tabs {
      if previous[tab.id]?.content != tab.content { content[tab.id] = tab }
      if let old = previous[tab.id], old.isPinned != tab.isPinned { pins[tab.id] = tab.isPinned }
    }
    guard
      !removed.isEmpty || !positioned.isEmpty || !content.isEmpty || !pins.isEmpty
        || stackChanged || dismissalChanged
    else { return nil }
  }
}

extension TabStore {
  func receive(_ change: SharedTabChange, release: (AppTab) -> Void) {
    for index in tabs.indices.reversed() where change.removed.contains(tabs[index].id) {
      let tab = tabs[index]
      if closingShell == tab.id { closingShell = nil }
      release(tab)
      remove(at: index, remember: false, retiring: false, notify: false)
    }
    for index in tabs.indices {
      let id = tabs[index].id
      if let replacement = change.content[id] {
        #if os(iOS)
          previews?.forget(id)
        #endif
        release(tabs[index])
        finishRemoteBrowserLaunch(id)
        clearRemoteBrowserLaunchError(id)
        tabs[index] = Self.copyForWindow(replacement)
      }
      if let pinned = change.pins[id] { tabs[index].isPinned = pinned }
    }
    positionTabs(change)
    let ordered = arranged(tabs)
    if ordered != tabs { tabs = ordered }
    if closed != change.closed { closed = change.closed }
    if dismissedSideChats != change.dismissed { dismissedSideChats = change.dismissed }
    changed(locally: false)
  }

  private func positionTabs(_ change: SharedTabChange) {
    guard !change.positioned.isEmpty else { return }
    var following: String?
    for id in change.order.reversed() {
      if change.positioned.contains(id) {
        let existing = tabs.firstIndex { $0.id == id }.map { tabs.remove(at: $0) }
        if let tab = existing ?? change.content[id].map(Self.copyForWindow) {
          let index = following.flatMap { next in tabs.firstIndex { $0.id == next } }
          tabs.insert(tab, at: index ?? tabs.endIndex)
        }
      }
      following = id
    }
  }

  private static func copyForWindow(_ tab: AppTab) -> AppTab {
    var copy = tab
    if case .browser = tab.content { copy.content = .browser(browserID: UUID()) }
    return copy
  }
}

extension SessionTabGroups {
  /// Releases a dropped group's live content (browser pages, remote tabs).
  func retire(_ group: TabStore) {
    group.onChange = nil
    for tab in group.tabs { _ = group.retire(tab) }
  }

  func releaseGroup(_ group: TabStore) {
    if let releaseOnReset {
      group.onChange = nil
      group.tabs.forEach(releaseOnReset)
    } else {
      retire(group)
    }
  }

  func restoreUntouchedGroups() {
    for (id, group) in groups where group.changedAt == nil && Self.isDefault(group.snapshot) {
      guard let saved = loadSaved?(id) else { continue }
      var initial = Self.normalized(saved, for: id)
      if let pageInUse { initial = Self.reassigningPages(initial, inUse: pageInUse) }
      if initial != group.snapshot { group.restore(initial) }
    }
  }

  func observe(_ group: TabStore, sessionID: String) {
    var previous = group.snapshot
    group.onChange = { [weak self, weak group] in
      guard let self, let group else { return }
      let current = group.snapshot
      let before = previous
      previous = current
      if readingPlaces[sessionID] != nil, before.tabs != current.tabs {
        let open = Set(current.tabs.map(\.id))
        readingPlaces[sessionID] = readingPlaces[sessionID]?.filter { open.contains($0.key) }
      }
      if let shareTabs, !receivingSharedTabs,
        let change = SharedTabChange(from: before, to: current)
      {
        shareTabs(sessionID, change)
      }
      groupChanged(sessionID)
    }
  }
}

extension TabPersistence {
  func connectTabs(
    _ tabs: SessionTabGroups, window: UUID, server: String, viewerID: String? = nil,
    release: @escaping @MainActor (AppTab) -> Void
  ) {
    let key = Self.key(server, viewerID: viewerID)
    tabs.releaseOnReset = release
    sharedReceivers[key, default: [:]][window] = { [weak tabs] sessionID, change in
      guard let tabs, let group = tabs.groups[sessionID] else { return }
      tabs.receivingSharedTabs = true
      defer { tabs.receivingSharedTabs = false }
      group.receive(change, release: release)
    }
    tabs.shareTabs = { [weak self] sessionID, change in
      guard let receivers = self?.sharedReceivers[key], receivers[window] != nil else { return }
      for (peer, receive) in receivers where peer != window { receive(sessionID, change) }
    }
    tabs.onChange = { [weak self] _ in self?.scheduleSave(server: server, viewerID: viewerID) }
  }
}

extension SessionTabGroups {
  /// Gives browser tabs whose page another window shows a new page id, restored from the saved
  /// state, so one page is never in two windows.
  nonisolated static func reassigningPages(
    _ snapshot: TabWindowSnapshot, inUse: (UUID) -> Bool
  ) -> TabWindowSnapshot {
    var snapshot = snapshot
    for index in snapshot.tabs.indices {
      if case .browser(let pageID) = snapshot.tabs[index].content, inUse(pageID) {
        snapshot.tabs[index].content = .browser(browserID: UUID())
      }
    }
    return snapshot
  }

  /// Whether the group holds just its primary chat, selected, with nothing to reopen: what a
  /// session shows by default, so there is nothing worth saving.
  nonisolated static func isDefault(_ snapshot: TabWindowSnapshot) -> Bool {
    snapshot.tabs.count == 1 && snapshot.tabs[0].content.isPrimaryChat
      && !snapshot.tabs[0].isPinned && snapshot.closed.isEmpty && snapshot.split == nil
      && snapshot.dismissedSideChats.isEmpty
  }
}
