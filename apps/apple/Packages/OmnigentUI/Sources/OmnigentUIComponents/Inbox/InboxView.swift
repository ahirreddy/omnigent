public import Foundation
import Observation
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// A keyboard and touch triage list, with read state separate from pending requests.
public struct InboxView {
  let state: InboxViewState
  let actions: InboxActions
  let store: UserDefaults

  /// The chosen filter, kept across visits and launches.
  static let filterKey = "omnigent.inbox.filter"

  /// Creates the Inbox from adapter state and supported actions.
  public init(state: InboxViewState, actions: InboxActions, store: UserDefaults = .standard) {
    self.state = state
    self.actions = actions
    self.store = store
  }

  /// Creates the list, search and filter controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    InboxPane(self, in: context)
  }

  /// Applies new items while preserving filters, selection and reply drafts.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? InboxPane)?.show(self, in: context)
  }
}

@Observable
final class InboxController {
  @ObservationIgnored private(set) var model: InboxView
  @ObservationIgnored private var groups: [InboxTriage.Group] = []
  @ObservationIgnored private(set) var filtered: [InboxItem] = []
  @ObservationIgnored private var replies: [String: String] = [:]
  @ObservationIgnored private var lastSearch = ""
  @ObservationIgnored private var lastFilter: InboxFilter?
  let choice: StoredPreference<InboxFilter>
  let commandReturn: StoredPreference<Bool>
  var search = ""
  var markingAll = false
  var selection: String?
  var expanded: Set<String> = []
  var requestedReply: String?
  var searchFocused = false
  var listFocusRequest = 1

  init(_ model: InboxView) {
    self.model = model
    choice = StoredPreference(InboxView.filterKey, default: InboxFilter.all, store: model.store)
    commandReturn = StoredPreference(
      ComposerPreferences.submitWithCommandReturnKey, default: false, store: model.store)
  }

  var state: InboxViewState { model.state }
  var actions: InboxActions { model.actions }
  var filter: InboxFilter {
    get { choice.value }
    set { choice.value = newValue }
  }

  var shownFilter: InboxFilter {
    InboxFilter.effective(filter, advisorTab: state.advisorTab)
  }

  var offered: [InboxFilter] {
    InboxFilter.offered(advisorTab: state.advisorTab, chosen: filter)
  }

  func value<Value>(_ path: ReferenceWritableKeyPath<InboxController, Value>) -> NativeValue<Value>
  {
    NativeValue(get: { self[keyPath: path] }, set: { self[keyPath: path] = $0 })
  }

  func apply(_ next: InboxView) {
    model = next
    filterGroups()
  }

  private func filterGroups() {
    lastSearch = search
    lastFilter = shownFilter
    groups = InboxTriage.filteredGroups(
      state.items, filter: shownFilter, search: search, now: state.now ?? .now)
    let previous = filtered
    filtered = groups.flatMap(\.items)
    guard filtered != previous else { return }
    selection = InboxTriage.selection(selection, previous: previous, current: filtered)
    if let selection { expanded.insert(selection) }
  }

  func focusList() {
    searchFocused = false
    listFocusRequest &+= 1
  }

  func feed() -> InboxFeed {
    if lastSearch != search || lastFilter != shownFilter { filterGroups() }
    return InboxFeed(
      groups: groups, selection: selection, expanded: expanded, now: state.now, actions: actions,
      paging: InboxFeedPaging(
        state: state, actions: actions, filter: shownFilter, hasItems: !groups.isEmpty),
      row: row, focusRequest: listFocusRequest, commandReturnSends: commandReturn.value,
      navigate: navigate)
  }

  func navigate(_ key: InboxNavigationKey) {
    let selected = filtered.first { $0.id == selection }
    switch key {
    case .next: move(1, in: filtered)
    case .previous: move(-1, in: filtered)
    case .search: searchFocused = true
    case .primary: performPrimary(selected)
    case .open: if let selected { actions.open?(selected) }
    }
  }

