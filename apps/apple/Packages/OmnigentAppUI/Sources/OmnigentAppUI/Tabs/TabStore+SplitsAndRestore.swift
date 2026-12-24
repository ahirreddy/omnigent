import Foundation
public import OmnigentUIComponents

// MARK: - Split

// The split view, and the strip order that keeps panes, pinned tabs and sessions together.
extension TabStore {
  // MARK: Split view

  /// Shows a tab in a pane and focuses it, splitting the window when it is not. A pane's only
  /// tab trades places with the tab the other pane shows, so moving it never closes the split;
  /// a split with a single tab gets a new-tab page in the other pane.
  /// - Parameters:
  ///   - id: The tab.
  ///   - target: The pane.
  public func show(_ id: String, in target: TabPane) {
    guard tab(id) != nil else { return }
    if let layout {
      let keys = layout.keys
      if let anchor = (target == .leading ? keys.first : keys.last), anchor != id {
        movePane(id, beside: anchor, edge: target == .leading ? .left : .right)
      } else {
        select(id)
      }
      return
    }
    if split == nil {
      let others = tabs.filter { $0.id != id }.map(\.id)
      let previous = selectedID == id ? nil : selectedID
      split = Split(
        trailing: target == .trailing ? [id] : Set(others), focused: target,
        otherSelectedID: previous ?? others.first, fraction: 0.5)
      if others.isEmpty {
        let blank = AppTab(content: .newTab)
        tabs.append(blank)
        if target == .leading { split?.trailing.insert(blank.id) }
        split?.otherSelectedID = blank.id
      }
      selectedID = id
      materialized.insert(id)
      if let other = split?.otherSelectedID { materialized.insert(other) }
      tabs = arranged(tabs)
      changed()
      return
    }
    guard let source = pane(of: id), source != target else {
      select(id)
      return
    }
    // Leave the source pane: it shows another of its tabs, or takes the tab the target showed.
    let sourceTabs = ids(in: source).filter { $0 != id }
    let sourceActive = activeID(source)
    let traded = sourceTabs.isEmpty ? activeID(target) : nil
    place(id, in: target)
    if let traded { place(traded, in: source) }
    let replacement =
      traded ?? (sourceActive == id ? neighbour(of: id, among: sourceTabs) : sourceActive)
    split?.focused = target
    split?.otherSelectedID = replacement
    selectedID = id
    materialized.insert(id)
    if let replacement { materialized.insert(replacement) }
    tabs = arranged(tabs)
    changed()
  }

  private func place(_ id: String, in pane: TabPane) {
    if pane == .trailing { split?.trailing.insert(id) } else { split?.trailing.remove(id) }
  }

  /// Splits the window, the selected tab staying on the left and the tab after it (else
  /// before it, else a new-tab page) on the right; or goes back to one pane.
  public func toggleSplit() {
    if split != nil || layout != nil {
      closeSplit()
      return
    }
    guard let selectedID else { return }
    let others = tabs.map(\.id).filter { $0 != selectedID }
    if let partner = neighbour(of: selectedID, among: others) {
      show(partner, in: .trailing)
      focus(.leading)
    } else {
      show(selectedID, in: .leading)
      focus(.trailing)
    }
  }

  /// Back to one pane, showing the focused pane's tab.
  public func closeSplit() {
    guard split != nil || layout != nil else { return }
    layout = nil
    joinTabGroups()
    changed()
  }

  /// Merge the two strips into one pinned group and one ordinary group.
  func joinTabGroups() {
    guard split != nil else { return }
    split = nil
    tabs = arranged(tabs)
  }

  /// Focuses a pane of a split window.
  /// - Parameter pane: The pane.
  public func focus(_ pane: TabPane) {
    guard let split, split.focused != pane else { return }
    let other = split.otherSelectedID
    self.split?.otherSelectedID = selectedID
    self.split?.focused = pane
    selectedID = other
    changed()
  }

  /// Sets the left pane's share of the width.
  /// - Parameter fraction: The share, kept within ``TabSplitState/fractionRange``.
  public func setSplitFraction(_ fraction: Double) {
    let clamped = TabSplitState.clamp(fraction)
    guard let split, split.fraction != clamped else { return }
    self.split?.fraction = clamped
    changed()
  }

