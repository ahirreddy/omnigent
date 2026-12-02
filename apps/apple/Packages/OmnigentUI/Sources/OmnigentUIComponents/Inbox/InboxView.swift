import OmnigentPlatform
import OmnigentWorkspaceUI
public import SwiftUI

/// A keyboard and touch triage list, with read state separate from pending requests.
public struct InboxView: View {
  private let state: InboxViewState
  private let actions: InboxActions
  @State private var filter = UserDefaults.standard.choice(
    Self.filterKey, default: InboxFilter.all)
  @State private var search = ""
  @State private var markingAll = false
  @State private var selection: String?
  @State private var expanded: Set<String> = []
  @State private var requestedReply: String?
  @State private var replies: [String: String] = [:]
  @FocusState private var focus: Focus?

  @State private var listFocusRequest = 0

  private enum Focus: Hashable { case list, search }

  /// The chosen filter, kept across visits and launches.
  static let filterKey = "omnigent.inbox.filter"

  /// Creates the Inbox from adapter state and supported actions.
  public init(state: InboxViewState, actions: InboxActions) {
    self.state = state
    self.actions = actions
  }

  /// The chosen tab, or All while Omni Advisor's tab isn't offered.
  private var shownFilter: InboxFilter {
    InboxFilter.effective(filter, advisorTab: state.advisorTab)
  }

  /// The triage list and its keyboard hints.
  public var body: some View {
    let groups = InboxTriage.filteredGroups(
      state.items, filter: shownFilter, search: search, now: state.now ?? .now)
    let filtered = groups.flatMap(\.items)
    let selected = filtered.first { $0.id == selection }
    let markAll = markAll(in: filtered)
    let navigate: (InboxNavigationKey) -> Void = { key in
      switch key {
      case .next: move(1, in: filtered)
      case .previous: move(-1, in: filtered)
      case .search: focus = .search
      case .primary: performPrimary(selected)
      case .open: if let selected { actions.open?(selected) }
      }
    }
    return VStack(spacing: 0) {
      header(markAll: markAll)
      feed(groups, navigate: navigate)
        .accessibilityIdentifier("inbox")
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        #if os(iOS)
          .focusable()
          .focused($focus, equals: .list)
          .onKeyPress(characters: CharacterSet(charactersIn: "jk/e")) { press in
            guard focus == .list, press.modifiers.isEmpty else { return .ignored }
            switch press.characters {
            case "j": navigate(.next)
            case "k": navigate(.previous)
            case "/": navigate(.search)
            case "e": navigate(.primary)
            default: return .ignored
            }
            return .handled
          }
          .onKeyPress(.return, phases: .down) { press in
            if approveInline(press, selected: selected) { return .handled }
            guard focus == .list, press.modifiers.isEmpty, selected != nil else {
              return .ignored
            }
            navigate(.open)
            return .handled
          }
          .onKeyPress(.downArrow, phases: .down) { press in
            guard focus == .list, press.modifiers.isEmpty else { return .ignored }
            navigate(.next)
            return .handled
          }
          .onKeyPress(.upArrow, phases: .down) { press in
            guard focus == .list, press.modifiers.isEmpty else { return .ignored }
            navigate(.previous)
            return .handled
          }
        #endif
        .overlay {
          if filtered.isEmpty { emptyState }
        }
      #if os(macOS)
        Text(
          "J / K  Move    Return  Open    E or \u{2318}Return  Approve    E  Mark read    /  Search"
        )
        .font(.caption).foregroundStyle(.secondary)
        .padding(Theme.Spacing.small)
        .accessibilityIdentifier("inbox-keyboard-hints")
      #endif
    }
    .frame(maxWidth: Theme.inboxWidth)
    .frame(maxWidth: .infinity)
    .themeCanvas()
    .navigationTitle("Inbox")
    .onAppear { focusList() }
    .onChange(of: filtered, initial: true) { previous, current in
      selection = InboxTriage.selection(selection, previous: previous, current: current)
      if let selection { expanded.insert(selection) }
    }
    .modifier(StoredPreference($filter, stored: AppStorage(wrappedValue: .all, Self.filterKey)))
    .pagePaletteActions { paletteActions(for: filtered, markAll: markAll) }
    .countsRenders("inbox")
  }

