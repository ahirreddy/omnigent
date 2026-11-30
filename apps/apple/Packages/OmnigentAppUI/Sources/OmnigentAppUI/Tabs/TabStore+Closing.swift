public import Foundation
import OmnigentUIComponents

// Closing, reopening and arranging tabs.
extension TabStore {
  // MARK: Closing

  /// Closes a tab, remembering it for Reopen Closed Tab. The tab to its right is selected, or
  /// the one to its left when it was last. A primary chat stays open.
  /// - Parameter id: The tab.
  public func close(_ id: String) {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    if let child = tabs[index].content.discoverableChildID { dismissedSideChats.insert(child) }
    remove(at: index, remember: tabs[index].content != .newTab)
  }

  /// Closes a tab the user asked to close. A shell tab asks first (``closingShell``), since
  /// closing it ends the shell, as the web's "Close shell?".
  /// - Parameter id: The tab.
  public func requestClose(_ id: String) {
    if case .terminal = tab(id)?.content {
      if closingShell == nil { closingShell = id }
    } else if case .sideChatSession(_, let childID?) = tab(id)?.content, let stopSideChat {
      guard stoppingSideChats.insert(id).inserted else { return }
      Task {
        defer { stoppingSideChats.remove(id) }
        guard await stopSideChat(childID),
          tab(id)?.content.conversationID == childID
        else { return }
        close(id)
      }
    } else {
      close(id)
    }
  }

  /// Closes a confirmed shell tab. Reopen Closed Tab does not offer it: its shell is gone.
  /// - Parameter id: The tab.
  /// - Returns: The shell's session and terminal, to end it.
  @discardableResult
  public func closeShell(_ id: String) -> (sessionID: String, terminalID: String)? {
    closingShell = nil
    guard let index = tabs.firstIndex(where: { $0.id == id }),
      case .terminal(let sessionID, let terminalID) = tabs[index].content
    else { return nil }
    remove(at: index, remember: false)
    return (sessionID, terminalID)
  }

  /// Closes every unpinned tab except `id` and the primary chats.
  /// - Parameter id: The tab to keep.
  public func closeOthers(_ id: String) {
    guard tab(id) != nil else { return }
    requestCloseGroup(tabs.filter { $0.id != id })
    select(id)
  }

  /// Requests closure of all unpinned tabs in this session, keeping its primary chat.
  public func closeAll() {
    requestCloseGroup(tabs)
  }