  // MARK: Order and panes

  func activeID(_ pane: TabPane) -> String? {
    split?.focused == pane ? selectedID : split?.otherSelectedID
  }

  func ids(in pane: TabPane) -> [String] {
    tabs.filter { self.pane(of: $0.id) == pane }.map(\.id)
  }

  func firstID(in pane: TabPane) -> String? {
    tabs.first { self.pane(of: $0.id) == pane }?.id
  }

  /// The tab after `id` in `candidates`' strip order, else the one before it.
  func neighbour(of id: String, among candidates: [String]) -> String? {
    let order = tabs.map(\.id)
    guard let position = order.firstIndex(of: id) else { return candidates.first }
    let wanted = Set(candidates)
    return order[(position + 1)...].first(where: wanted.contains)
      ?? order[..<position].last(where: wanted.contains)
  }

  /// The strip groups a tab sorts into: left pane then right, pinned first in each.
  func rank(_ tab: AppTab) -> Int {
    (pane(of: tab.id) == .trailing ? 2 : 0) + (tab.isPinned ? 0 : 1)
  }

  /// The indices of `tab`'s group in `others`, where it may be placed.
  func segment(of tab: AppTab, in others: [AppTab]) -> ClosedRange<Int> {
    let own = rank(tab)
    let lower = others.count { rank($0) < own }
    return lower...(lower + others.count { rank($0) == own })
  }

  /// `tabs` in strip order: grouped by pane and pinning, keeping their order, with each primary
  /// chat ahead of its session's other tabs in its group.
  func arranged(_ tabs: [AppTab]) -> [AppTab] {
    (0..<4).flatMap { group in Self.leadingChats(tabs.filter { rank($0) == group }) }
  }

  /// Moves a session's tabs that come before its primary chat to right after it.
  static func leadingChats(_ tabs: [AppTab]) -> [AppTab] {
    let chats = Set(tabs.filter(\.content.isPrimaryChat).compactMap(\.content.sessionID))
    var emitted = Set<String>()
    var waiting: [String: [AppTab]] = [:]
    var result: [AppTab] = []
    for tab in tabs {
      guard let session = tab.content.sessionID, chats.contains(session) else {
        result.append(tab)
        continue
      }
      if tab.content.isPrimaryChat {
        result.append(tab)
        result += waiting.removeValue(forKey: session) ?? []
        emitted.insert(session)
      } else if emitted.contains(session) {
        result.append(tab)
      } else {
        waiting[session, default: []].append(tab)
      }
    }
    return result
  }

  /// A tab left a split window: its pane shows its neighbour, or the split closes when the
  /// pane is empty.
  func leaveSplit(_ id: String, at index: Int, split: Split) {
    let pane: TabPane = split.trailing.contains(id) ? .trailing : .leading
    self.split?.trailing.remove(id)
    let remaining = ids(in: pane)
    guard !remaining.isEmpty else {
      self.split = nil
      if selectedID == id { selectedID = split.otherSelectedID ?? tabs.first?.id }
      if let selectedID { materialized.insert(selectedID) }
      return
    }
    let isActive = split.focused == pane ? selectedID == id : split.otherSelectedID == id
    guard isActive else { return }
    // The tab now at the closed one's place, if it is in the same pane, else the pane's last.
    let next =
      tabs.indices.contains(index) && remaining.contains(tabs[index].id)
      ? tabs[index].id : remaining.last
    if split.focused == pane { selectedID = next } else { self.split?.otherSelectedID = next }
    if let next { materialized.insert(next) }
  }
}

/// A window's saved split view. Versioned: a newer layout restores as one pane.
nonisolated public struct TabSplitSnapshot: Hashable, Sendable, Codable {
  /// The layout's format version.
  public static let version = 1

  /// The format this layout was written in.
  public var version: Int
  /// The right pane's tabs, in strip order; the others are in the left pane.
  public var trailingIDs: [String]
  /// The focused pane, whose tab is the window's selected tab.
  public var focused: TabPane
  /// The tab the other pane shows.
  public var otherSelectedID: String?
  /// The left pane's share of the width.
  public var fraction: Double

  /// Creates a layout.
  /// - Parameters:
  ///   - trailingIDs: The right pane's tabs.
  ///   - focused: The focused pane.
  ///   - otherSelectedID: The other pane's tab.
  ///   - fraction: The left pane's share.
  public init(
    trailingIDs: [String], focused: TabPane, otherSelectedID: String?, fraction: Double
  ) {
    version = Self.version
    self.trailingIDs = trailingIDs
    self.focused = focused
    self.otherSelectedID = otherSelectedID
    self.fraction = fraction
  }
}

