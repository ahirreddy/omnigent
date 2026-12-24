public import Foundation
import Observation
import OmnigentCoreFFI
public import OmnigentPlatform
import OmnigentWorkspaceUI

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

enum InboxNavigationKey { case next, previous, search, primary, open }

struct InboxFeed {
  let groups: [InboxTriage.Group]
  let selection: String?
  let expanded: Set<String>
  let now: Date?
  let actions: InboxActions
  let paging: InboxFeedPaging
  let row: (InboxItem) -> InboxRow
  var focusRequest = 0
  let commandReturnSends: Bool
  var navigate: ((InboxNavigationKey) -> Void)?
}

enum InboxItemAction {
  case approve, open, markRead

  static func options(for item: InboxItem, actions: InboxActions) -> [Self] {
    var options: [Self] = []
    if item.approvesDirectly, actions.respond != nil { options.append(.approve) }
    if actions.open != nil { options.append(.open) }
    if item.isUnread, actions.markRead != nil { options.append(.markRead) }
    return options
  }

  @MainActor func perform(on item: InboxItem, actions: InboxActions) {
    switch self {
    case .open: actions.open?(item)
    case .markRead: actions.markRead?(item)
    case .approve:
      if let card = item.decision { actions.respond?(card, .approve) }
    }
  }

  var symbol: String {
    switch self {
    case .approve: "checkmark"
    case .open: "arrow.up.forward.app"
    case .markRead: "envelope.open"
    }
  }
  var swipeTitle: String {
    switch self {
    case .approve: String(localized: "Approve")
    case .open: String(localized: "Open")
    case .markRead: String(localized: "Mark read")
    }
  }
  func isAvailable(for item: InboxItem, enabled: Bool) -> Bool {
    enabled && (self != .open || item.reply != .sending)
  }

  static func menuItems(
    for item: InboxItem, actions: InboxActions, enabled: Bool,
    perform: @escaping @MainActor (Self) -> Void
  ) -> [NativeMenuItem] {
    options(for: item, actions: actions)
      .filter { $0 != .approve }
      .map { option in
        NativeMenuItem(
          title: option.title(for: item), symbol: option.symbol,
          isEnabled: option.isAvailable(for: item, enabled: enabled)
        ) { perform(option) }
      }
  }

  func title(for item: InboxItem) -> String {
    switch self {
    case .approve: swipeTitle
    case .open:
      item.comment == nil ? String(localized: "Open session") : String(localized: "Open file")
    case .markRead: String(localized: "Mark as read")
    }
  }
}

/// The card buttons offered by the Inbox, addressed by the card and its revision.
enum InboxPaletteActions {
  static func commands(
    for item: InboxItem, actions: InboxActions, focusReply: @escaping @MainActor () -> Void
  ) -> [PagePaletteAction] {
    guard item.kind != .suggestion else { return [] }
    let name = item.automationFailure?.name ?? item.sessionTitle
    let key = "\(item.id)/\(item.sessionId)/\(item.date.timeIntervalSinceReferenceDate)"
    let sending = item.reply == .sending
    let open = item.automationFailure == nil ? actions.open : actions.openAutomation
    var commands: [PagePaletteAction] = []
    if let open {
      commands.append(
        PagePaletteAction(
          "open-\(key)", openTitle(item, name: name), symbol: "arrow.up.forward.app",
          detail: "Inbox",
          enabled: !sending
        ) { open(item) })
    }
    if item.isUnread, let read = actions.markRead {
      commands.append(
        PagePaletteAction(
          "read-\(key)", "Mark “\(name)” as read", symbol: "envelope.open", detail: "Inbox",
          enabled: !sending
        ) { read(item) })
    }
    if item.kind == .unread, item.canReply, item.reply != .sent, actions.reply != nil {
      commands.append(
        PagePaletteAction(
          "reply-\(key)", "Reply to “\(name)”…", symbol: "arrowshape.turn.up.left", detail: "Inbox",
          enabled: !sending, run: focusReply))
    }
    return commands
  }

  private static func openTitle(_ item: InboxItem, name: String) -> String {
    switch item.kind {
    case .automationFailure: "Open automation “\(name)”"
    case .approval, .question: "Open “\(name)” to respond"
    case .comment: "Open file in “\(name)”"
    case .suggestion, .unread: "Open “\(name)”"
    }
  }
}