  private func focusList() {
    focus = .list
    #if os(macOS)
      listFocusRequest += 1
    #endif
  }

  private func feed(_ groups: [InboxTriage.Group], navigate: @escaping (InboxNavigationKey) -> Void)
    -> some View
  {
    InboxFeed(
      groups: groups, selection: selection, expanded: expanded, now: state.now, actions: actions,
      offersPaging: (state.isAssembling && !groups.isEmpty)
        || (state.hasMoreSessions && actions.loadMoreSessions != nil)
        || (shownFilter != .awaiting
          && ((state.hasMoreSuggestions && actions.loadMoreSuggestions != nil)
            || (state.hasMoreAutomations && actions.loadMoreAutomations != nil))),
      row: row, paging: AnyView(paging(hasItems: !groups.isEmpty)), focusRequest: listFocusRequest,
      navigate: navigate)
  }

  @ViewBuilder private func paging(hasItems: Bool) -> some View {
    if state.isAssembling, hasItems {
      Label {
        Text("Checking remaining sessions\u{2026}")
      } icon: {
        ProgressView().controlSize(.small)
      }
      .font(.callout).foregroundStyle(.secondary)
      .listRowSeparator(.hidden)
      .accessibilityIdentifier("inbox-checking")
    }
    if state.hasMoreSessions, let loadMore = actions.loadMoreSessions { loadMoreRow(loadMore) }
    InboxFeedPaging(state: state, actions: actions, filter: shownFilter)
  }

  /// Loading until the items are read; the empty state only once nothing is left to read and
  /// nothing failed, so it never claims "nothing waiting" too early.
  @ViewBuilder private var emptyState: some View {
    if state.isAssembling || (shownFilter == .advisor && state.advisorTab == .loading),
      search.isEmpty
    {
      LoadingCaption(title: "Loading inbox\u{2026}")
        .controlSize(.small)
        .accessibilityIdentifier("inbox-loading")
    } else if state.failedSessionCount == 0 || !search.isEmpty {
      ContentUnavailableView(
        search.isEmpty ? emptyTitle : "No matching items", systemImage: "tray",
        description: Text(emptyDescription))
    }
  }

  private func header(markAll: (@MainActor () -> Void)?) -> some View {
    VStack(alignment: .leading, spacing: Theme.Spacing.small) {
      heading(markAll: markAll)
      HStack {
        Picker("Filter", selection: Binding(get: { shownFilter }, set: { filter = $0 })) {
          ForEach(InboxFilter.offered(advisorTab: state.advisorTab, chosen: filter)) {
            Text($0.title).tag($0)
          }
        }
        .pickerStyle(.segmented)
        .tint(Theme.secondary)
        .accessibilityIdentifier("inbox-filter")
        // The shared attention model's session count, as the sidebar, Dock and menu bar show.
        if let count = state.needsYouCount {
          Text("\(count) \(count == 1 ? "needs" : "need") you").font(.caption).foregroundStyle(
            Theme.brandAccent
          )
          .accessibilityIdentifier("inbox-needs-you-count")
        }
      }
      TextField("Search Inbox", text: $search)
        .textFieldStyle(.roundedBorder)
        .focused($focus, equals: .search)
        .onSubmit { focusList() }
        .accessibilityIdentifier("inbox-search")
      if state.failedSessionCount > 0 {
        HStack {
          Label(
            "Couldn\u{2019}t load inbox items from \(state.failedSessionCount) "
              + (state.failedSessionCount == 1 ? "session." : "sessions."),
            systemImage: "exclamationmark.triangle"
          )
          .foregroundStyle(Theme.failure)
          Spacer()
          if let retry = actions.retry { Button("Retry", action: retry) }
        }
        .font(.callout)
        .accessibilityIdentifier("inbox-load-error")
      }
      InboxFeedBanners(state: state, actions: actions, filter: shownFilter)
    }
    .padding(Theme.Spacing.medium)
  }