  var emptyTitle: String {
    // Older sessions may still hold items, as the web words it.
    if state.hasMoreSessions { return "Nothing waiting in these sessions" }
    if state.hasMoreSuggestions || state.hasMoreAutomations {
      return "Nothing waiting in the loaded items"
    }
    return switch shownFilter {
    case .all: "Nothing waiting on you"
    case .unread: "You’re all caught up"
    case .awaiting: "No approvals waiting"
    case .advisor: "No suggestions from Omni Advisor"
    }
  }

  var emptyDescription: String {
    switch shownFilter {
    case .all:
      "When an agent replies or needs your input, or someone comments on a file, it will show up here."
    case .unread: "New agent replies and unseen file comments will show up here."
    case .awaiting: "When an agent needs your input, it will show up here."
    case .advisor:
      "Follow-ups, related information, and reminders about your recent work will show up here."
    }
  }

  private func move(_ offset: Int, in filtered: [InboxItem]) {
    selection = InboxTriage.move(selection, by: offset, in: filtered)
    if let selection { expanded.insert(selection) }
  }

  private func performPrimary(_ selected: InboxItem?) {
    guard let item = selected else { return }
    if item.approvesDirectly, let card = item.decision {
      actions.respond?(card, .approve)
    } else if !item.isUnresolved, item.isUnread {
      actions.markRead?(item)
    }
  }

  private func row(_ item: InboxItem) -> InboxRow {
    InboxRow(
      item: item, now: state.now, actions: actions,
      isSelected: selection == item.id,
      select: { [self] in
        selection = item.id
        focusList()
      },
      isExpanded: NativeValue(
        get: { [self] in expanded.contains(item.id) },
        set: { [self] value in
          if value { expanded.insert(item.id) } else { expanded.remove(item.id) }
        }),
      reply: NativeValue(
        get: { [self] in replies[item.id, default: ""] },
        set: { [self] value in replies[item.id] = value }),
      requestedReply: value(\.requestedReply))
  }
  var markAllTitle: String { search.isEmpty ? "Mark All as Read" : "Mark Matches as Read" }

  func markAll(in filtered: [InboxItem]) -> (@MainActor () -> Void)? {
    guard let mark = actions.markAllRead, shownFilter != .awaiting else { return nil }
    let targets = filtered.filter(\.canMarkInBulk)
    let wholeFilter = search.isEmpty
    let unreadBeyondPage =
      wholeFilter && state.hasMoreSuggestions && shownFilter != .advisor
      && state.unreadSuggestionCount > 0
    let canResume =
      shownFilter == .advisor ? state.advisorReadPending : state.allSuggestionsReadPending
    guard !targets.isEmpty || unreadBeyondPage || (wholeFilter && canResume) || markingAll else {
      return nil
    }
    let filter = shownFilter
    return { [self] in
      for item in targets where item.kind == .unread {
        expanded.remove(item.id)
        replies.removeValue(forKey: item.id)
      }
      markingAll = true
      Task { [self] in
        await mark(targets, filter, wholeFilter)
        markingAll = false
      }
    }
  }

  func paletteActions(for filtered: [InboxItem], markAll: (@MainActor () -> Void)?)
    -> [PagePaletteAction]
  {
    var commands = InboxFilter.offered(advisorTab: state.advisorTab, chosen: filter).map { choice in
      PagePaletteAction(
        "filter-\(choice.id)", "Inbox filter: \(choice.title)",
        symbol: "line.3.horizontal.decrease",
        detail: choice == shownFilter ? "Current filter" : "Inbox"
      ) { [self] in filter = choice }
    }
    if let markAll {
      commands.append(
        PagePaletteAction(
          "mark-all", markAllTitle, symbol: "envelope.open", detail: "Inbox", enabled: !markingAll,
          run: markAll))
    }
    return commands
      + filtered.flatMap { item in
        InboxPaletteActions.commands(for: item, actions: actions) { [self] in
          selection = item.id
          expanded.insert(item.id)
          requestedReply = item.id
        }
      }
  }
}