  /// Closes the unpinned tabs to the right of `id`, except the primary chats.
  /// - Parameter id: The tab.
  public func closeToRight(_ id: String) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
    requestCloseGroup(Array(tabs[(index + 1)...]))
  }

  /// The primary chat and pinned tabs stay in the session after a bulk close.
  var bulkClosableIDs: Set<String> {
    Set(tabs.filter { !$0.isPinned && !$0.content.isPrimaryChat }.map(\.id))
  }

  private func requestCloseGroup(_ candidates: [AppTab]) {
    let closable = bulkClosableIDs
    var shells: [String] = []
    for tab in candidates where closable.contains(tab.id) {
      if case .terminal = tab.content {
        shells.append(tab.id)
      } else {
        requestClose(tab.id)
      }
    }
    guard closingShell == nil, let first = shells.first else { return }
    pendingCloseTabs = shells
    closingShell = first
  }

  /// The tabs to close together if the current check or confirmation succeeds.
  func requestedTabs(_ id: String) -> [AppTab] {
    (pendingCloseTabs.isEmpty ? [id] : pendingCloseTabs).compactMap { tab($0) }
  }

  /// Closes every closable tab whose content matches, for example a deleted terminal.
  /// - Parameter matches: Which contents to close.
  public func closeAll(where matches: (AppTabContent) -> Bool) {
    for tab in tabs where matches(tab.content) { close(tab.id) }
  }

  /// Removes the sessions' tabs, their primary chats among them, without remembering them:
  /// the sessions were archived or deleted.
  /// - Parameter sessionIDs: The sessions.
  public func removeSessions(_ sessionIDs: Set<String>) {
    let before = closed.count
    closed.removeAll { $0.content.sessionID.map(sessionIDs.contains) ?? false }
    var removed = closed.count != before
    while let index = tabs.firstIndex(where: {
      $0.content.sessionID.map(sessionIDs.contains) ?? false
    }) {
      remove(at: index, remember: false, notify: false)
      removed = true
    }
    if removed { changed() }
  }

  /// Reopens the most recently closed tab, or a specific tab from history.
  /// - Parameter id: The closed tab to select. Omitting it selects the most recent tab.
  /// - Returns: The reopened tab, or `nil` when its history entry is gone.
  @discardableResult
  public func reopenClosed(_ id: String? = nil) -> AppTab? {
    guard let id = id ?? closed.last?.id,
      let index = closed.lastIndex(where: { $0.id == id })
    else { return nil }
    let tab = closed.remove(at: index)
    if tab.content.focusesExisting, let existing = tabs.first(where: { $0.content == tab.content })
    {
      select(existing.id)
      return existing
    }
    insert(tab, placement: .afterSelected)
    select(tab.id)
    return tab
  }

  /// Removes a tab without remembering it, for a tear-off; the other window adopts it. A
  /// primary chat cannot leave.
  /// - Parameter id: The tab.
  /// - Returns: The tab, or `nil` when it is not open or cannot leave.
  public func detach(_ id: String) -> AppTab? {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    let tab = tabs[index]
    remove(at: index, remember: false, retiring: false)
    return tab
  }

  // MARK: Arranging

  /// Pins or unpins a tab. Pinning moves it to the end of its pane's pinned tabs; unpinning to
  /// the start of the others.
  /// - Parameters:
  ///   - id: The tab.
  ///   - pinned: Pinned.
  public func setPinned(_ id: String, _ pinned: Bool) {
    guard let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].isPinned != pinned
    else { return }
    var tab = tabs.remove(at: index)
    tab.isPinned = pinned
    let bounds = segment(of: tab, in: tabs)
    tabs.insert(tab, at: pinned ? bounds.upperBound : bounds.lowerBound)
    tabs = arranged(tabs)
    changed()
  }

  /// Moves a tab to `index` in the strip (its final position), kept within its pane and pin
  /// group. A primary chat brings its session's tabs in that group along; a session's other
  /// tabs never pass its primary chat.
  /// - Parameters:
  ///   - id: The tab.
  ///   - index: The final position.
  public func move(_ id: String, to index: Int) {
    guard let tab = tab(id) else { return }
    let before = tabs.map(\.id)
    var block = [tab]
    if tab.content.isPrimaryChat, let session = tab.content.sessionID {
      block += tabs.filter {
        $0.id != id && $0.content.sessionID == session && rank($0) == rank(tab)
      }
    }
    let ids = Set(block.map(\.id))
    var remaining = tabs.filter { !ids.contains($0.id) }
    let bounds = segment(of: tab, in: remaining)
    let target = min(max(index, bounds.lowerBound), bounds.upperBound)
    remaining.insert(contentsOf: block, at: target)
    tabs = arranged(remaining)
    if tabs.map(\.id) != before { changed() }
  }

  /// Opens a copy of a tab right after it. A primary chat has no copy.
  /// - Parameters:
  ///   - id: The tab.
  ///   - browser: For a browser tab, the new page's id and state from the browser host.
  /// - Returns: The copy.
  @discardableResult
  public func duplicate(_ id: String, browser: (id: UUID, state: Data?)? = nil) -> AppTab? {
    guard canClose(id), let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    let original = tabs[index]
    var content = original.content
    var state = original.browserState
    if case .browser = content {
      guard let browser else { return nil }
      content = .browser(browserID: browser.id)
      state = browser.state
    }
    let copy = AppTab(
      content: content, isPinned: original.isPinned, title: original.title, browserState: state)
    tabs.insert(copy, at: index + 1)
    if pane(of: id) == .trailing { split?.trailing.insert(copy.id) }
    tabs = arranged(tabs)
    select(copy.id)
    return copy
  }
}

extension TabStore {
  func remove(
    at index: Int, remember: Bool, retiring: Bool = true, notify: Bool = true
  ) {
    var tab = tabs.remove(at: index)
    finishRemoteBrowserLaunch(tab.id)
    if retiring {
      tab = retire(tab)
    } else {
      clearRemoteBrowserLaunchError(tab.id)
      #if os(iOS)
        previews?.forget(tab.id)
      #endif
    }
    materialized.remove(tab.id)
    if let layout {
      let remaining = layout.removing(tab.id)
      if case .split = remaining { self.layout = remaining } else { self.layout = nil }
      if selectedID == tab.id {
        selectedID =
          remaining.flatMap { focusAfterRemoving(tab.id, from: layout, remaining: $0) }
          ?? tabs.first?.id
      }
    } else if let split {
      leaveSplit(tab.id, at: index, split: split)
    } else if selectedID == tab.id {
      selectedID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id
      if let selectedID { materialized.insert(selectedID) }
    }
    if remember {
      closed.append(tab)
      if closed.count > Self.closedLimit { closed.removeFirst() }
    }
    if notify { changed() }
  }

  func retire(_ tab: AppTab) -> AppTab {
    #if os(iOS)
      previews?.forget(tab.id)
    #endif
    clearRemoteBrowserLaunchError(tab.id)
    return willClose?(tab) ?? tab
  }
}