  /// The web's "Load more sessions": items of older sessions show once they load.
  private func loadMoreRow(_ loadMore: @escaping @MainActor () -> Void) -> some View {
    let title = state.isLoadingMoreSessions ? "Loading\u{2026}" : "Load more sessions"
    return Button(title, action: loadMore)
      .buttonStyle(.bordered)
      .disabled(state.isLoadingMoreSessions)
      .frame(maxWidth: .infinity, alignment: .leading)
      .listRowSeparator(.hidden)
      .accessibilityIdentifier("inbox-load-more")
  }

  private var emptyTitle: String {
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

  private var emptyDescription: String {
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
      select: {
        selection = item.id
        focusList()
      },
      isExpanded: Binding(
        get: { expanded.contains(item.id) },
        set: { if $0 { expanded.insert(item.id) } else { expanded.remove(item.id) } }),
      reply: Binding(get: { replies[item.id, default: ""] }, set: { replies[item.id] = $0 }),
      requestedReply: $requestedReply)
  }
}

extension InboxView {
  private func heading(markAll: (@MainActor () -> Void)?) -> some View {
    HStack(spacing: Theme.Spacing.small) {
      Text("Inbox").font(.title2)
        .accessibilityAddTraits(.isHeader)
      if !state.items.isEmpty {
        let summary = InboxTriage.summary(
          state.items, unreadSuggestions: state.unreadSuggestionCount,
          unreadSuggestionsCapped: state.unreadSuggestionsCapped)
        // A count badge as the system's lists draw one: secondary digits on a quiet capsule.
        Text("\(state.items.count)")
          .font(.callout.weight(.medium)).monospacedDigit()
          .foregroundStyle(.secondary)
          .padding(.horizontal, Theme.Spacing.small)
          .padding(.vertical, 2)
          .background(.quaternary, in: Capsule())
          .help(summary)
          .accessibilityLabel(summary)
          .accessibilityIdentifier("inbox-count")
      }
      if let markAll {
        Spacer()
        Button(markAllTitle, action: markAll)
          .disabled(markingAll)
          .accessibilityIdentifier("inbox-mark-all-read")
      }
    }
  }

  private var markAllTitle: String { search.isEmpty ? "Mark All as Read" : "Mark Matches as Read" }

  private func markAll(in filtered: [InboxItem]) -> (@MainActor () -> Void)? {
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
    return {
      for item in targets where item.kind == .unread {
        expanded.remove(item.id)
        replies.removeValue(forKey: item.id)
      }
      markingAll = true
      Task {
        await mark(targets, filter, wholeFilter)
        markingAll = false
      }
    }
  }

  private func paletteActions(for filtered: [InboxItem], markAll: (@MainActor () -> Void)?)
    -> [PagePaletteAction]
  {
    var commands = InboxFilter.offered(advisorTab: state.advisorTab, chosen: filter).map { choice in
      PagePaletteAction(
        "filter-\(choice.id)", "Inbox filter: \(choice.title)",
        symbol: "line.3.horizontal.decrease",
        detail: choice == shownFilter ? "Current filter" : "Inbox"
      ) { filter = choice }
    }
    if let markAll {
      commands.append(
        PagePaletteAction(
          "mark-all", markAllTitle, symbol: "envelope.open", detail: "Inbox", enabled: !markingAll,
          run: markAll))
    }
    return commands
      + filtered.flatMap { item in
        InboxPaletteActions.commands(for: item, actions: actions) {
          selection = item.id
          expanded.insert(item.id)
          requestedReply = item.id
        }
      }
  }
}

#if os(iOS)
  extension InboxView {
    private func approveInline(_ key: KeyPress, selected: InboxItem?) -> Bool {
      guard focus == .list, key.modifiers == .command, let selected, expanded.contains(selected.id),
        selected.inlineApproval != nil, selected.approvesDirectly,
        let decision = selected.decision, let respond = actions.respond
      else { return false }
      respond(decision, .approve)
      return true
    }
  }
#endif
