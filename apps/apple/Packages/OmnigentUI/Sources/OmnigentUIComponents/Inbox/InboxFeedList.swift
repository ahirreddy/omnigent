import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

nonisolated enum InboxFeedSection: Hashable, Sendable {
  case date(String)
  case paging
}

nonisolated enum InboxFeedRow: Hashable, Sendable {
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

extension InboxFeed: NativeControlConfiguration {
  typealias Coordinator = Void
  typealias Control = InboxFeedList

  func makeControl(context: Context) -> InboxFeedList { InboxFeedList(frame: .zero) }
  func refresh(_ view: InboxFeedList, context: Context) {
    view.show(self, environment: context.environment)
  }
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
  static func releaseControl(_ view: InboxFeedList, coordinator: ()) { view.stopClock() }
}

/// Cross-platform grouped Inbox triage feed backed by ``NativeListView``.
final class InboxFeedList: NativeLayoutView {
  let list: NativeListView<InboxFeedSection, InboxFeedRow>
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
    list.floatsGroupRows = true
    list.preserveScrollAnchor = true
    list.isAnchorCandidate = {
      if case .paging = $0 { return false }
      return true
    }
    list.selectionMode = .none
    list.highlightStyle = .none
    list.allowsInnerControlFocus = true
    #if os(macOS)
      list.tableView.identify("inbox-feed")
    #else
      list.tableView.identify("inbox")
      list.tableView.keyboardDismissMode = .interactive
    #endif

    list.reuseID = \.reuseID
    list.makeRow = { [weak self] key in self?.makeRowView(for: key) ?? NativeView(frame: .zero) }
    list.configureRow = { [weak self] view, row, state in
      self?.configure(view, for: row, width: state.width)
    }
    list.onWidthChanged = { view, width in
      (view as? InboxSummaryButton)?.measure(width)
      (view as? InboxAutoSizedRow)?.updateWidth(width)
    }
    list.onKeyDown = { [weak self] key in self?.handleKey(key) == true }
    list.contextMenu = { [weak self] row in
      self?.listActions(for: row, swipe: false) { $0 != .approve } ?? []
    }
    list.leadingSwipeActions = { [weak self] row in
      self?.listActions(for: row, swipe: true) { $0 != .markRead } ?? []
    }
    list.trailingSwipeActions = { [weak self] row in
      self?.listActions(for: row, swipe: true) { $0 == .markRead } ?? []
    }
    list.attachmentDidChange = { [weak self] attached in
      guard let self else { return }
      if attached, self.pendingFocus { self.requestListFocus() }
      if attached { self.updateClock() } else { self.stopClock() }
    }
    addSubview(list)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func show(_ next: InboxFeed, environment: NativeViewContext) {
    #if os(iOS)
      if pendingUpdate != nil {
        pendingUpdate = (next, environment)
        return
      }
      if activeTouchReplyEditor() != nil {
        // Defer diff while keyboard layout is active so the first responder is not detached.
        pendingUpdate = (next, environment)
        Task { @MainActor [weak self] in
          guard let self, let (queued, queuedEnv) = self.pendingUpdate else { return }
          self.pendingUpdate = nil
          self.applyFeed(queued, environment: queuedEnv)
        }
        return
      }
    #endif
    applyFeed(next, environment: environment)
  }

  private func applyFeed(_ next: InboxFeed, environment: NativeViewContext) {
    let prior = feed
    let priorItems = items
    feed = next
    self.environment = environment

    let nextStyle = InboxSummaryStyle(environment)
    let nextColors = [Theme.selection, Theme.warning, Theme.failure, Theme.secondary].map {
      $0.resolve(in: environment)
    }
    let redraw = nextStyle != style || nextColors != colors || prior?.now != next.now
    style = nextStyle
    colors = nextColors

    let selectionChanged = next.selection != prior?.selection
    var nextItems: [String: InboxItem] = [:]
    approvals = [:]
    var nextSections: [NativeListSection<InboxFeedSection, InboxFeedRow>] = []
    for group in next.groups {
      var sectionRows: [InboxFeedRow] = []
      for item in group.items {
        nextItems[item.id] = item
        sectionRows.append(.summary(item.id))
        if next.expanded.contains(item.id) {
          sectionRows.append(detailRow(for: item))
        }
      }
      nextSections.append(
        NativeListSection(
          id: .date(group.title),
          header: group.title.isEmpty ? nil : .title(group.title),
          rows: sectionRows))
    }
    items = nextItems
    reviewed = reviewed.filter {
      next.expanded.contains($0.key) && items[$0.key]?.decision?.id == $0.value
    }
    if !next.paging.isEmpty {
      nextSections.append(NativeListSection(id: .paging, rows: [.paging]))
    }

    #if os(iOS)
      let savedFocus = selectionChanged ? nil : activeTouchReplyEditor()
    #endif
    list.preserveScrollAnchor = !selectionChanged
    let structureChanged = list.sections != nextSections
    if structureChanged {
      list.apply(sections: nextSections)
    } else {
      refreshVisible(next, prior: prior, priorItems: priorItems, redraw: redraw)
    }

    #if os(iOS)
      if structureChanged, let savedFocus {
        Task { @MainActor [weak self] in
          guard let self, self.feed?.selection == next.selection,
            let cell = self.list.visibleRowView(for: .reply(savedFocus.id)) as? InboxReplyRowView
          else { return }
          cell.restoreEditing(at: savedFocus.range)
        }
      }
    #endif

    if selectionChanged, let id = next.selection {
      list.reveal(.summary(id), position: .nearest)
    }
    if prior?.focusRequest != next.focusRequest, next.focusRequest > 0 {
      requestListFocus()
    }
    updateClock()
  }

  private func detailRow(for item: InboxItem) -> InboxFeedRow {
    if let decision = item.decision, reviewed[item.id] != decision.id,
      let summary = InboxApprovalRowView.inlineSummary(for: item, environment: environment)
    {
      approvals[item.id] = summary
      return .approval(item.id)
    }
    if item.hasReplyDetail && !item.isUnresolved { return .reply(item.id) }
    return .detail(item.id)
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

  private var currentWidth: CGFloat {
    #if os(macOS)
      list.tableView.tableColumns.first?.width ?? bounds.width
    #else
      list.tableView.bounds.width
    #endif
  }

  private func makeRowView(for key: String) -> NativeView {
    let view: NativeView
    switch key {
    case "inbox-summary": view = InboxSummaryButton(frame: .zero)
    case "inbox-reply": view = InboxReplyRowView(frame: .zero)
    case "inbox-approval": view = InboxApprovalRowView(frame: .zero)
    case "inbox-paging": view = InboxPagingCell(frame: .zero)
    default: view = InboxExpandedCell(frame: .zero)
    }
    #if os(iOS)
      (view as? InboxAutoSizedRow)?.onHeightChange = { [weak self] in self?.scheduleRowResize() }
    #endif
    return view
  }

  private func configure(_ view: NativeView, for row: InboxFeedRow, width: CGFloat) {
    guard let feed else { return }
    switch row {
    case .summary(let id):
      guard let item = items[id], let button = view as? InboxSummaryButton else { return }
      button.show(item, feed: feed, environment: environment, width: width)
      button.toggle = { [weak self] itemID in
        guard let self, let current = self.items[itemID] else { return }
        self.feed?.row(current).toggle()
      }
      button.perform = { [weak self] itemID, action in
        self?.performAction(action, on: itemID) == true
      }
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
    return InboxItemAction.options(for: item, actions: actions)
      .filter(include)
      .map { option in
        NativeListAction(
          title: swipe ? option.swipeTitle : option.title(for: item), symbol: option.symbol,
          isEnabled: option.isAvailable(for: item, enabled: environment.isEnabled)
        ) { [weak self] in _ = self?.performAction(option, on: id) }
      }
  }

  private func handleKey(_ key: NativeListKey) -> Bool {
    guard let navigate = feed?.navigate else { return false }
    #if os(macOS)
      guard unsafe list.tableView.window?.firstResponder === list.tableView else { return false }
    #else
      guard list.tableView.isFirstResponder else { return false }
    #endif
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
    let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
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
    clock = timer
    timer.tolerance = 6
    RunLoop.main.add(timer, forMode: .common)
  }

  private var isWindowVisible: Bool {
    #if os(macOS)
      unsafe list.tableView.window?.isVisible == true
    #else
      list.isAttachedToWindow
    #endif
  }

  override func arrange(in rect: CGRect) { list.place(in: rect) }

  #if os(iOS)
    private func activeTouchReplyEditor() -> (id: String, range: NSRange)? {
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

    private func scheduleRowResize() {
      guard !resizingRow, list.isAttachedToWindow else { return }
      resizingRow = true
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.resizingRow = false
        self.list.invalidateRowHeights()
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
