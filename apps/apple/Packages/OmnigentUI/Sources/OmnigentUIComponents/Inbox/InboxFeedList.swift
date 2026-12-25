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

  static func releaseControl(_ view: InboxFeedList, coordinator: ()) { view.stopClock() }
}

final class InboxFeedList: NativeLayoutView {
  let list: NativeListView<InboxFeedSection, InboxFeedRow>
  fileprivate var feed: InboxFeed?
  fileprivate var environment = NativeViewContext()
  fileprivate var items: [String: InboxItem] = [:]
  private var approvals: [String: DecisionSummary] = [:]
  private var reviewed: [String: String] = [:]
  private var style: InboxSummaryStyle?
  private var colors: [NativeColor] = []
  private var clock: Timer?
  private var pendingFocus = false
  #if os(iOS)
    fileprivate var pendingUpdate: (InboxFeed, NativeViewContext)?
    fileprivate var resizingRow = false
  #endif

  override init(frame: CGRect) {
    list = NativeListView(style: .plain, scrolls: true, rowHeight: .automatic(estimated: 78))
    super.init(frame: frame)
    list.floatsGroupRows = true
    list.preserveScrollAnchor = true
    list.isAnchorCandidate = { if case .paging = $0 { false } else { true } }
    list.selectionMode = .none
    list.highlightStyle = .none
    list.allowsInnerControlFocus = true
    configurePlatformTable()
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

  func show(_ next: InboxFeed, environment: NativeViewContext) {
    if deferShowIfEditing(next, environment: environment) { return }
    applyFeed(next, environment: environment)
  }

  fileprivate func applyFeed(_ next: InboxFeed, environment: NativeViewContext) {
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
      button.toggle = { [weak self] itemID in
        if let current = self?.items[itemID] { self?.feed?.row(current).toggle() }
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

  #if os(iOS)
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

#if os(macOS)
  extension InboxFeed {
    func measure(_ proposal: ControlSizeLimit, control view: InboxFeedList, context: Context)
      -> CGSize?
    {
      let size = CGSize(width: proposal.width ?? 10, height: proposal.height ?? 10)
      return size.width.isFinite && size.height.isFinite ? size : nil
    }
  }

  extension InboxFeedList {
    fileprivate var currentWidth: CGFloat {
      list.tableView.tableColumns.first?.width ?? bounds.width
    }
    fileprivate var isListFocused: Bool {
      unsafe list.tableView.window?.firstResponder === list.tableView
    }
    fileprivate var isWindowVisible: Bool { unsafe list.tableView.window?.isVisible == true }
    fileprivate func configurePlatformTable() { list.tableView.identify("inbox-feed") }
    fileprivate func deferShowIfEditing(_ next: InboxFeed, environment: NativeViewContext) -> Bool {
      false
    }
    fileprivate func captureEditingReply() -> (id: String, range: NSRange)? { nil }
    fileprivate func restoreEditingReply(
      _ saved: (id: String, range: NSRange), expectedSelection: String?
    ) {}
    fileprivate func observeRowResize(_ view: NativeView) {}
  }
#else
  extension InboxFeed {
    func measure(_ proposal: ControlSizeLimit, control view: InboxFeedList, context: Context)
      -> CGSize?
    { nil }
  }

  extension InboxFeedList {
    fileprivate var currentWidth: CGFloat { list.tableView.bounds.width }
    fileprivate var isListFocused: Bool { list.tableView.isFirstResponder }
    fileprivate var isWindowVisible: Bool { list.isAttachedToWindow }

    fileprivate func configurePlatformTable() {
      list.tableView.identify("inbox")
      list.tableView.keyboardDismissMode = .interactive
    }

    fileprivate func deferShowIfEditing(_ next: InboxFeed, environment: NativeViewContext) -> Bool {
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

    fileprivate func captureEditingReply() -> (id: String, range: NSRange)? {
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

    fileprivate func restoreEditingReply(
      _ saved: (id: String, range: NSRange), expectedSelection: String?
    ) {
      Task { @MainActor [weak self] in
        guard let self, self.feed?.selection == expectedSelection,
          let cell = self.list.visibleRowView(for: .reply(saved.id)) as? InboxReplyRowView
        else { return }
        cell.restoreEditing(at: saved.range)
      }
    }

    fileprivate func observeRowResize(_ view: NativeView) {
      (view as? InboxAutoSizedRow)?.onHeightChange = { [weak self] in self?.scheduleRowResize() }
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
  }
#endif
