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
struct InboxFeed: NativeControlConfiguration {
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
  typealias Coordinator = Void
  typealias Control = InboxFeedList
  func makeControl(context: Context) -> InboxFeedList { InboxFeedList(frame: .zero) }
  func refresh(_ view: InboxFeedList, context: Context) {
    view.show(self, environment: context.environment)
  }
  static func releaseControl(_ view: InboxFeedList, coordinator: ()) { view.stopClock() }
  func measure(_ proposal: ControlSizeLimit, control view: InboxFeedList, context: Context)
    -> CGSize?
  {
    #if os(macOS)
      let size = CGSize(width: proposal.width ?? 10, height: proposal.height ?? 10)
      return size.width.isFinite && size.height.isFinite ? size : nil
    #else
      return nil
    #endif
  }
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
    case .approve: if let card = item.decision { actions.respond?(card, .approve) }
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
    options(for: item, actions: actions).filter { $0 != .approve }.map { option in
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
    let query = search.trimmed
    if query.isEmpty && filter == .all { return groups(items, now: now, calendar: calendar) }
    let visible = items.filter { item in
      let matchesFilter =
        switch filter {
        case .all: true
        case .unread: item.isUnread && !item.isUnresolved
        case .awaiting: item.isUnresolved
        case .advisor: item.suggestion?.isAdvisor == true
        }
      guard matchesFilter else { return false }
      guard !query.isEmpty else { return true }
      return [
        item.preview, item.sessionTitle, item.agentName, item.executionContext,
        item.decision?.title ?? "", item.comment?.author ?? "", item.comment?.path ?? "",
        item.comment?.body ?? "", item.suggestion?.title ?? "", item.suggestion?.body ?? "",
        item.automationFailure?.name ?? "", item.automationFailure?.reason ?? "",
      ].joined(separator: " ").localizedStandardContains(query)
    }
    return groups(visible, now: now, calendar: calendar)
  }
  static func summary(
    _ items: [InboxItem], unreadSuggestions: Int = 0, unreadSuggestionsCapped: Bool = false
  ) -> String {
    let requests = items.count { $0.kind == .approval || $0.kind == .question }
    let comments = items.count { $0.kind == .comment }
    let unread = items.count { $0.kind == .unread }
    let failures = items.count { $0.kind == .automationFailure }
    let suggestions = items.count { $0.kind == .suggestion }
    var suggestionText =
      suggestions > 0 ? (suggestions == 1 ? "1 suggestion" : "\(suggestions) suggestions") : nil
    if suggestions > 0, unreadSuggestionsCapped || unreadSuggestions > 0 {
      suggestionText? += " (\(unreadSuggestions)\(unreadSuggestionsCapped ? "+" : "") unread)"
    }
    return [
      requests > 0 ? (requests == 1 ? "1 approval" : "\(requests) approvals") : nil,
      comments > 0 ? (comments == 1 ? "1 comment" : "\(comments) comments") : nil,
      unread > 0 ? "\(unread) unread" : nil,
      failures > 0
        ? (failures == 1 ? "1 failed automation" : "\(failures) failed automations") : nil,
      suggestionText,
    ].compactMap(\.self).joined(separator: " \u{00B7} ")
  }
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
      return date >= week ? "This week" : "Older"
    }
    var groups: [Group] = []
    let order = items.indices.sorted {
      items[$0].date == items[$1].date ? $0 < $1 : items[$0].date > items[$1].date
    }
    for index in order {
      let (item, label) = (items[index], title(items[index].date))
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
private final class InboxPane: NativeLayoutView {
  private let controller: InboxController
  private let observation = NativeObservation()
  private let background = ThemeBackdrop(.canvas, in: .init())
  private let column = NativeStack()
  private let heading = NativeStack(
    spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium))
  private let title = contentLabel("Inbox", font: NativeViewContext().font(.title2))
  private let count = contentLabel(
    "", font: NativeViewContext().font(.callout), color: .secondaryText, lines: 1)
  private let total = NativeStack(insets: .init(horizontal: Theme.Spacing.small, vertical: 2))
  private let mark = ContentAction("Mark All as Read", in: .init()) {}
  private let filter = NativeSlot()
  private let needs = contentLabel("", font: NativeViewContext().font(.caption1), lines: 1)
  private let (search, banners, list, placeholder) = (
    NativeSlot(), NativeSlot(), NativeSlot(), NativeSlot()
  )
  private var choices: [InboxFilter] = []
  private var ctx = NativeViewContext()
  init(_ source: InboxView, in env: NativeViewContext) {
    controller = InboxController(source)
    super.init(frame: .zero)
    addSubviews([background, column, placeholder])
    total.setViews([count])
    let first = hRow(Theme.Spacing.small, [title, total])
    first.appendSpace()
    first.append(mark)
    title.configureAccessibility(role: .header)
    let second = hRow(Theme.Spacing.small, [])
    heading.setViews([first, second, search, banners])
    column.append(heading)
    column.append(list, share: 1)
    #if os(macOS)
      second.setViews([filter, needs])
      let hints = env.muted(
        "J / K  Move    Return  Open    E or ⌘Return  Approve    E  Mark read    /  Search",
        style: .caption1
      ).named("inbox-keyboard-hints")
      column.append(vCol(0, insets: .init(Theme.Spacing.small), alignment: .center, [hints]))
    #else
      second.append(filter, share: 1)
      second.append(needs)
    #endif
    count.identify("inbox-count")
    mark.identify("inbox-mark-all-read")
    needs.identify("inbox-needs-you-count")
    show(source, in: env)
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(_ source: InboxView, in env: NativeViewContext) {
    ctx = env.setting(\.presentationAnchor, self)
    background.configure(.canvas, in: ctx)
    controller.apply(source)
    styleHeader()
    ctx.pagePaletteActions(on: self) { [weak controller] in
      guard let controller else { return [] }
      return controller.paletteActions(
        for: controller.filtered, markAll: controller.markAll(in: controller.filtered))
    }
    observation.bind(
      { [controller] in Inputs(controller) }, update: { [weak self] _ in self?.render() })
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
    init(_ c: InboxController) {
      (filter, search, selection, expanded, requestedReply) = (
        c.filter, c.search, c.selection, c.expanded, c.requestedReply
      )
      (markingAll, commandReturn, searchFocused, focus) = (
        c.markingAll, c.commandReturn.value, c.searchFocused, c.listFocusRequest
      )
    }
  }
  private func styleHeader() {
    let state = controller.state
    (title.font, total.isHidden, count.font) = (
      ctx.font(.title2), state.items.isEmpty, ctx.font(.callout, weight: .medium)
    )
    count.setContent(String(state.items.count))
    let summary = InboxTriage.summary(
      state.items, unreadSuggestions: state.unreadSuggestionCount,
      unreadSuggestionsCapped: state.unreadSuggestionsCapped)
    count.explain(summary)
    count.configureAccessibility(label: summary)
    total.setSurface(background: .quaternaryFill, cornerRadius: 9)
    (needs.isHidden, needs.font, needs.textColor) = (
      state.needsYouCount == nil, ctx.font(.caption1), Theme.brandAccent.resolve(in: ctx)
    )
    if let value = state.needsYouCount {
      needs.setContent("\(value) \(value == 1 ? "needs" : "need") you")
    }
  }
  private func render() {
    #if DEBUG
      RenderTally.count("inbox")
    #endif
    let feed = controller.feed()
    search.mount(
      SearchField(
        "Search Inbox", text: controller.value(\.search), identifier: "inbox-search",
        isFocused: controller.value(\.searchFocused), submit: controller.focusList), in: ctx)
    showFilters()
    let markAll = controller.markAll(in: controller.filtered)
    (mark.invoke, mark.isHidden, mark.isEnabled) = (
      markAll ?? {}, markAll == nil, ctx.isEnabled && !controller.markingAll
    )
    mark.setPresentation(title: controller.markAllTitle)
    mark.configureAccessibility(label: controller.markAllTitle)
    banners.display(
      inboxFeedBanners(
        state: controller.state, actions: controller.actions, filter: controller.shownFilter,
        in: ctx))
    list.mount(feed, in: ctx)
    placeholder.display(controller.filtered.isEmpty ? emptyState() : nil)
    column.invalidateMeasurement()
  }
  private func showFilters() {
    let options = controller.offered
    guard choices != options else { return }
    choices = options
    let index = NativeValue(
      { [controller] in options.firstIndex(of: controller.shownFilter) ?? 0 },
      { [controller] in if options.indices.contains($0) { controller.filter = options[$0] } })
    let control = ContentSegments("Filter", labels: options.map(\.title), selection: index, in: ctx)
    control.content?.identify("inbox-filter")
    filter.content = control
  }
  private func emptyState() -> NativeView? {
    let (state, searching) = (controller.state, !controller.search.isEmpty)
    if state.isAssembling || (controller.shownFilter == .advisor && state.advisorTab == .loading),
      !searching
    {
      return LoadingCaptionView(title: "Loading inbox…").named("inbox-loading")
    }
    guard state.failedSessionCount == 0 || searching else { return nil }
    return vCol(
      Theme.Spacing.small, insets: .init(Theme.Spacing.large), alignment: .center,
      [
        contentIcon("tray", size: 28),
        contentLabel(
          searching ? "No matching items" : controller.emptyTitle, font: ctx.font(.headline)),
        ctx.muted(controller.emptyDescription, style: .body),
      ])
  }
  override func arrange(in rect: CGRect) {
    background.place(in: rect)
    let width = min(rect.width, Theme.inboxWidth)
    column.place(x: rect.midX - width / 2, y: rect.minY, width: width, height: rect.height)
    if !placeholder.isHidden {
      let height = heading.contentSizeThatFits(width: width).height
      let body = rect.divided(atDistance: height, from: .minYEdge).remainder
      let labelHeight = min(
        body.height, max(60, placeholder.contentSizeThatFits(width: width).height))
      placeholder.place(
        x: rect.midX - width / 2, y: body.midY - labelHeight / 2, width: width, height: labelHeight)
    }
  }
}
/// Keyboard and touch triage list keeping read state separate from pending requests.
public struct InboxView {
  let state: InboxViewState
  let actions: InboxActions
  let store: UserDefaults
  static let filterKey = "omnigent.inbox.filter"
  /// Creates the Inbox from adapter state and supported actions.
  public init(state: InboxViewState, actions: InboxActions, store: UserDefaults = .standard) {
    (self.state, self.actions, self.store) = (state, actions, store)
  }
  /// Creates the list, search, and filter controls.
  public func makeView(in context: NativeViewContext = .init()) -> NativeView {
    InboxPane(self, in: context)
  }
  /// Applies new items while preserving filters, selection, and reply drafts.
  public func update(_ view: NativeView, in context: NativeViewContext) {
    (view as? InboxPane)?.show(self, in: context)
  }
}
@Observable
private final class InboxController {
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
  var shownFilter: InboxFilter { InboxFilter.effective(filter, advisorTab: state.advisorTab) }
  var offered: [InboxFilter] { InboxFilter.offered(advisorTab: state.advisorTab, chosen: filter) }
  func value<Value>(_ path: ReferenceWritableKeyPath<InboxController, Value>) -> NativeValue<Value>
  {
    NativeValue({ self[keyPath: path] }, { self[keyPath: path] = $0 })
  }
  func apply(_ next: InboxView) {
    model = next
    filterGroups()
  }
  private func filterGroups() {
    (lastSearch, lastFilter) = (search, shownFilter)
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
    case .primary:
      guard let item = selected else { return }
      if item.approvesDirectly, let card = item.decision {
        actions.respond?(card, .approve)
      } else if !item.isUnresolved, item.isUnread {
        actions.markRead?(item)
      }
    case .open: if let selected { actions.open?(selected) }
    }
  }
  var emptyTitle: String {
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
  private func row(_ item: InboxItem) -> InboxRow {
    InboxRow(
      item: item, now: state.now, actions: actions, isSelected: selection == item.id,
      select: { [self] in
        selection = item.id
        focusList()
      },
      isExpanded: NativeValue(
        { [self] in expanded.contains(item.id) },
        { [self] in if $0 { expanded.insert(item.id) } else { expanded.remove(item.id) } }),
      reply: NativeValue(
        { [self] in replies[item.id, default: ""] }, { [self] in replies[item.id] = $0 }),
      requestedReply: value(\.requestedReply))
  }
  var markAllTitle: String { search.isEmpty ? "Mark All as Read" : "Mark Matches as Read" }
  func markAll(in filtered: [InboxItem]) -> (@MainActor () -> Void)? {
    guard let mark = actions.markAllRead, shownFilter != .awaiting else { return nil }
    let (targets, wholeFilter) = (filtered.filter(\.canMarkInBulk), search.isEmpty)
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
      + filtered.flatMap { item -> [PagePaletteAction] in
        guard item.kind != .suggestion else { return [] }
        let name = item.automationFailure?.name ?? item.sessionTitle
        let key = "\(item.id)/\(item.sessionId)/\(item.date.timeIntervalSinceReferenceDate)"
        let sending = item.reply == .sending
        var result: [PagePaletteAction] = []
        if let open = item.automationFailure == nil ? actions.open : actions.openAutomation {
          let title =
            switch item.kind {
            case .automationFailure: "Open automation “\(name)”"
            case .approval, .question: "Open “\(name)” to respond"
            case .comment: "Open file in “\(name)”"
            case .suggestion, .unread: "Open “\(name)”"
            }
          result.append(
            PagePaletteAction(
              "open-\(key)", title, symbol: "arrow.up.forward.app", detail: "Inbox",
              enabled: !sending
            ) { open(item) })
        }
        if item.isUnread, let read = actions.markRead {
          result.append(
            PagePaletteAction(
              "read-\(key)", "Mark “\(name)” as read", symbol: "envelope.open", detail: "Inbox",
              enabled: !sending
            ) { read(item) })
        }
        if item.kind == .unread, item.canReply, item.reply != .sent, actions.reply != nil {
          result.append(
            PagePaletteAction(
              "reply-\(key)", "Reply to “\(name)”…", symbol: "arrowshape.turn.up.left",
              detail: "Inbox", enabled: !sending
            ) { [self] in
              selection = item.id
              expanded.insert(item.id)
              requestedReply = item.id
            })
        }
        return result
      }
  }
}
private nonisolated enum InboxFeedSection: Hashable, Sendable {
  case date(String)
  case paging
}
private nonisolated enum InboxFeedRow: Hashable, Sendable {
  case summary(String)
  case reply(String)
  case approval(String)
  case detail(String)
  case paging
  var reuseID: String {
    switch self {
    case .summary: "inbox-summary"
    case .reply: "inbox-reply"
    case .approval: "inbox-approval"
    case .detail: "inbox-content"
    case .paging: "inbox-paging"
    }
  }
  var itemID: String? {
    switch self {
    case .summary(let id), .reply(let id), .approval(let id), .detail(let id): id
    case .paging: nil
    }
  }
}
final class InboxFeedList: NativeLayoutView {
  private let list: NativeListView<InboxFeedSection, InboxFeedRow>
  private var feed: InboxFeed?
  private var environment = NativeViewContext()
  private var items: [String: InboxItem] = [:]
  private var approvals: [String: DecisionSummary] = [:]
  private var reviewed: [String: String] = [:]
  private var style: InboxSummaryStyle?
  private var colors: [NativeColor] = []
  private var clock: Timer?
  private var pendingFocus = false
  #if os(iOS)
    private var pendingUpdate: (InboxFeed, NativeViewContext)?
    private var resizingRow = false
  #endif
  override init(frame: CGRect) {
    list = NativeListView(style: .plain, scrolls: true, rowHeight: .automatic(estimated: 78))
    super.init(frame: frame)
    (list.floatsGroupRows, list.preserveScrollAnchor, list.selectionMode, list.highlightStyle) = (
      true, true, .none, .none
    )
    list.allowsInnerControlFocus = true
    list.isAnchorCandidate = { if case .paging = $0 { false } else { true } }
    configurePlatformTable()
    list.reuseID = \.reuseID
    list.makeRow = { [weak self] in self?.makeRowView(for: $0) ?? NativeView(frame: .zero) }
    list.configureRow = { [weak self] view, row, state in
      self?.configure(view, for: row, width: state.width)
    }
    list.onWidthChanged = { view, width in
      (view as? InboxSummaryButton)?.measure(width)
      (view as? InboxAutoSizedRow)?.updateWidth(width)
    }
    list.onKeyDown = { [weak self] in self?.handleKey($0) == true }
    list.contextMenu = { [weak self] in
      self?.listActions(for: $0, swipe: false) { $0 != .approve } ?? []
    }
    list.leadingSwipeActions = { [weak self] in
      self?.listActions(for: $0, swipe: true) { $0 != .markRead } ?? []
    }
    list.trailingSwipeActions = { [weak self] in
      self?.listActions(for: $0, swipe: true) { $0 == .markRead } ?? []
    }
    list.attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached, self.pendingFocus { self.requestListFocus() }
      if attached { self.updateClock() } else { self.stopClock() }
    }
    addSubview(list)
  }
  func show(_ next: InboxFeed, environment: NativeViewContext) {
    if deferShowIfEditing(next, environment: environment) { return }
    applyFeed(next, environment: environment)
  }
  private func applyFeed(_ next: InboxFeed, environment: NativeViewContext) {
    let (prior, priorItems) = (feed, items)
    (feed, self.environment) = (next, environment)
    let nextStyle = InboxSummaryStyle(environment)
    let nextColors = [Theme.selection, Theme.warning, Theme.failure, Theme.secondary].map {
      $0.resolve(in: environment)
    }
    let redraw = nextStyle != style || nextColors != colors || prior?.now != next.now
    (style, colors) = (nextStyle, nextColors)
    let selectionChanged = next.selection != prior?.selection
    var nextItems: [String: InboxItem] = [:]
    approvals = [:]
    var nextSections: [NativeListSection<InboxFeedSection, InboxFeedRow>] = []
    for group in next.groups {
      var sectionRows: [InboxFeedRow] = []
      for item in group.items {
        nextItems[item.id] = item
        sectionRows.append(.summary(item.id))
        if next.expanded.contains(item.id) { sectionRows.append(detailRow(for: item)) }
      }
      nextSections.append(
        NativeListSection(
          id: .date(group.title), header: group.title.isEmpty ? nil : .title(group.title),
          rows: sectionRows))
    }
    items = nextItems
    reviewed = reviewed.filter {
      next.expanded.contains($0.key) && items[$0.key]?.decision?.id == $0.value
    }
    if !next.paging.isEmpty { nextSections.append(NativeListSection(id: .paging, rows: [.paging])) }
    let savedFocus = selectionChanged ? nil : captureEditingReply()
    list.preserveScrollAnchor = !selectionChanged
    let structureChanged = list.sections != nextSections
    if structureChanged {
      list.apply(sections: nextSections)
    } else {
      refreshVisible(next, prior: prior, priorItems: priorItems, redraw: redraw)
    }
    if structureChanged, let savedFocus {
      restoreEditingReply(savedFocus, expectedSelection: next.selection)
    }
    if selectionChanged, let id = next.selection { list.reveal(.summary(id), position: .nearest) }
    if prior?.focusRequest != next.focusRequest, next.focusRequest > 0 { requestListFocus() }
    updateClock()
  }
  private func detailRow(for item: InboxItem) -> InboxFeedRow {
    if let decision = item.decision, reviewed[item.id] != decision.id,
      let summary = InboxApprovalRowView.inlineSummary(for: item, environment: environment)
    {
      approvals[item.id] = summary
      return .approval(item.id)
    }
    return item.hasReplyDetail && !item.isUnresolved ? .reply(item.id) : .detail(item.id)
  }
  private func refreshVisible(
    _ next: InboxFeed, prior: InboxFeed?, priorItems: [String: InboxItem], redraw: Bool
  ) {
    let width = currentWidth
    for section in list.sections {
      for row in section.rows {
        guard let view = list.visibleRowView(for: row) else { continue }
        if case .summary(let id) = row, let prior, !redraw, priorItems[id] == items[id],
          (prior.selection == id) == (next.selection == id),
          prior.expanded.contains(id) == next.expanded.contains(id),
          (prior.actions.open == nil) == (next.actions.open == nil),
          (prior.actions.markRead == nil) == (next.actions.markRead == nil),
          (prior.actions.respond == nil) == (next.actions.respond == nil)
        {
          continue
        }
        configure(view, for: row, width: width)
      }
    }
  }
  private func makeRowView(for key: String) -> NativeView {
    let view: NativeView =
      switch key {
      case "inbox-summary": InboxSummaryButton(frame: .zero)
      case "inbox-reply": InboxReplyRowView(frame: .zero)
      case "inbox-approval": InboxApprovalRowView(frame: .zero)
      case "inbox-paging": InboxPagingCell(frame: .zero)
      default: InboxExpandedCell(frame: .zero)
      }
    observeRowResize(view)
    return view
  }
  private func configure(_ view: NativeView, for row: InboxFeedRow, width: CGFloat) {
    guard let feed else { return }
    switch row {
    case .summary(let id):
      guard let item = items[id], let button = view as? InboxSummaryButton else { return }
      button.show(item, feed: feed, environment: environment, width: width)
      button.toggle = { [weak self] in
        if let cur = self?.items[$0] { self?.feed?.row(cur).toggle() }
      }
      button.perform = { [weak self] in self?.performAction($1, on: $0) == true }
    case .reply(let id):
      guard let item = items[id], let cell = view as? InboxReplyRowView else { return }
      cell.show(
        feed.row(item), environment: environment, commandReturnSends: feed.commandReturnSends,
        width: width)
    case .approval(let id):
      guard let item = items[id], let summary = approvals[id],
        let cell = view as? InboxApprovalRowView
      else { return }
      cell.show(feed.row(item), content: summary, environment: environment, width: width) {
        [weak self] in
        guard let self, let current = self.feed, let card = self.items[id]?.decision else { return }
        self.reviewed[id] = card.id
        self.applyFeed(current, environment: self.environment)
      }
    case .detail(let id):
      guard let item = items[id], let cell = view as? InboxExpandedCell else { return }
      var detailRow = feed.row(item)
      detailRow.reviewingDecision = reviewed[id] != nil
      cell.show(detailRow, environment: environment, width: width)
    case .paging:
      (view as? InboxPagingCell)?.show(feed.paging, environment: environment, width: width)
    }
  }
  @discardableResult
  private func performAction(_ option: InboxItemAction, on id: String) -> Bool {
    guard let actions = feed?.actions, let item = items[id],
      InboxItemAction.options(for: item, actions: actions).contains(option),
      option.isAvailable(for: item, enabled: true)
    else { return false }
    option.perform(on: item, actions: actions)
    return true
  }
  private func listActions(
    for row: InboxFeedRow, swipe: Bool, include: (InboxItemAction) -> Bool
  ) -> [NativeListAction] {
    guard let id = row.itemID, let item = items[id], let actions = feed?.actions else { return [] }
    return InboxItemAction.options(for: item, actions: actions).filter(include).map { option in
      NativeListAction(
        title: swipe ? option.swipeTitle : option.title(for: item), symbol: option.symbol,
        isEnabled: option.isAvailable(for: item, enabled: environment.isEnabled)
      ) { [weak self] in _ = self?.performAction(option, on: id) }
    }
  }
  private func handleKey(_ key: NativeListKey) -> Bool {
    guard let navigate = feed?.navigate, isListFocused else { return false }
    switch key {
    case .down, .character("j"): navigate(.next)
    case .up, .character("k"): navigate(.previous)
    case .activate: navigate(.open)
    case .character("/"): navigate(.search)
    case .character("e"): navigate(.primary)
    default: return false
    }
    return true
  }
  private func requestListFocus() {
    if list.isAttachedToWindow {
      pendingFocus = false
      list.requestFocus()
    } else {
      pendingFocus = true
    }
  }
  func stopClock() {
    clock?.invalidate()
    clock = nil
  }
  private func updateClock() {
    guard feed?.now == nil, list.isAttachedToWindow else {
      stopClock()
      return
    }
    guard clock == nil else { return }
    clock = makeMainTimer(interval: 60, tolerance: 6) { [weak self] in
      guard let self, self.isWindowVisible else { return }
      let width = self.currentWidth
      for section in self.list.sections {
        for row in section.rows {
          if case .summary = row, let view = self.list.visibleRowView(for: row) {
            self.configure(view, for: row, width: width)
          }
        }
      }
    }
  }
  #if os(macOS)
    private var currentWidth: CGFloat { list.tableView.tableColumns.first?.width ?? bounds.width }
    private var isListFocused: Bool {
      unsafe list.tableView.window?.firstResponder === list.tableView
    }
    private var isWindowVisible: Bool { unsafe list.tableView.window?.isVisible == true }
    private func configurePlatformTable() { list.tableView.identify("inbox-feed") }
    private func deferShowIfEditing(_ next: InboxFeed, environment: NativeViewContext) -> Bool {
      false
    }
    private func captureEditingReply() -> (id: String, range: NSRange)? { nil }
    private func restoreEditingReply(
      _ saved: (id: String, range: NSRange), expectedSelection: String?
    ) {}
    private func observeRowResize(_ view: NativeView) {}
  #else
    private var currentWidth: CGFloat { list.tableView.bounds.width }
    private var isListFocused: Bool { list.tableView.isFirstResponder }
    private var isWindowVisible: Bool { list.isAttachedToWindow }
    private func configurePlatformTable() {
      list.tableView.identify("inbox")
      list.tableView.keyboardDismissMode = .interactive
    }
    private func deferShowIfEditing(_ next: InboxFeed, environment: NativeViewContext) -> Bool {
      if pendingUpdate != nil {
        pendingUpdate = (next, environment)
        return true
      }
      guard captureEditingReply() != nil else { return false }
      pendingUpdate = (next, environment)
      Task { @MainActor [weak self] in
        guard let self, let (queued, queuedEnv) = self.pendingUpdate else { return }
        self.pendingUpdate = nil
        self.applyFeed(queued, environment: queuedEnv)
      }
      return true
    }
    private func captureEditingReply() -> (id: String, range: NSRange)? {
      for section in list.sections {
        for row in section.rows {
          if case .reply(let id) = row,
            let cell = list.visibleRowView(for: row) as? InboxReplyRowView,
            let range = cell.editingRange
          {
            return (id, range)
          }
        }
      }
      return nil
    }
    private func restoreEditingReply(
      _ saved: (id: String, range: NSRange), expectedSelection: String?
    ) {
      Task { @MainActor [weak self] in
        guard let self, self.feed?.selection == expectedSelection,
          let cell = self.list.visibleRowView(for: .reply(saved.id)) as? InboxReplyRowView
        else { return }
        cell.restoreEditing(at: saved.range)
      }
    }
    private func observeRowResize(_ view: NativeView) {
      (view as? InboxAutoSizedRow)?.onHeightChange = { [weak self] in
        guard let self, !self.resizingRow, self.list.isAttachedToWindow else { return }
        self.resizingRow = true
        Task { @MainActor [weak self] in
          guard let self else { return }
          self.resizingRow = false
          self.list.invalidateRowHeights()
        }
      }
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if let key = presses.first?.key, key.keyCode == .keyboardReturnOrEnter,
        key.modifierFlags == .command, let feed, let id = feed.selection,
        feed.expanded.contains(id), let item = items[id],
        InboxApprovalRowView.inlineSummary(for: item, environment: environment) != nil,
        item.approvesDirectly, let decision = item.decision, let respond = feed.actions.respond
      {
        respond(decision, .approve)
        return
      }
      super.pressesBegan(presses, with: event)
    }
  #endif
}