/// Presentation order and stable selection, independent of transport state.
nonisolated enum InboxTriage {
  struct Group {
    let title: String
    var items: [InboxItem]
  }

  static func items(
    _ items: [InboxItem], filter: InboxFilter, search: String, now: Date = .now,
    calendar: Calendar = .current
  ) -> [InboxItem] {
    filteredGroups(items, filter: filter, search: search, now: now, calendar: calendar).flatMap(
      \.items)
  }

  static func filteredGroups(
    _ items: [InboxItem], filter: InboxFilter, search: String, now: Date,
    calendar: Calendar = .current
  ) -> [Group] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    if query.isEmpty && filter == .all { return groups(items, now: now, calendar: calendar) }
    let visible = items.filter { item in
      let matchesFilter: Bool
      switch filter {
      case .all: matchesFilter = true
      case .unread: matchesFilter = item.isUnread && !item.isUnresolved
      case .awaiting: matchesFilter = item.isUnresolved
      case .advisor: matchesFilter = item.suggestion?.isAdvisor == true
      }
      guard matchesFilter else { return false }
      guard !query.isEmpty else { return true }
      let text = [
        item.preview, item.sessionTitle, item.agentName, item.executionContext,
        item.decision?.title ?? "", item.comment?.author ?? "", item.comment?.path ?? "",
        item.comment?.body ?? "", item.suggestion?.title ?? "", item.suggestion?.body ?? "",
        item.automationFailure?.name ?? "", item.automationFailure?.reason ?? "",
      ]
      .joined(separator: " ")
      return text.localizedStandardContains(query)
    }
    return groups(visible, now: now, calendar: calendar)
  }

  /// The count pill's description, as the web: "2 approvals · 1 comment · 3 unread · 1 failed
  /// automation · 2 suggestions (1 unread)".
  static func summary(
    _ items: [InboxItem], unreadSuggestions: Int = 0, unreadSuggestionsCapped: Bool = false
  ) -> String {
    let requests = items.filter { $0.kind == .approval || $0.kind == .question }.count
    let comments = items.filter { $0.kind == .comment }.count
    let unread = items.filter { $0.kind == .unread }.count
    let failures = items.filter { $0.kind == .automationFailure }.count
    let suggestions = items.filter { $0.kind == .suggestion }.count
    var suggestionText: String?
    if suggestions > 0 {
      suggestionText = suggestions == 1 ? "1 suggestion" : "\(suggestions) suggestions"
      if unreadSuggestionsCapped {
        suggestionText? += " (\(unreadSuggestions)+ unread)"
      } else if unreadSuggestions > 0 {
        suggestionText? += " (\(unreadSuggestions) unread)"
      }
    }
    return [
      requests > 0 ? (requests == 1 ? "1 approval" : "\(requests) approvals") : nil,
      comments > 0 ? (comments == 1 ? "1 comment" : "\(comments) comments") : nil,
      unread > 0 ? "\(unread) unread" : nil,
      failures > 0
        ? (failures == 1 ? "1 failed automation" : "\(failures) failed automations") : nil,
      suggestionText,
    ]
    .compactMap { $0 }.joined(separator: " \u{00B7} ")
  }

  /// Newest first under the web's recency headers: "Just now" (five minutes), "Earlier today",
  /// "Yesterday", "This week" (six calendar days back) and "Older".
  static func groups(_ items: [InboxItem], now: Date = .now, calendar: Calendar = .current)
    -> [Group]
  {
    let today = calendar.startOfDay(for: now)
    let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
    let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
    func title(_ date: Date) -> String {
      if now.timeIntervalSince(date) < 5 * 60 { return "Just now" }
      if date >= today { return "Earlier today" }
      if date >= yesterday { return "Yesterday" }
      if date >= week { return "This week" }
      return "Older"
    }
    var groups: [Group] = []
    // A stable sort keeps same-time items in the adapter's order.
    let order = items.indices.sorted { first, second in
      let firstDate = items[first].date
      let secondDate = items[second].date
      return firstDate == secondDate ? first < second : firstDate > secondDate
    }
    for index in order {
      let item = items[index]
      let label = title(item.date)
      if groups.last?.title == label {
        groups[groups.count - 1].items.append(item)
      } else {
        groups.append(Group(title: label, items: [item]))
      }
    }
    return groups
  }

  static func selection(_ selected: String?, previous: [InboxItem], current: [InboxItem]) -> String?
  {
    if let retained = current.first(where: { $0.id == selected }) {
      let prior = previous.first { $0.id == selected }
      if prior?.isUnresolved != true || retained.isUnresolved { return retained.id }
    }
    let actionable = current.filter { $0.isUnresolved && !$0.isReadOnly }
    if let prior = previous.first(where: { $0.id == selected }), prior.decision == nil,
      let hydrated = actionable.first(where: { $0.sessionId == prior.sessionId })
    {
      return hydrated.id
    }
    if let selected, let index = previous.firstIndex(where: { $0.id == selected }) {
      let following = previous.dropFirst(index + 1).map(\.id)
      if let next = following.first(where: { id in actionable.contains { $0.id == id } }) {
        return next
      }
    }
    return actionable.first?.id ?? current.first?.id
  }

  static func move(_ selected: String?, by offset: Int, in items: [InboxItem]) -> String? {
    guard !items.isEmpty else { return nil }
    guard let index = items.firstIndex(where: { $0.id == selected }) else { return items.first?.id }
    return items[min(max(index + offset, 0), items.count - 1)].id
  }
}

