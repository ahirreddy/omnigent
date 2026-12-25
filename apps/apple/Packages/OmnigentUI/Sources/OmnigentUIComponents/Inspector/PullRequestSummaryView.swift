import Foundation
import OmnigentCoreFFI
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias ChoiceToggleControl = MacPressButton
#else
  import UIKit
  private typealias ChoiceToggleControl = UISwitch
#endif

struct PullRequestSummaryView: PRMountable {
  let state: PullRequestDetailViewState
  let extras: PullRequestPanelExtras
  let open: (@MainActor (URL) -> Void)?
  var draft: NativeValue<PullRequestDescriptionDraft?> = .constant(nil)
  var showsChecks: Bool { !state.checks.isEmpty || state.checksNote != nil }
  var showsPeople: Bool { state.showsReviewers || state.showsLabels }
  func makeHost(in ctx: NativeViewContext) -> RequestSummaryView { RequestSummaryView() }
}
enum PullRequestChecksSection {
  static func symbol(_ bucket: PullRequestCheckGroup.Bucket) -> String {
    switch bucket {
    case .passing: "checkmark.circle.fill"
    case .pending: "circle.dotted.circle"
    case .failing: "xmark.circle.fill"
    case .cancelled: "nosign"
    case .skipped: "minus.circle"
    }
  }
  static func color(_ bucket: PullRequestCheckGroup.Bucket) -> ThemeColor {
    switch bucket {
    case .passing: .prGreen
    case .pending: .prAmber
    case .failing: .prRed
    case .cancelled, .skipped: .secondary
    }
  }
}
final class RequestSummaryView: NativeLayoutView, PRViewHost {
  private let (people, peopleDivider, checks) = (NativeSlot(), contentDivider(), NativeSlot())
  private let (outline, checkRows, automatic) = (NativeSlot(), prCol(), NativeSlot())
  private let (merge, detailsDivider, details) = (NativeSlot(), contentDivider(), NativeSlot())
  private var expanded = Set<PullRequestCheckGroup.Bucket>()
  private var currentURL: String?
  override init(frame: CGRect) {
    super.init(frame: frame)
    checkRows.setViews([checks, outline])
    addSubview(
      NativeScrollPane(
        content: prCol(
          spacing: Theme.Spacing.large, insets: .init(Theme.Spacing.medium),
          [people, peopleDivider, checkRows, automatic, merge, detailsDivider, details])))
  }
  func show(_ summary: PullRequestSummaryView, in ctx: NativeViewContext) {
    if currentURL != summary.state.url {
      currentURL = summary.state.url
      expanded.removeAll()
    }
    (people.isHidden, peopleDivider.isHidden) = (!summary.showsPeople, !summary.showsPeople)
    if summary.showsPeople {
      people.reuse { RequestPeopleContent() }.show(summary, in: ctx)
    } else {
      people.content = nil
    }
    checkRows.isHidden = !summary.showsChecks
    if summary.showsChecks {
      let header = prCol([ctx.prHeading("Checks")])
      if let note = summary.state.checksNote { header.append(ctx.prLabel(note)) }
      checks.content = header
    }
    outline.isHidden = summary.state.checks.isEmpty
    if !outline.isHidden {
      outline.mount(
        PullRequestCheckOutline(
          groups: summary.state.checks,
          expanded: NativeValue({ [weak self] in self?.expanded ?? [] }) { [weak self] value in
            self?.expanded = value
            self?.outline.invalidateMeasurement()
          }, open: summary.open), in: ctx)
    }
    let extras = summary.extras
    automatic.display(extras.autoMerge)
    if let queue = extras.mergeQueue {
      merge.content = queue
    } else if let state = summary.state.merge {
      merge.reuse { RequestMergeContent() }.show(
        summary.state, merge: state, extras: extras, in: ctx)
    } else {
      merge.content = nil
    }
    merge.isHidden = merge.content == nil
    detailsDivider.isHidden = !summary.showsChecks && merge.isHidden
    PullRequestDescriptionSection(state: summary.state, extras: extras, draft: summary.draft)
      .mount(in: details, context: ctx)
  }
}
final class RequestPeopleContent: NativeLayoutView {
  private let (people, labels) = (NativeSlot(), NativeSlot())
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubviews([people, labels])
  }
  func show(_ summary: PullRequestSummaryView, in ctx: NativeViewContext) {
    let state = summary.state
    (people.isHidden, labels.isHidden) = (!state.showsReviewers, !state.showsLabels)
    if state.showsReviewers {
      PullRequestReviewersSection(
        reviewers: state.reviewers, requested: state.requestedReviewers, author: state.author,
        editable: state.canEditReviewers, extras: summary.extras
      ).mount(in: people, context: ctx)
    } else {
      people.content = nil
    }
    if state.showsLabels {
      PullRequestLabelsSection(
        labels: state.labels, editable: state.canEditLabels, extras: summary.extras
      ).mount(in: labels, context: ctx)
    } else {
      labels.content = nil
    }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    measure(limit.width, placing: nil)
  }
  override func arrange(in rect: CGRect) { _ = measure(rect.width, placing: rect) }
  private func measure(_ width: CGFloat?, placing rect: CGRect?) -> CGSize {
    let (gap, sections) = (Theme.Spacing.large, [people, labels].filter { !$0.isHidden })
    let ideal = sections.map { $0.contentSizeThatFits().width }.max() ?? 0
    let available = width ?? (ideal * CGFloat(sections.count) + gap)
    let both = sections.count == 2 && 2 * ideal + gap <= available
    let column = both ? floor((available - gap) / 2) : available
    var height = CGFloat.zero
    for (index, section) in sections.enumerated() {
      let size = section.contentSizeThatFits(width: column)
      let top = index == 0 || both ? 0 : height + gap
      if let rect {
        section.place(
          x: both && ((index == 1) != isLayoutRightToLeft) ? rect.maxX - column : rect.minX,
          y: rect.minY + top, width: column, height: size.height)
      }
      height = max(height, top + size.height)
    }
    return CGSize(width: available, height: height)
  }
}
final class RequestMergeContent: NativeSlot {
  private struct Target: Equatable {
    let url: String
    let account: String?
  }
  private var target: Target?
  private var awaitingMethods = false
  func show(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, in ctx: NativeViewContext
  ) {
    let selectedAccount = state.account.flatMap { login in
      state.mergeAccounts.contains { $0.login == login } ? login : nil
    }
    let identity = Target(url: state.url, account: selectedAccount)
    if identity != target { (target, awaitingMethods) = (identity, false) }
    if case .ready = merge {} else { awaitingMethods = false }
    let column = prCol(alignment: .start)
    switch merge {
    case .autoMerge:
      column.append(
        ctx.prLabel(
          "This pull request will merge automatically when all requirements are met.",
          color: .primaryText))
      if let disable = extras.actions.disableAutoMerge {
        column.append(
          ctx.prAction(
            "Disable Auto-Merge", enabled: ctx.isEnabled && !extras.isBusy, action: disable))
      }
    case .checking(let hint):
      let row = prRow([inspectorSpinner(compact: true)])
      row.append(ctx.prLabel(hint), share: 1)
      column.append(row)
    case .blocked(let hint):
      column.append(button(state, merge: merge, extras: extras, blocked: true, in: ctx))
      column.append(ctx.prLabel(hint))
    case .ready(let hint):
      if !state.mergeAccounts.isEmpty, let choose = extras.actions.setAccount {
        column.append(
          ctx.prAccount(
            "Merge as", accounts: state.mergeAccounts, selected: identity.account,
            busy: extras.isBusy, choose: choose))
      }
      column.append(
        button(
          state, merge: merge, extras: extras,
          blocked: !state.mergeAccounts.isEmpty && identity.account == nil, in: ctx))
      if let hint { column.append(ctx.prLabel(hint)) }
    }
    content = column
    if awaitingMethods { showMethods(state, identity: identity, extras: extras, in: ctx) }
  }
  private func button(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, blocked: Bool, in ctx: NativeViewContext
  ) -> NativeView {
    let button = ctx.prAction(
      "Merge…", symbol: "arrow.triangle.merge", id: "pr-merge",
      enabled: !blocked && ctx.isEnabled && !extras.isBusy && extras.actions.merge != nil
    ) { [weak self] in
      guard let self else { return }
      awaitingMethods = true
      extras.actions.loadMergeMethods?()
      show(state, merge: merge, extras: extras, in: ctx)
    }
    button.setFilledTint(PullRequestStatusIcon.color(.ready).resolve(in: ctx))
    let row = prRow([button])
    if awaitingMethods && (extras.mergeMethods == .loading || extras.isBusy) {
      row.append(inspectorSpinner(compact: true))
    }
    return row
  }
  private func showMethods(
    _ state: PullRequestDetailViewState, identity: Target,
    extras: PullRequestPanelExtras, in ctx: NativeViewContext
  ) {
    if case .failed(let message) = extras.mergeMethods {
      (content as? NativeStack)?.append(ctx.prLabel(message, color: Theme.failure.resolve(in: ctx)))
    }
    guard case .loaded(let methods) = extras.mergeMethods, !methods.isEmpty, !extras.isBusy else {
      return
    }
    awaitingMethods = false
    let choices =
      methods.map { method in
        NativeChoice(method.title) { [weak self] in
          guard self?.target == identity else { return }
          if let account = identity.account, let mergeAs = extras.actions.mergeAs {
            mergeAs(method.id, account)
          } else {
            extras.actions.merge?(method.id)
          }
        }
      } + [NativeChoice("Cancel", role: .cancel) {}]
    ctx.setting(\.presentationAnchor, self).choose(
      "Merge pull request \(state.numberLabel)?",
      message:
        "“\(state.title)” will be merged\(identity.account.map { " as \($0)" } ?? ""). This can't be undone.",
      choices: choices)
  }
}
private func chipMenuHost(
  _ view: NativeView, title: String, enabled: Bool, action: @escaping @MainActor () -> Void
) -> NativeView {
  ContentMenuHost(view) { _ in [.action(.init(title: title, enabled: enabled, run: action))] }
}
struct PullRequestReviewersSection {
  let reviewers: [PullRequestChip]
  var requested: Set<String> = []
  var author: String?
  let editable: Bool
  let extras: PullRequestPanelExtras
  private var canEdit: Bool { editable && extras.actions.setReviewer != nil }
  func makeView(in ctx: NativeViewContext) -> RequestPeopleSection {
    let view = RequestPeopleSection(title: "Reviewers", action: "Request a review", in: ctx)
    update(view, in: ctx)
    return view
  }
  func mount(in slot: NativeSlot, context ctx: NativeViewContext) {
    update(slot.reuse { makeView(in: ctx) }, in: ctx)
  }
  func update(_ view: RequestPeopleSection, in ctx: NativeViewContext) {
    let picker = PullRequestReviewerPicker(
      choices: extras.reviewerChoices, requested: requested, author: author,
      truncated: extras.reviewersTruncated, search: extras.searchReviewers,
      toggle: { extras.actions.setReviewer?($0, $1) })
    let rows = prCol()
    if reviewers.isEmpty { rows.append(ctx.prLabel("No reviewers assigned.")) }
    let enabled = ctx.isEnabled && !extras.isBusy
    for reviewer in reviewers {
      let line = prRow([contentIcon(reviewer.systemImage ?? "person", color: .secondaryText)])
      line.append(
        ctx.prLabel(reviewer.title, style: .body, color: .primaryText, lines: 1), share: 1)
      if let detail = reviewer.detail {
        line.append(ctx.prLabel(detail, style: .caption1, lines: 1))
      }
      guard canEdit, let edit = extras.actions.setReviewer else {
        rows.append(line)
        continue
      }
      let pending = requested.contains(reviewer.id)
      let subject = reviewer.id.hasPrefix("team:") ? "Team \(reviewer.title)" : reviewer.title
      let row = prRow()
      row.append(line, share: 1)
      row.append(
        ctx.prIcon(
          pending ? "Withdraw review request from \(subject)" : "Re-request review from \(subject)",
          pending ? "xmark" : "arrow.clockwise",
          help: pending ? "Withdraw review request" : "Re-request review", enabled: enabled
        ) { edit(reviewer.id, !pending) })
      rows.append(
        chipMenuHost(
          row, title: pending ? "Withdraw Review Request" : "Re-request Review", enabled: enabled
        ) { edit(reviewer.id, !pending) })
    }
    view.show(
      rows, picker: canEdit ? picker : nil, load: extras.actions.loadReviewers, busy: extras.isBusy,
      in: ctx)
  }
}
struct PullRequestLabelsSection {
  let labels: [PullRequestChip]
  let editable: Bool
  let extras: PullRequestPanelExtras
  private var canEdit: Bool { editable && extras.actions.setLabel != nil }
  func makeView(in ctx: NativeViewContext) -> RequestPeopleSection {
    let view = RequestPeopleSection(title: "Labels", action: "Edit labels", in: ctx)
    update(view, in: ctx)
    return view
  }
  func mount(in slot: NativeSlot, context ctx: NativeViewContext) {
    update(slot.reuse { makeView(in: ctx) }, in: ctx)
  }
  func update(_ view: RequestPeopleSection, in ctx: NativeViewContext) {
    let picker = PullRequestChoiceList(
      title: "Labels", choices: extras.labelChoices, selected: Set(labels.map(\.id)),
      toggle: { extras.actions.setLabel?($0, $1) },
      truncatedNoun: extras.labelsTruncated ? "labels" : nil)
    let enabled = ctx.isEnabled && !extras.isBusy
    let rows = FlowLayout(spacing: Theme.Spacing.extraSmall)
    if labels.isEmpty { rows.addSubview(ctx.prLabel("None yet")) }
    for chip in labels {
      let tint =
        chip.color.map { NativeColor(hex: $0) } ?? NativeColor.secondaryText.resolved(in: ctx)
      let label = ctx.prLabel(
        chip.title, style: .caption1, weight: .medium, color: .primaryText, lines: 1)
      let pill = NativeStack(
        insets: .init(horizontal: Theme.Spacing.small, vertical: Theme.Spacing.tiny), views: [label]
      )
      pill.setSurface(
        background: tint.withAlphaComponent(0.18), border: tint.withAlphaComponent(0.5),
        borderWidth: 1, cornerRadius: ceil(label.contentSizeThatFits().height + 4) / 2)
      pill.setToolTip(chip.detail ?? chip.title)
      rows.addSubview(
        canEdit && extras.actions.setLabel != nil
          ? chipMenuHost(pill, title: "Remove Label", enabled: enabled) {
            extras.actions.setLabel?(chip.id, false)
          } : pill)
    }
    view.show(
      rows, picker: canEdit ? picker : nil, load: extras.actions.loadLabels, busy: extras.isBusy,
      in: ctx)
  }
}
final class RequestPeopleSection: NativeSlot {
  private let button: ContentAction
  private let rows = NativeSlot()
  private weak var choices: RequestChoicesContent?
  private let popover = PullRequestPopover()
  init(title: String, action: String, in ctx: NativeViewContext) {
    button = ctx.prIcon(action, "plus") {}
    super.init(frame: .zero)
    content = prCol([ctx.prHeading(title, trailing: button), rows])
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  func show(
    _ body: NativeView, picker: (any RequestPicker)?, load: (@MainActor () -> Void)?,
    busy: Bool, in ctx: NativeViewContext
  ) {
    (rows.content, button.isHidden, button.isEnabled) = (
      body, picker == nil, !busy && ctx.isEnabled
    )
    guard let picker else {
      popover.close()
      return
    }
    choices?.show(picker, in: ctx)
    button.invoke = { [weak self] in
      guard let self else { return }
      let view = picker.makeView(in: ctx)
      choices = view
      popover.present(view, size: picker.size, from: button, in: ctx)
      load?()
    }
  }
}
extension PullRequestChip {
  func matchesQuery(_ query: String) -> Bool {
    query.isEmpty || title.localizedCaseInsensitiveContains(query)
      || (detail?.localizedCaseInsensitiveContains(query) ?? false)
  }
}
nonisolated enum RequestChoiceRow: Hashable {
  case heading(String)
  case notice(String, failed: Bool)
  case choice(PullRequestChip, typed: Bool = false)
  enum ID: Hashable {
    case heading(String)
    case notice, typed
    case choice(String)
  }
  var id: ID {
    switch self {
    case .heading(let title): .heading(title)
    case .notice: .notice
    case .choice(let item, let typed): typed ? .typed : .choice(item.id)
    }
  }
  var item: PullRequestChip? { if case .choice(let item, _) = self { item } else { nil } }
  var text: String {
    switch self {
    case .heading(let value), .notice(let value, _): value
    case .choice(let item, _): item.title
    }
  }
}
struct RequestMatches {
  var rows: [RequestChoiceRow] = []
  var footer: String?
  var showFilter = true
  var loading = false
}
protocol RequestPicker {
  var title: String { get }
  var label: String { get }
  var prompt: String { get }
  var selected: Set<String> { get }
  var search: (@MainActor (String) async -> Void)? { get }
  var toggle: (String, Bool) -> Void { get }
  var size: CGSize { get }
  func matches(_ query: String) -> RequestMatches
}
extension RequestPicker {
  func makeView(in ctx: NativeViewContext) -> RequestChoicesContent {
    RequestChoicesContent(self, in: ctx)
  }
}
struct PullRequestChoiceList: RequestPicker {
  let title: String
  let choices: PullRequestChoices
  let selected: Set<String>
  let toggle: (String, Bool) -> Void
  var truncatedNoun: String?
  var search: (@MainActor (String) async -> Void)? { nil }
  var label: String { title }
  var prompt: String { "Filter" }
  var size: CGSize { CGSize(width: 280, height: 320) }
  func matches(_ query: String) -> RequestMatches {
    switch choices {
    case .idle, .loading: RequestMatches(loading: true)
    case .failed(let message):
      RequestMatches(rows: [.notice(message, failed: true)], showFilter: false)
    case .loaded(let items):
      RequestMatches(
        rows: items.filter { $0.matchesQuery(query.trimmedSpaces) }.map { .choice($0) },
        footer: truncatedNoun.map { "Showing the first \(items.count) \($0)." })
    }
  }
}
final class RequestChoicesContent: NativeSlot {
  private let (filter, list, footer) = (NativeSlot(), NativeSlot(), NativeSlot())
  private var input: any RequestPicker
  private var ctx: NativeViewContext
  private var query = ""
  private var pendingSearch: Task<Void, Never>?
  init(_ input: any RequestPicker, in ctx: NativeViewContext) {
    (self.input, self.ctx) = (input, ctx)
    super.init(frame: .zero)
    let heading = ctx.prLabel(input.title, style: .headline, color: .primaryText)
    let stack = prCol(insets: .init(Theme.Spacing.medium), [heading, filter])
    stack.append(list, share: 1)
    stack.append(footer)
    content = stack
    let text = NativeValue(
      { [weak self] in self?.query ?? "" },
      { [weak self] text in
        self?.query = text
        self?.refresh()
        self?.search()
      })
    filter.mount(SearchField(input.prompt, text: text), in: ctx)
    attachmentDidChange = { [weak self] attached in
      if attached { self?.search() } else { self?.pendingSearch?.cancel() }
    }
    refresh()
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { input.size }
  func show(_ input: any RequestPicker, in ctx: NativeViewContext) {
    let gainedSearch = self.input.search == nil && input.search != nil
    (self.ctx, self.input) = (ctx, input)
    refresh()
    if gainedSearch, contentIsAttached { search() }
  }
  private func search() {
    pendingSearch?.cancel()
    guard let search = input.search else { return }
    pendingSearch = Task { [query] in
      if !query.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
      if !Task.isCancelled { await search(query) }
    }
  }
  private func refresh() {
    let matches = input.matches(query)
    filter.isHidden = matches.loading || !matches.showFilter
    footer.display(matches.footer.map { ctx.prLabel($0, style: .caption1) })
    if matches.loading {
      list.content = inspectorCentered(inspectorSpinner())
    } else {
      list.reuse { PullRequestChoiceTableView() }.update(
        rows: matches.rows, selected: input.selected, label: input.label, toggle: input.toggle,
        context: ctx)
    }
    content?.requestLayout()
  }
}
final class PullRequestChoiceTableView: NativeLayoutView {
  let list = NativeListView<Int, RequestChoiceRow.ID>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 28, ios: 44)))
  fileprivate var rows: [RequestChoiceRow] = []
  private var rowByID: [RequestChoiceRow.ID: RequestChoiceRow] = [:]
  private var selected: Set<String> = []
  private var enabled = true
  private var toggle: ((String, Bool) -> Void)?
  private var ctx = NativeViewContext()
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "", reuseID: "pr-choice")
    list.allowsInnerControlFocus = true
    list.canSelect = { [weak self] in self?.rowByID[$0]?.item != nil }
    list.onActivate = { [weak self] id, _ in self?.toggleRow(id) }
    list.makeRow = { _ in PullRequestChoiceRowView() }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = self.rowByID[id], let cell = view as? PullRequestChoiceRowView
      else { return }
      cell.apply(
        row, ctx: self.ctx, checked: row.item.map { self.selected.contains($0.id) } ?? false,
        enabled: self.enabled)
      cell.toggle = { [weak self] in self?.toggleRow(id) }
      cell.measure(width: state.width)
    }
    list.onWidthChanged = { ($0 as? PullRequestChoiceRowView)?.measure(width: $1) }
    configurePlatformList()
  }
  private func toggleRow(_ id: RequestChoiceRow.ID) {
    guard enabled, let item = rowByID[id]?.item else { return }
    toggle?(item.id, !selected.contains(item.id))
  }
  func update(
    rows nextRows: [RequestChoiceRow], selected nextSelected: Set<String>, label: String,
    toggle: @escaping (String, Bool) -> Void, context ctx: NativeViewContext
  ) {
    self.toggle = toggle
    list.tableView.configureAccessibility(label: label)
    let previous = rows
    let styleChanged =
      self.ctx.isDark != ctx.isDark || self.ctx.dynamicTypeSize != ctx.dynamicTypeSize
      || self.ctx.isRightToLeft != ctx.isRightToLeft
    guard
      previous != nextRows || selected != nextSelected || styleChanged || enabled != ctx.isEnabled
    else { return }
    let selectedID = list.selection.first.flatMap { rowByID[$0]?.item?.id }
    let focusedID = focusedItemID()
    (self.ctx, selected, enabled, rows) = (ctx, nextSelected, ctx.isEnabled, nextRows)
    rowByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    if !previous.elementsEqual(rows, by: { $0.id == $1.id }) {
      list.apply(rows: rows.map(\.id), forceReload: true)
      restoreFocus(selection: selectedID, focused: focusedID)
    } else {
      list.apply(rows: rows.map(\.id))
      if styleChanged || previous != rows { list.invalidateRowHeights() }
    }
  }
}
private final class PullRequestChoiceRowView: InspectorMeasuredRow {
  private static let minHeight: CGFloat = platformValue(mac: 24, ios: 44)
  fileprivate let control = ChoiceToggleControl()
  fileprivate let title = NativeLabel(lines: 0)
  fileprivate let detail = NativeLabel(lines: 0)
  private let stack = prRow(
    spacing: platformValue(mac: 4, ios: 12),
    insets: .init(
      horizontal: platformValue(mac: 7, ios: 16), vertical: platformValue(mac: 3, ios: 6)))
  private var row: RequestChoiceRow?
  private var checked = false
  var toggle: (() -> Void)?
  var itemID: String? { row?.item?.id }
  override init(frame: CGRect) {
    super.init(frame: frame)
    enableMeasuredHeight(Self.minHeight)
    setupControl()
    detail.textColor = .secondaryLabel
    for field in [title, detail] { field.configureAccessibility(isElement: false) }
    assembleStack(NativeStack(views: [title, detail]))
    addSubview(stack)
  }
  func apply(_ row: RequestChoiceRow, ctx: NativeViewContext, checked: Bool, enabled: Bool) {
    (self.checked, self.row) = (checked, row)
    syncControlState(checked: checked, enabled: enabled)
    cancelPendingPress()
    let caption = ctx.font(.caption1)
    let headingFont = platformValue(
      mac: NativeFont.systemFont(ofSize: caption.pointSize, weight: .semibold),
      ios: ctx.font(.headline))
    title.font = if case .heading = row { headingFont } else { ctx.font(.body) }
    detail.font = caption
    let alignment: NSTextAlignment = ctx.isRightToLeft ? .right : .left
    title.align(alignment)
    detail.align(alignment)
    (detail.value, detail.isHidden, control.isHidden) = (
      row.item?.detail ?? "", row.item?.detail == nil, row.item == nil
    )
    switch row {
    case .choice(let item, let typed):
      (title.value, title.textColor) = (item.title, .primaryLabel)
      applyChoiceAccessibility(item: item, typed: typed)
    case .heading(let text): showMessage(text, color: .secondaryLabel, role: .header)
    case .notice(let text, let failed):
      showMessage(
        text, color: failed ? Theme.failure.resolve(in: ctx) : .secondaryLabel, role: .staticText)
    }
    invalidateMeasurement()
  }
  func measure(width: CGFloat) {
    guard width > 0 else { return }
    setMeasuredHeight(preferredSize(in: .init(width: width)).height)
    requestLayout()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = stack.preferredSize(in: limit)
    return CGSize(width: limit.width ?? size.width, height: max(Self.minHeight, ceil(size.height)))
  }
  private func showMessage(_ text: String, color: NativeColor, role: NativeAccessibilityRole) {
    (title.value, title.textColor) = (text, color)
    clearRowAccessibility()
    configureAccessibility(label: text, role: role, isElement: true)
  }
  @objc fileprivate func pressed() {
    syncControlState(checked: checked, enabled: control.isEnabled)
    toggle?()
  }
}
struct PullRequestReviewerPicker: RequestPicker {
  let choices: PullRequestChoices
  let requested: Set<String>
  let author: String?
  let truncated: Bool
  var search: (@MainActor (String) async -> Void)?
  let toggle: (String, Bool) -> Void
  var title: String { "Request a review" }
  var label: String { "Reviewers" }
  var prompt: String { "Filter or type a login…" }
  var selected: Set<String> { requested }
  var size: CGSize { CGSize(width: 300, height: 340) }
  func matches(_ query: String) -> RequestMatches {
    var (listedCount, failed) = (0, false)
    var typed = Self.typedReviewer(query)
    var (people, teams): ([PullRequestChip], [PullRequestChip]) = ([], [])
    var notice: String?
    switch choices {
    case .idle, .loading: notice = "Loading reviewers…"
    case .failed(let message): (notice, failed) = (message, true)
    case .loaded(let items):
      let (author, trimmed) = (author?.lowercased(), query.trimmedSpaces)
      for item in items {
        let team = item.id.hasPrefix("team:")
        guard team || item.title.lowercased() != author else { continue }
        listedCount += 1
        if typed?.id == item.id { typed = nil }
        guard item.matchesQuery(trimmed) else { continue }
        if team { teams.append(item) } else { people.append(item) }
      }
      if people.isEmpty, teams.isEmpty, typed == nil {
        notice = listedCount == 0 ? "No one to request." : "No reviewers match."
      }
    }
    var rows: [RequestChoiceRow] = []
    if let typed { rows.append(.choice(typed, typed: true)) }
    if let notice { rows.append(.notice(notice, failed: failed)) }
    if !people.isEmpty { rows += [.heading("People")] + people.map { .choice($0) } }
    if !teams.isEmpty { rows += [.heading("Teams")] + teams.map { .choice($0) } }
    var footer: String?
    if truncated, case .loaded = choices {
      footer = "Showing the first \(listedCount). Type a login to request anyone else."
    }
    return RequestMatches(rows: rows, footer: footer)
  }
  static func typedReviewer(_ query: String) -> PullRequestChip? {
    var text = query.trimmedSpaces
    if text.hasPrefix("@") { text.removeFirst() }
    let team = text.split(separator: "/", omittingEmptySubsequences: false)
    if team.count == 2, isName(team[0], extra: "-"), isName(team[1], extra: "_.-") {
      let slug = String(team[1])
      return PullRequestChip(
        id: "team:\(slug.lowercased())", title: "Request review from Team \(slug)")
    }
    guard let first = text.unicodeScalars.first, isAlphanumeric(first),
      isName(Substring(text), extra: "_-")
    else { return nil }
    return PullRequestChip(id: "user:\(text.lowercased())", title: "Request review from \(text)")
  }
  private static func isName(_ text: Substring, extra: String) -> Bool {
    !text.isEmpty
      && text.unicodeScalars.allSatisfy { isAlphanumeric($0) || extra.unicodeScalars.contains($0) }
  }
  private static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)
  }
}
func prBaseRemotePicker(_ extras: PullRequestPanelExtras, in ctx: NativeViewContext) -> NativeView?
{
  guard let choose = extras.setBaseRemote, !extras.baseRemotes.isEmpty else { return nil }
  let row = prRow(insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
  row.append(ctx.prLabel("Workspace base", style: .caption1), share: 1)
  let selected = extras.baseRemotes.first { $0.systemImage != nil }?.id ?? "Automatic"
  let menu = contentMenu(selected, symbol: "chevron.down", iconOnly: false, in: ctx) {
    extras.baseRemotes.map { remote in
      .action(.init(title: remote.title, symbol: remote.systemImage) { choose(remote.id) })
    }
  }
  menu.describeContent("Workspace base remote")
  menu.isEnabled = ctx.isEnabled && !extras.isBusy
  row.append(menu)
  return row
}
#if os(macOS)
  extension PullRequestChoiceTableView {
    private func configurePlatformList() {}
    private func focusedItemID() -> String? {
      guard let focused = (unsafe list.tableView.window)?.firstResponder as? NSButton,
        focused.isDescendant(of: list.tableView)
      else { return nil }
      return (focused.parentView?.parentView as? PullRequestChoiceRowView)?.itemID
    }
    private func restoreFocus(selection: String?, focused: String?) {
      list.setSelection(
        selection.flatMap { target in rows.first { $0.item?.id == target }.map { [$0.id] } } ?? [])
      if let focused, let row = rows.firstIndex(where: { $0.item?.id == focused }) {
        list.tableView.scrollRowToVisible(row)
        (list.tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
          as? PullRequestChoiceRowView)?.focusControl()
      } else if focused != nil {
        list.tableView.focusKeyboard()
      }
    }
  }
  extension PullRequestChoiceRowView {
    private func assembleStack(_ labels: NativeStack) {
      stack.append(control, fixed: 18)
      stack.append(labels, share: 1)
    }
    private func setupControl() {
      control.setButtonType(.switch)
      control.title = ""
      control.configureAccessibility(isElement: true)
      control.setAccessibilityRole(.checkBox)
      (control.target, control.action) = (self, #selector(pressed))
    }
    private func syncControlState(checked: Bool, enabled: Bool) {
      (control.state, control.isEnabled) = (checked ? .on : .off, enabled)
      control.setAccessibilityValue(checked)
    }
    private func applyChoiceAccessibility(item: PullRequestChip, typed: Bool) {
      control.configureAccessibility(
        id: typed ? "pr-reviewer-typed" : "pr-choice-\(item.id)",
        label: [item.title, item.detail].compactMap(\.self).joined(separator: ", "))
      configureAccessibility(isElement: false)
      setAccessibilityChildren([control])
    }
    private func clearRowAccessibility() { setAccessibilityChildren([]) }
    private func cancelPendingPress() { control.cancelPress() }
    fileprivate func focusControl() { control.focusKeyboard() }
  }
#else
  extension PullRequestChoiceTableView {
    private func configurePlatformList() { list.tableView.keyboardDismissMode = .onDrag }
    private func focusedItemID() -> String? { nil }
    private func restoreFocus(selection: String?, focused: String?) {}
  }
  extension PullRequestChoiceRowView {
    private func assembleStack(_ labels: NativeStack) {
      stack.append(labels, share: 1)
      stack.append(control)
    }
    private func setupControl() {
      control.addTarget(self, action: #selector(pressed), for: .valueChanged)
    }
    private func syncControlState(checked: Bool, enabled: Bool) {
      if control.isOn != checked { control.setOn(checked, animated: false) }
      control.isEnabled = enabled
    }
    private func applyChoiceAccessibility(item: PullRequestChip, typed: Bool) {
      control.configureAccessibility(
        id: typed ? "pr-reviewer-typed" : "pr-choice-\(item.id)", label: item.title)
      configureAccessibility(isElement: false)
      accessibilityElements = [title, detail, control].filter { !$0.isHidden }
    }
    private func clearRowAccessibility() { accessibilityElements = nil }
    private func cancelPendingPress() {}
    fileprivate func focusControl() {}
  }
#endif
