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
  private static let styles: [PullRequestCheckGroup.Bucket: (symbol: String, color: ThemeColor)] = [
    .passing: ("checkmark.circle.fill", .prGreen), .pending: ("circle.dotted.circle", .prAmber),
    .failing: ("xmark.circle.fill", .prRed), .cancelled: ("nosign", .secondary),
    .skipped: ("minus.circle", .secondary),
  ]
  static func symbol(_ bucket: PullRequestCheckGroup.Bucket) -> String {
    styles[bucket]?.symbol ?? "minus.circle"
  }
  static func color(_ bucket: PullRequestCheckGroup.Bucket) -> ThemeColor {
    styles[bucket]?.color ?? .secondary
  }
}
final class RequestSummaryView: NativeLayoutView, PRViewHost {
  private let (people, peopleDivider, checks) = (NativeSlot(), contentDivider(), NativeSlot())
  private let (outline, checkRows, automatic) = (NativeSlot(), vCol(), NativeSlot())
  private let (merge, detailsDivider, details) = (NativeSlot(), contentDivider(), NativeSlot())
  private var (expanded, currentURL) = (Set<PullRequestCheckGroup.Bucket>(), nil as String?)
  override init(frame: CGRect) {
    super.init(frame: frame)
    checkRows.setViews([checks, outline])
    let body = vCol(
      Space.large, insets: .medium,
      [people, peopleDivider, checkRows, automatic, merge, detailsDivider, details])
    addSubview(NativeScrollPane(content: body))
  }
  func show(_ summary: PullRequestSummaryView, in ctx: NativeViewContext) {
    if currentURL != summary.state.url {
      currentURL = summary.state.url
      expanded.removeAll()
    }
    (people.isHidden, peopleDivider.isHidden) = (!summary.showsPeople, !summary.showsPeople)
    if summary.showsPeople {
      people.reuse(RequestPeopleContent.init).show(summary, in: ctx)
    } else {
      people.content = nil
    }
    checkRows.isHidden = !summary.showsChecks
    if summary.showsChecks {
      checks.content = vCol([
        ctx.prHeading("Checks"), summary.state.checksNote.map { ctx.prLabel($0) },
      ])
    }
    outline.isHidden = summary.state.checks.isEmpty
    if !outline.isHidden {
      let expanded = NativeValue(
        { [weak self] in self?.expanded ?? [] },
        { [weak self] value in
          self?.expanded = value
          self?.outline.invalidateMeasurement()
        })
      outline.mount(
        PullRequestCheckOutline(
          groups: summary.state.checks, expanded: expanded, open: summary.open), in: ctx)
    }
    let extras = summary.extras
    automatic.display(extras.autoMerge)
    if let queue = extras.mergeQueue {
      merge.content = queue
    } else if let state = summary.state.merge {
      merge.reuse(RequestMergeContent.init).show(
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
    measure(limit.width, rect: nil)
  }
  override func arrange(in rect: CGRect) { _ = measure(rect.width, rect: rect) }
  private func measure(_ width: CGFloat?, rect: CGRect?) -> CGSize {
    let (gap, sections) = (Space.large, [people, labels].filter { !$0.isHidden })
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
  private var (target, awaitingMethods): ((String, String?)?, Bool) = (nil, false)
  func show(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, in ctx: NativeViewContext
  ) {
    let selected = state.account.flatMap { login in
      state.mergeAccounts.contains { $0.login == login } ? login : nil
    }
    if target?.0 != state.url || target?.1 != selected {
      (target, awaitingMethods) = ((state.url, selected), false)
    }
    if case .ready = merge {} else { awaitingMethods = false }
    let column = vCol(alignment: .start)
    switch merge {
    case .autoMerge:
      let note = "This pull request will merge automatically when all requirements are met."
      column.append(ctx.prLabel(note, color: .primaryText))
      if let disable = extras.actions.disableAutoMerge {
        column.append(
          ctx.prAction(
            "Disable Auto-Merge", enabled: ctx.isEnabled && !extras.isBusy, action: disable))
      }
    case .checking(let hint):
      let row = hRow([inspectorSpinner(compact: true)])
      row.append(ctx.prLabel(hint), share: 1)
      column.append(row)
    case .blocked(let hint):
      column.append(button(state, merge: merge, extras: extras, blocked: true, in: ctx))
      column.append(ctx.prLabel(hint))
    case .ready(let hint):
      if !state.mergeAccounts.isEmpty, let choose = extras.actions.setAccount {
        let picker = ctx.prAccount(
          "Merge as", accounts: state.mergeAccounts, selected: selected, busy: extras.isBusy,
          choose: choose)
        column.append(picker)
      }
      let blocked = !state.mergeAccounts.isEmpty && selected == nil
      column.append(button(state, merge: merge, extras: extras, blocked: blocked, in: ctx))
      if let hint { column.append(ctx.prLabel(hint)) }
    }
    content = column
    if awaitingMethods {
      showMethods(state, url: state.url, account: selected, extras: extras, in: ctx)
    }
  }
  private func button(
    _ state: PullRequestDetailViewState, merge: PullRequestMergeState,
    extras: PullRequestPanelExtras, blocked: Bool, in ctx: NativeViewContext
  ) -> NativeView {
    let btn = ctx.prAction(
      "Merge…", symbol: "arrow.triangle.merge", id: "pr-merge",
      enabled: !blocked && ctx.isEnabled && !extras.isBusy && extras.actions.merge != nil
    ) { [weak self] in
      guard let self else { return }
      awaitingMethods = true
      extras.actions.loadMergeMethods?()
      show(state, merge: merge, extras: extras, in: ctx)
    }
    btn.setFilledTint(ctx.tint(PullRequestStatusIcon.color(.ready)))
    let spin = awaitingMethods && (extras.mergeMethods == .loading || extras.isBusy)
    return hRow([btn, spin ? inspectorSpinner(compact: true) : nil])
  }
  private func showMethods(
    _ state: PullRequestDetailViewState, url: String, account: String?,
    extras: PullRequestPanelExtras, in ctx: NativeViewContext
  ) {
    if case .failed(let message) = extras.mergeMethods {
      (content as? NativeStack)?.append(ctx.prErr(message))
    }
    guard case .loaded(let methods) = extras.mergeMethods, !methods.isEmpty, !extras.isBusy else {
      return
    }
    awaitingMethods = false
    let choices =
      methods.map { method in
        NativeChoice(method.title) { [weak self] in
          guard self?.target?.0 == url, self?.target?.1 == account else { return }
          if let account, let mergeAs = extras.actions.mergeAs {
            mergeAs(method.id, account)
          } else {
            extras.actions.merge?(method.id)
          }
        }
      } + [NativeChoice("Cancel", role: .cancel) {}]
    ctx.setting(\.presentationAnchor, self).choose(
      "Merge pull request \(state.numberLabel)?",
      message:
        "“\(state.title)” will be merged\(account.map { " as \($0)" } ?? ""). This can't be undone.",
      choices: choices)
  }
}
private func chipMenuHost(
  _ view: NativeView, title: String, enabled: Bool, action: @escaping @MainActor () -> Void
) -> NativeView {
  ContentMenuHost(view) { _ in [.action(.init(title: title, enabled: enabled, run: action))] }
}
protocol RequestPeopleSectionKind {
  var sectionTitle: String { get }
  var actionTitle: String { get }
  func update(_ view: RequestPeopleSection, in ctx: NativeViewContext)
}
extension RequestPeopleSectionKind {
  func makeView(in ctx: NativeViewContext) -> RequestPeopleSection {
    let view = RequestPeopleSection(title: sectionTitle, action: actionTitle, in: ctx)
    update(view, in: ctx)
    return view
  }
  func mount(in slot: NativeSlot, context ctx: NativeViewContext) {
    update(slot.reuse { makeView(in: ctx) }, in: ctx)
  }
}
struct PullRequestReviewersSection: RequestPeopleSectionKind {
  let reviewers: [PullRequestChip]
  var requested: Set<String> = []
  var author: String?
  let editable: Bool
  let extras: PullRequestPanelExtras
  var sectionTitle: String { "Reviewers" }
  var actionTitle: String { "Request a review" }
  private var canEdit: Bool { editable && extras.actions.setReviewer != nil }
  func update(_ view: RequestPeopleSection, in ctx: NativeViewContext) {
    let picker = PullRequestReviewerPicker(
      choices: extras.reviewerChoices, requested: requested, author: author,
      truncated: extras.reviewersTruncated, search: extras.searchReviewers,
      toggle: { extras.actions.setReviewer?($0, $1) })
    let enabled = ctx.isEnabled && !extras.isBusy
    let rows = vCol(
      reviewers.isEmpty
        ? [ctx.prLabel("No reviewers assigned.")]
        : reviewers.map { reviewer -> NativeView in
          let line = hRow([contentIcon(reviewer.systemImage ?? "person", color: .secondaryText)])
          line.append(
            ctx.prLabel(reviewer.title, style: .body, color: .primaryText, lines: 1), share: 1)
          if let detail = reviewer.detail {
            line.append(ctx.prLabel(detail, style: .caption1, lines: 1))
          }
          guard canEdit, let edit = extras.actions.setReviewer else { return line }
          let pending = requested.contains(reviewer.id)
          let subject = reviewer.id.hasPrefix("team:") ? "Team \(reviewer.title)" : reviewer.title
          let (label, sym, help, menuTitle) =
            pending
            ? (
              "Withdraw review request from \(subject)", "xmark", "Withdraw review request",
              "Withdraw Review Request"
            )
            : (
              "Re-request review from \(subject)", "arrow.clockwise", "Re-request review",
              "Re-request Review"
            )
          let btn = ctx.prIcon(label, sym, help: help, enabled: enabled) {
            edit(reviewer.id, !pending)
          }
          return chipMenuHost(NativeStack.spread(line, [btn]), title: menuTitle, enabled: enabled) {
            edit(reviewer.id, !pending)
          }
        })
    view.show(
      rows, picker: canEdit ? picker : nil, load: extras.actions.loadReviewers, busy: extras.isBusy,
      in: ctx)
  }
}
struct PullRequestLabelsSection: RequestPeopleSectionKind {
  let labels: [PullRequestChip]
  let editable: Bool
  let extras: PullRequestPanelExtras
  var sectionTitle: String { "Labels" }
  var actionTitle: String { "Edit labels" }
  private var canEdit: Bool { editable && extras.actions.setLabel != nil }
  func update(_ view: RequestPeopleSection, in ctx: NativeViewContext) {
    let picker = PullRequestChoiceList(
      title: "Labels", choices: extras.labelChoices, selected: Set(labels.map(\.id)),
      toggle: { extras.actions.setLabel?($0, $1) },
      truncatedNoun: extras.labelsTruncated ? "labels" : nil)
    let (enabled, rows) = (ctx.isEnabled && !extras.isBusy, FlowLayout(spacing: Space.extraSmall))
    if labels.isEmpty { rows.addSubview(ctx.prLabel("None yet")) }
    for chip in labels {
      let tint =
        chip.color.map { NativeColor(hex: $0) } ?? NativeColor.secondaryText.resolved(in: ctx)
      let label = ctx.prLabel(
        chip.title, style: .caption1, weight: .medium, color: .primaryText, lines: 1)
      let pill = NativeStack(
        insets: .init(horizontal: Space.small, vertical: Space.tiny), views: [label])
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
  private let (rows, popover) = (NativeSlot(), PullRequestPopover())
  private weak var choices: RequestChoicesContent?
  init(title: String, action: String, in ctx: NativeViewContext) {
    button = ctx.prIcon(action, "plus") {}
    super.init(frame: .zero)
    content = vCol([ctx.prHeading(title, trailing: button), rows])
  }
  func show(
    _ body: NativeView, picker: (any RequestPicker)?, load: (@MainActor () -> Void)?, busy: Bool,
    in ctx: NativeViewContext
  ) {
    (rows.content, button.isHidden) = (body, picker == nil)
    button.isEnabled = !busy && ctx.isEnabled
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
  private var (input, ctx): (any RequestPicker, NativeViewContext)
  private var (query, pendingSearch): (String, Task<Void, Never>?) = ("", nil)
  init(_ input: any RequestPicker, in ctx: NativeViewContext) {
    (self.input, self.ctx) = (input, ctx)
    super.init(frame: .zero)
    let stack = vCol(
      [ctx.prLabel(input.title, style: .headline, color: .primaryText), filter], insets: .medium)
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
    footer.display(matches.footer.map { ctx.prCap($0) })
    if matches.loading {
      list.content = inspectorCentered(inspectorSpinner())
    } else {
      list.reuse(PullRequestChoiceTableView.init).update(
        rows: matches.rows, selected: input.selected, label: input.label, toggle: input.toggle,
        context: ctx)
    }
    content?.requestLayout()
  }
}
final class PullRequestChoiceTableView: NativeLayoutView {
  let list = NativeListView<Int, RequestChoiceRow.ID>(
    style: .plain, rowHeight: .automatic(estimated: platformValue(mac: 28, ios: 44)))
  private var (rows, rowByID) = ([RequestChoiceRow](), [RequestChoiceRow.ID: RequestChoiceRow]())
  private var (selected, enabled, ctx) = (Set<String>(), true, NativeViewContext())
  private var toggle: ((String, Bool) -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "", reuseID: "pr-choice")
    list.allowsInnerControlFocus = true
    list.canSelect = { [weak self] in self?.rowByID[$0]?.item != nil }
    list.onActivate = { [weak self] id, _ in self?.toggleRow(id) }
    list.makeRow = { _ in PullRequestChoiceRowView() }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = rowByID[id], let cell = view as? PullRequestChoiceRowView else {
        return
      }
      let checked = row.item.map { selected.contains($0.id) } ?? false
      cell.apply(row, ctx: ctx, checked: checked, enabled: enabled)
      cell.toggle = { [weak self] in self?.toggleRow(id) }
      cell.measure(width: state.width)
    }
    list.onWidthChanged = { ($0 as? PullRequestChoiceRowView)?.measure(width: $1) }
    #if os(iOS)
      list.tableView.keyboardDismissMode = .onDrag
    #endif
  }
  private func toggleRow(_ id: RequestChoiceRow.ID) {
    if enabled, let item = rowByID[id]?.item { toggle?(item.id, !selected.contains(item.id)) }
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
    #if os(macOS)
      let focused = (unsafe list.tableView.window)?.firstResponder as? NSButton
      let focusedID =
        focused?.isDescendant(of: list.tableView) == true
        ? (focused?.parentView?.parentView as? PullRequestChoiceRowView)?.itemID : nil
    #endif
    (self.ctx, selected, enabled) = (ctx, nextSelected, ctx.isEnabled)
    (rows, rowByID) = (nextRows, nextRows.keyed(by: \.id))
    if !previous.elementsEqual(rows, by: { $0.id == $1.id }) {
      list.apply(rows: rows.map(\.id), forceReload: true)
      #if os(macOS)
        let match = selectedID.flatMap { id in
          rows.first { $0.item?.id == id }.map { Set([$0.id]) }
        }
        list.setSelection(match ?? [])
        if let focusedID, let row = rows.firstIndex(where: { $0.item?.id == focusedID }) {
          list.tableView.scrollRowToVisible(row)
          let cell = list.tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
          (cell as? PullRequestChoiceRowView)?.control.focusKeyboard()
        } else if focusedID != nil {
          list.tableView.focusKeyboard()
        }
      #endif
    } else {
      list.apply(rows: rows.map(\.id))
      if styleChanged || previous != rows { list.invalidateRowHeights() }
    }
  }
}
private final class PullRequestChoiceRowView: InspectorMeasuredRow {
  private static let minHeight: CGFloat = platformValue(mac: 24, ios: 44)
  let control = ChoiceToggleControl()
  let (title, detail) = (NativeLabel(lines: 0), NativeLabel(lines: 0))
  private let stack = hRow(
    platformValue(mac: 4, ios: 12),
    insets: .init(
      horizontal: platformValue(mac: 7, ios: 16), vertical: platformValue(mac: 3, ios: 6)))
  private var (row, checked): (RequestChoiceRow?, Bool) = (nil, false)
  var toggle: (() -> Void)?
  var itemID: String? { row?.item?.id }
  override init(frame: CGRect) {
    super.init(frame: frame)
    enableMeasuredHeight(Self.minHeight)
    detail.textColor = .secondaryLabel
    for field in [title, detail] { field.configureAccessibility(isElement: false) }
    let labels = NativeStack(views: [title, detail])
    #if os(macOS)
      (control.title, control.target, control.action) = ("", self, #selector(pressed))
      control.setButtonType(.switch)
      control.setAccessibilityRole(.checkBox)
      control.setAccessibilityElement(true)
      stack.append(control, fixed: 18)
      stack.append(labels, share: 1)
    #else
      control.addTarget(self, action: #selector(pressed), for: .valueChanged)
      stack.append(labels, share: 1)
      stack.append(control)
    #endif
    addSubview(stack)
  }
  func apply(_ row: RequestChoiceRow, ctx: NativeViewContext, checked: Bool, enabled: Bool) {
    (self.checked, self.row) = (checked, row)
    syncControl(checked: checked, enabled: enabled)
    #if os(macOS)
      control.cancelPress()
    #endif
    let caption = ctx.font(.caption1)
    let heading = platformValue(
      mac: NativeFont.systemFont(ofSize: caption.pointSize, weight: .semibold),
      ios: ctx.font(.headline))
    title.font = if case .heading = row { heading } else { ctx.font(.body) }
    detail.font = caption
    let alignment: NSTextAlignment = ctx.isRightToLeft ? .right : .left
    title.align(alignment)
    detail.align(alignment)
    (detail.value, detail.isHidden) = (row.item?.detail ?? "", row.item?.detail == nil)
    control.isHidden = row.item == nil
    switch row {
    case .choice(let item, let typed):
      (title.value, title.textColor) = (item.title, .primaryLabel)
      let id = typed ? "pr-reviewer-typed" : "pr-choice-\(item.id)"
      configureAccessibility(isElement: false)
      #if os(macOS)
        let label = [item.title, item.detail].compactMap(\.self).joined(separator: ", ")
        control.configureAccessibility(id: id, label: label)
        setAccessibilityChildren([control])
      #else
        control.configureAccessibility(id: id, label: item.title)
        accessibilityElements = [title, detail, control].filter { !$0.isHidden }
      #endif
    case .heading(let text): showMessage(text, color: .secondaryLabel, role: .header)
    case .notice(let text, let failed):
      showMessage(
        text, color: failed ? ctx.tint(Theme.failure) : .secondaryLabel, role: .staticText)
    }
    invalidateMeasurement()
  }
  override func preferredSize(in limit: ControlSizeLimit) -> CGSize {
    let size = stack.preferredSize(in: limit)
    return CGSize(width: limit.width ?? size.width, height: max(Self.minHeight, ceil(size.height)))
  }
  private func syncControl(checked: Bool, enabled: Bool) {
    #if os(macOS)
      (control.state, control.isEnabled) = (checked ? .on : .off, enabled)
      control.setAccessibilityValue(checked)
    #else
      if control.isOn != checked { control.setOn(checked, animated: false) }
      control.isEnabled = enabled
    #endif
  }
  private func showMessage(_ text: String, color: NativeColor, role: NativeAccessibilityRole) {
    (title.value, title.textColor) = (text, color)
    #if os(macOS)
      setAccessibilityChildren([])
    #else
      accessibilityElements = nil
    #endif
    configureAccessibility(label: text, role: role, isElement: true)
  }
  @objc private func pressed() {
    syncControl(checked: checked, enabled: control.isEnabled)
    toggle?()
  }
}
struct PullRequestReviewerPicker: RequestPicker {
  let (choices, requested, author, truncated): (PullRequestChoices, Set<String>, String?, Bool)
  var search: (@MainActor (String) async -> Void)?
  let toggle: (String, Bool) -> Void
  var title: String { "Request a review" }
  var label: String { "Reviewers" }
  var prompt: String { "Filter or type a login…" }
  var selected: Set<String> { requested }
  var size: CGSize { CGSize(width: 300, height: 340) }
  func matches(_ query: String) -> RequestMatches {
    var (listedCount, failed, typed) = (0, false, Self.typedReviewer(query))
    var (people, teams, notice): ([PullRequestChip], [PullRequestChip], String?) = ([], [], nil)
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
    var rows: [RequestChoiceRow] = [
      typed.map { .choice($0, typed: true) }, notice.map { .notice($0, failed: failed) },
    ].compactMap(\.self)
    if !people.isEmpty { rows += [.heading("People")] + people.map { .choice($0) } }
    if !teams.isEmpty { rows += [.heading("Teams")] + teams.map { .choice($0) } }
    let footer: String? =
      if truncated, case .loaded = choices {
        "Showing the first \(listedCount). Type a login to request anyone else."
      } else { nil }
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
  let selected = extras.baseRemotes.first { $0.systemImage != nil }?.id ?? "Automatic"
  let menu = contentMenu(selected, symbol: "chevron.down", iconOnly: false, in: ctx) {
    extras.baseRemotes.map { remote in
      .action(.init(title: remote.title, symbol: remote.systemImage) { choose(remote.id) })
    }
  }
  menu.describeContent("Workspace base remote")
  menu.isEnabled = ctx.isEnabled && !extras.isBusy
  return NativeStack.spread(ctx.prCap("Workspace base"), [menu], insets: .toolbar)
}