extension AppTabContent {
  /// A session's primary chat: one per session in a window, closed only with its session. It
  /// is also the only tab that offers the session's terminal view.
  nonisolated public var isPrimaryChat: Bool {
    if case .chat = self { return true }
    return false
  }
}

// MARK: - Restore

extension TabStore {
  func load(_ snapshot: TabWindowSnapshot) {
    var seen = Set<String>()
    let unique = snapshot.tabs.filter { seen.insert($0.id).inserted }
    // A primary chat is never reopened: it leaves only with its session.
    dismissedSideChats = snapshot.dismissedSideChats
    closed = Array(snapshot.closed.filter { !$0.content.isPrimaryChat }.suffix(Self.closedLimit))
    #if os(iOS)
      if let previews {
        let restored = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, $0.content) })
        for old in tabs where restored[old.id] != old.content { previews.forget(old.id) }
      }
    #endif
    tabs = unique
    materialized = []
    let previousMode =
      snapshot.alternatePanes.map { !$0.tiling }
      ?? (snapshot.layout != nil || (snapshot.split == nil && tilingEnabled))
    let primary = SavedTabPanes(snapshot, tiling: previousMode)
    if previousMode == tilingEnabled {
      alternatePanes = snapshot.alternatePanes
      restorePanes(primary)
    } else {
      alternatePanes = primary
      restorePanes(snapshot.alternatePanes ?? primary.forMode(tilingEnabled))
    }
  }

  func restorePanes(_ panes: SavedTabPanes) {
    split = nil
    layout = nil
    let seen = Set(tabs.map(\.id))
    if let saved = panes.split {
      let trailing = Set(saved.trailingIDs).intersection(seen)
      // A split whose pane lost every tab (it did not decode) restores as one pane.
      if !trailing.isEmpty, trailing.count < tabs.count {
        split = Split(
          trailing: trailing, focused: saved.focused, otherSelectedID: saved.otherSelectedID,
          fraction: TabSplitState.clamp(saved.fraction))
      }
    }
    tabs = arranged(tabs)
    selectedID = seen.contains(panes.selectedID ?? "") ? panes.selectedID : nil
    if split == nil, selectedID == nil, let other = panes.split?.otherSelectedID,
      seen.contains(other)
    {
      selectedID = other
    }
    if let split {
      // The selection must be in the focused pane and the other tab in the other one.
      if selectedID.flatMap(pane(of:)) != split.focused {
        selectedID = firstID(in: split.focused)
      }
      if let other = split.otherSelectedID, seen.contains(other),
        pane(of: other) == split.focused.other
      {
        self.split?.otherSelectedID = other
      } else {
        // Read first: finding the tab reads `split`, which this assignment holds for writing.
        let first = firstID(in: split.focused.other)
        self.split?.otherSelectedID = first
      }
      if let other = self.split?.otherSelectedID { materialized.insert(other) }
    }
    if tilingEnabled { restoreLayout(panes.layout, validIDs: seen) }
    if selectedID == nil { selectedID = tabs.first?.id }
    if let selectedID { materialized.insert(selectedID) }
  }

  private func restoreLayout(_ saved: PaneLayout<String>?, validIDs: Set<String>) {
    guard var tree = saved, tree.isValid else { return }
    for key in tree.keys where !validIDs.contains(key) {
      guard let remaining = tree.removing(key) else { return }
      tree = remaining
    }
    if case .pane(let survivor) = tree {
      selectedID = survivor
      return
    }
    layout = tree
    split = nil
    if !tree.keys.contains(selectedID ?? "") { selectedID = tree.keys.first }
    materialized.formUnion(tree.keys)
  }
}

