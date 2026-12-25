import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
  private typealias ChoiceToggleControl = MacPressButton
#else
  import UIKit
  private typealias ChoiceToggleControl = UISwitch
#endif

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
    case notice
    case typed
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
  func makeView(in context: NativeViewContext) -> RequestChoicesContent {
    RequestChoicesContent(self, in: context)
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
    case .idle, .loading: return RequestMatches(loading: true)
    case .failed(let message):
      return RequestMatches(rows: [.notice(message, failed: true)], showFilter: false)
    case .loaded(let items):
      let trimmed = query.trimmingCharacters(in: .whitespaces)
      return RequestMatches(
        rows: items.filter { $0.matchesQuery(trimmed) }.map { .choice($0) },
        footer: truncatedNoun.map { "Showing the first \(items.count) \($0)." })
    }
  }
}

final class RequestChoicesContent: NativeSlot {
  private let filter = NativeSlot()
  private let list = NativeSlot()
  private let footer = NativeSlot()
  private var input: any RequestPicker
  private var context: NativeViewContext
  private var query = ""
  private var pendingSearch: Task<Void, Never>?

  init(_ input: any RequestPicker, in context: NativeViewContext) {
    (self.input, self.context) = (input, context)
    super.init(frame: .zero)
    let heading = prLabel(input.title, style: .headline, color: .primaryText, in: context)
    let stack = NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium), views: [heading, filter])
    stack.append(list, share: 1)
    stack.append(footer)
    content = stack
    let text = NativeValue(
      get: { [weak self] in self?.query ?? "" },
      set: { [weak self] text in
        self?.query = text
        self?.refresh()
        self?.search()
      })
    filter.mount(SearchField(input.prompt, text: text), in: context)
    attachmentDidChange = { [weak self] attached in
      if attached { self?.search() } else { self?.pendingSearch?.cancel() }
    }
    refresh()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func preferredSize(in limit: ControlSizeLimit) -> CGSize { input.size }

  func show(_ input: any RequestPicker, in context: NativeViewContext) {
    let gainedSearch = self.input.search == nil && input.search != nil
    (self.context, self.input) = (context, input)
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
    (filter.isHidden, footer.isHidden) = (
      matches.loading || !matches.showFilter, matches.footer == nil
    )
    footer.content = matches.footer.map { prLabel($0, style: .caption1, in: context) }
    if matches.loading {
      list.content = inspectorCentered(inspectorSpinner())
    } else {
      list.reuse { PullRequestChoiceTableView() }.update(
        rows: matches.rows, selected: input.selected, label: input.label, toggle: input.toggle,
        context: context)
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
  private var context = NativeViewContext()

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(list)
    prConfigureList(list, label: "", reuseID: "pr-choice")
    list.allowsInnerControlFocus = true
    list.canSelect = { [weak self] id in self?.rowByID[id]?.item != nil }
    list.onActivate = { [weak self] id, _ in self?.toggleRow(id) }
    list.makeRow = { _ in PullRequestChoiceRowView() }
    list.configureRow = { [weak self] view, id, state in
      guard let self, let row = self.rowByID[id], let cell = view as? PullRequestChoiceRowView
      else { return }
      cell.apply(
        row, context: self.context,
        checked: row.item.map { self.selected.contains($0.id) } ?? false, enabled: self.enabled)
      cell.toggle = { [weak self] in self?.toggleRow(id) }
      cell.measure(width: state.width)
    }
    list.onWidthChanged = { view, width in
      (view as? PullRequestChoiceRowView)?.measure(width: width)
    }
    configurePlatformList()
  }

  private func toggleRow(_ id: RequestChoiceRow.ID) {
    guard enabled, let item = rowByID[id]?.item else { return }
    toggle?(item.id, !selected.contains(item.id))
  }

  func update(
    rows nextRows: [RequestChoiceRow], selected nextSelected: Set<String>, label: String,
    toggle: @escaping (String, Bool) -> Void, context: NativeViewContext
  ) {
    self.toggle = toggle
    list.tableView.configureAccessibility(label: label)
    let previous = rows
    let styleChanged =
      self.context.isDark != context.isDark
      || self.context.dynamicTypeSize != context.dynamicTypeSize
      || self.context.isRightToLeft != context.isRightToLeft
    guard
      previous != nextRows || selected != nextSelected || styleChanged
        || enabled != context.isEnabled
    else { return }
    let (selectedID, focusedID) = (
      list.selection.first.flatMap { rowByID[$0]?.item?.id }, focusedItemID()
    )
    (self.context, selected, enabled, rows) = (context, nextSelected, context.isEnabled, nextRows)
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
    let labels = NativeStack(views: [title, detail])
    assembleStack(labels)
    addSubview(stack)
  }

  func apply(_ row: RequestChoiceRow, context: NativeViewContext, checked: Bool, enabled: Bool) {
    self.checked = checked
    syncControlState(checked: checked, enabled: enabled)
    cancelPendingPress()
    self.row = row
    let caption = context.font(.caption1)
    let headingFont = platformValue(
      mac: NativeFont.systemFont(ofSize: caption.pointSize, weight: .semibold),
      ios: context.font(.headline))
    title.font = if case .heading = row { headingFont } else { context.font(.body) }
    detail.font = caption
    let alignment: NSTextAlignment = context.isRightToLeft ? .right : .left
    title.align(alignment)
    detail.align(alignment)
    (detail.value, detail.isHidden, control.isHidden) = (
      row.item?.detail ?? "", row.item?.detail == nil, row.item == nil
    )
    switch row {
    case .choice(let item, let typed):
      (title.value, title.textColor) = (item.title, .primaryLabel)
      applyChoiceAccessibility(item: item, typed: typed)
    case .heading(let text):
      showMessage(text, color: .secondaryLabel, role: .header)
    case .notice(let text, let failed):
      showMessage(
        text, color: failed ? Theme.failure.resolve(in: context) : .secondaryLabel,
        role: .staticText)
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
      let (author, trimmed) = (author?.lowercased(), query.trimmingCharacters(in: .whitespaces))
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
    var text = query.trimmingCharacters(in: .whitespaces)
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

func prBaseRemotePicker(_ extras: PullRequestPanelExtras, in context: NativeViewContext)
  -> NativeView?
{
  guard let choose = extras.setBaseRemote, !extras.baseRemotes.isEmpty else { return nil }
  let row = prRow(insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
  row.append(prLabel("Workspace base", style: .caption1, in: context), share: 1)
  let selected = extras.baseRemotes.first { $0.systemImage != nil }?.id ?? "Automatic"
  let menu = contentMenu(selected, symbol: "chevron.down", iconOnly: false, in: context) {
    extras.baseRemotes.map { remote in
      .action(.init(title: remote.title, symbol: remote.systemImage) { choose(remote.id) })
    }
  }
  menu.describeContent("Workspace base remote")
  menu.isEnabled = context.isEnabled && !extras.isBusy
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
      let label = [item.title, item.detail].compactMap { $0 }.joined(separator: ", ")
      control.configureAccessibility(
        id: typed ? "pr-reviewer-typed" : "pr-choice-\(item.id)", label: label)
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