final class InboxPane: NativeLayoutView {
  private let controller: InboxController
  private let observation = NativeObservation()
  private let background = ThemeBackdrop(.canvas, in: .init())
  private let column = NativeStack()
  private let heading = NativeStack(
    spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
  private let title = contentLabel("Inbox", font: NativeViewContext().font(.title2))
  private let count = contentLabel(
    "", font: NativeViewContext().font(.callout),
    color: .secondaryText, lines: 1)
  private let total = NativeStack(insets: .init(horizontal: Theme.Spacing.small, vertical: 2))
  private let mark = ContentAction("Mark All as Read", in: .init()) {}
  private let filter = NativeSlot(frame: .zero)
  private let needs = contentLabel("", font: NativeViewContext().font(.caption1), lines: 1)
  private let search = NativeSlot(frame: .zero)
  private let banners = NativeSlot(frame: .zero)
  private let list = NativeSlot(frame: .zero)
  private let placeholder = NativeSlot(frame: .zero)
  private var choices: [InboxFilter] = []
  private var context = NativeViewContext()

  init(_ source: InboxView, in environment: NativeViewContext) {
    controller = InboxController(source)
    super.init(frame: .zero)
    addSubview(background)
    addSubview(column)
    addSubview(placeholder)
    let first = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    first.append(title)
    total.append(count)
    first.append(total)
    first.appendSpace()
    first.append(mark)
    heading.append(first)
    let second = NativeStack(.horizontal, spacing: Theme.Spacing.small)
    #if os(macOS)
      second.append(filter)
    #else
      second.append(filter, share: 1)
    #endif
    title.configureAccessibility(role: .header)
    second.append(needs)
    heading.append(second)
    heading.append(search)
    heading.append(banners)
    column.append(heading)
    column.append(list, share: 1)
    #if os(macOS)
      let hints = contentLabel(
        "J / K  Move    Return  Open    E or ⌘Return  Approve    E  Mark read    /  Search",
        font: environment.font(.caption1), color: .secondaryText)
      hints.identify("inbox-keyboard-hints")
      column.append(
        NativeStack(insets: .init(Theme.Spacing.small), alignment: .center, views: [hints]))
    #endif
    count.identify("inbox-count")
    mark.identify("inbox-mark-all-read")
    needs.identify("inbox-needs-you-count")
    show(source, in: environment)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ source: InboxView, in environment: NativeViewContext) {
    context = environment
    context.presentationAnchor = self
    background.configure(.canvas, in: context)
    controller.apply(source)
    styleHeader()
    context.pagePaletteActions(on: self) { [weak controller] in
      guard let controller else { return [] }
      return controller.paletteActions(
        for: controller.filtered,
        markAll: controller.markAll(in: controller.filtered))
    }
    observation.bind { [controller] in
      Inputs(controller)
    } update: { [weak self] _ in
      self?.render()
    }
  }

  private struct Inputs: Equatable {
    let filter: InboxFilter
    let search: String
    let selection: String?
    let expanded: Set<String>
    let requestedReply: String?
    let markingAll: Bool
    let commandReturn: Bool
    let searchFocused: Bool
    let focus: Int

    init(_ controller: InboxController) {
      filter = controller.filter
      search = controller.search
      selection = controller.selection
      expanded = controller.expanded
      requestedReply = controller.requestedReply
      markingAll = controller.markingAll
      commandReturn = controller.commandReturn.value
      searchFocused = controller.searchFocused
      focus = controller.listFocusRequest
    }
  }

  private func styleHeader() {
    let state = controller.state
    title.font = context.font(.title2)
    total.isHidden = state.items.isEmpty
    count.font = context.font(.callout, weight: .medium)
    count.setContent(String(state.items.count))
    let summary = InboxTriage.summary(
      state.items, unreadSuggestions: state.unreadSuggestionCount,
      unreadSuggestionsCapped: state.unreadSuggestionsCapped)
    count.explain(summary)
    count.configureAccessibility(label: summary)
    total.setSurface(background: .quaternaryFill, cornerRadius: 9)
    needs.isHidden = state.needsYouCount == nil
    needs.font = context.font(.caption1)
    needs.textColor = Theme.brandAccent.resolve(in: context)
    if let value = state.needsYouCount {
      needs.setContent("\(value) \(value == 1 ? "needs" : "need") you")
    }
  }

  private func render() {
    #if DEBUG
      RenderTally.count("inbox")
    #endif
    let feed = controller.feed()
    let text = controller.value(\.search)
    let query = SearchField(
      "Search Inbox", text: text, identifier: "inbox-search",
      isFocused: controller.value(\.searchFocused), submit: controller.focusList)
    search.mount(query, in: context)
    showFilters()
    updateMarkButton()
    banners.content = InboxFeedBanners(
      state: controller.state, actions: controller.actions, filter: controller.shownFilter
    ).makeView(in: context)
    banners.isHidden = banners.content == nil
    list.mount(feed, in: context)
    placeholder.content = controller.filtered.isEmpty ? emptyState() : nil
    placeholder.isHidden = placeholder.content == nil
    column.invalidateMeasurement()
  }

  private func showFilters() {
    let options = controller.offered
    guard choices != options else { return }
    choices = options
    let index = NativeValue(
      get: { [controller] in options.firstIndex(of: controller.shownFilter) ?? 0 },
      set: { [controller] index in
        if options.indices.contains(index) { controller.filter = options[index] }
      })
    let control = ContentSegments(
      "Filter", labels: options.map(\.title), selection: index, in: context)
    control.content?.identify("inbox-filter")
    filter.content = control
  }

  private func updateMarkButton() {
    let markAll = controller.markAll(in: controller.filtered)
    mark.invoke = markAll ?? {}
    mark.isHidden = markAll == nil
    mark.isEnabled = context.isEnabled && !controller.markingAll
    let label = controller.markAllTitle
    #if os(macOS)
      mark.title = label
    #else
      mark.configuration?.title = label
    #endif
    mark.configureAccessibility(label: label)
  }

  private func emptyState() -> NativeView? {
    let state = controller.state
    let searching = !controller.search.isEmpty
    if state.isAssembling || (controller.shownFilter == .advisor && state.advisorTab == .loading),
      !searching
    {
      return LoadingCaptionView(title: "Loading inbox…").named("inbox-loading")
    }
    guard state.failedSessionCount == 0 || searching else { return nil }
    let message = NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.large),
      alignment: .center)
    message.append(contentIcon("tray", size: 28))
    message.append(
      contentLabel(
        searching ? "No matching items" : controller.emptyTitle,
        font: context.font(.headline)))
    message.append(
      contentLabel(
        controller.emptyDescription, font: context.font(.body),
        color: .secondaryText))
    return message
  }

  override func arrange(in rect: CGRect) {
    background.place(in: rect)
    let width = min(rect.width, Theme.inboxWidth)
    column.place(
      in: CGRect(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height))
    if !placeholder.isHidden {
      let height = heading.contentSizeThatFits(width: width).height
      let body = rect.divided(atDistance: height, from: .minYEdge).remainder
      let size = placeholder.contentSizeThatFits(width: width)
      let labelHeight = min(body.height, max(60, size.height))
      placeholder.place(
        in: CGRect(
          x: rect.midX - width / 2, y: body.midY - labelHeight / 2,
          width: width, height: labelHeight))
    }
  }
}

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