/// A mode's focused tab and pane assignments, stored independently of tab membership.
nonisolated struct SavedTabPanes: Codable, Hashable, Sendable {
  var tiling: Bool
  var selectedID: String?
  var split: TabSplitSnapshot?
  var layout: PaneLayout<String>?

  init(_ snapshot: TabWindowSnapshot, tiling: Bool) {
    self.tiling = tiling
    selectedID = snapshot.selectedID
    split = snapshot.split
    layout = snapshot.layout
  }

  /// On the first switch, use the two branches of a tiled layout as left and right tab groups.
  func forMode(_ enabled: Bool) -> Self {
    var next = self
    next.tiling = enabled
    guard !enabled else { return next }
    next.layout = nil
    if layout?.isValid == true, case .split(let axis, let ratio, let left, let right) = layout {
      let onRight = selectedID.map(right.keys.contains) == true
      next.split = TabSplitSnapshot(
        trailingIDs: right.keys, focused: onRight ? .trailing : .leading,
        otherSelectedID: (onRight ? left : right).keys.first,
        fraction: axis == .columns ? ratio : 0.5)
    }
    return next
  }
}

// MARK: - Keep Alive

extension TabStore {
  /// How many conversations stay built at most, shown ones included: a chat for each session
  /// kept open (``SessionTabGroups/liveLimit``) and two side chats on a Mac. A hidden one costs
  /// nothing until it shows again; the cap bounds their memory (a long one holds tens of MB).
  public static let keptAliveLimit: Int = {
    #if os(macOS)
      return 8
    #else
      return 3
    #endif
  }()

  /// The tabs on screen: the selected tab, and the other pane's tab of a split.
  var shownTabs: [AppTab] {
    guard let selected else { return [] }
    if let layout { return [selected] + layout.keys.filter { $0 != selected.id }.compactMap(tab) }
    return [selected] + (split?.otherSelectedID.flatMap(tab).map { [$0] } ?? [])
  }

  /// The tabs whose content stays built: the shown tabs (one, or a split's two) and the most
  /// recently selected chats and side chats, `limit` conversations at most, in strip order. A
  /// shown tab of another kind takes no conversation's place.
  /// - Parameter limit: The most conversations to keep, shown ones included.
  /// - Returns: The tabs; empty when none is selected.
  public func keptAlive(limit: Int = keptAliveLimit) -> [AppTab] {
    let shown = shownTabs
    var places = KeptPlaces(conversations: limit)
    var kept = Set(shown.map(\.id))
    for tab in shown { places.take(tab.content) }
    for id in recentIDs where !places.isFull && !kept.contains(id) {
      if let tab = tab(id), places.take(tab.content) { kept.insert(id) }
    }
    return tabs.filter { kept.contains($0.id) }
  }

  /// Puts `id` first in ``recentIDs``.
  func noteShown(_ id: String) {
    recentIDs.removeAll { $0 == id }
    recentIDs.insert(id, at: 0)
    // Closed tabs drop out here instead of on every close.
    if recentIDs.count > Self.recentLimit {
      let open = Set(tabs.map(\.id))
      recentIDs = Array(recentIDs.filter(open.contains).prefix(Self.recentLimit))
    }
  }

  private static let recentLimit = 16
}

/// The places left for tabs that stay built while hidden. Conversations are the kind worth
/// keeping: building a long one again is slow, and the other kinds keep their live content
/// (pages, terminals) in their own stores.
struct KeptPlaces {
  private var conversations: Int

  init(conversations: Int) {
    self.conversations = conversations
  }

  /// No hidden tab can take a place any more.
  var isFull: Bool { conversations <= 0 }

  /// Takes a place for a tab showing `content`.
  /// - Returns: Whether a hidden tab showing it stays built.
  @discardableResult
  mutating func take(_ content: AppTabContent) -> Bool {
    switch content {
    case .chat, .sideChat, .sideChatSession, .subagent:
      guard conversations > 0 else { return false }
      conversations -= 1
      return true
    case .newTab, .newSession, .nestedSession, .inbox, .canvas, .automations, .workflows, .usage,
      .extensionPage, .project, .grid, .terminal, .harness, .browser, .agentBrowser, .remoteBrowser,
      .pullRequest:
      return false
    }
  }
}
