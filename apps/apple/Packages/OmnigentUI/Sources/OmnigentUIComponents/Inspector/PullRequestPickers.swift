import Foundation
import OmnigentPlatform

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

  var item: PullRequestChip? {
    if case .choice(let item, _) = self { return item }
    return nil
  }
}

/// A checklist of choices read on demand; toggling one adds or removes it.
struct PullRequestChoiceList: RequestPicker {
  let title: String
  let choices: PullRequestChoices
  let selected: Set<String>
  let toggle: (String, Bool) -> Void
  /// What the list holds, when the provider had more than were read ("labels").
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
      return RequestMatches(
        rows: shown(items, filter: query).map { .choice($0) },
        footer: truncatedNoun.map { "Showing the first \(items.count) \($0)." })
    }
  }

  private func shown(_ items: [PullRequestChip], filter: String) -> [PullRequestChip] {
    let query = filter.trimmingCharacters(in: .whitespaces)
    guard !query.isEmpty else { return items }
    return items.filter {
      $0.title.localizedCaseInsensitiveContains(query)
        || ($0.detail?.localizedCaseInsensitiveContains(query) ?? false)
    }
  }
}

struct RequestMatches {
  var rows: [RequestChoiceRow] = []
  var footer: String?
  var showFilter = true
  var loading = false
}

/// A picker shares the filtering field, table and live selection across list updates.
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

final class RequestChoicesContent: NativeSlot {
  private let heading: ContentLabel
  private let filter = NativeSlot()
  private let list = NativeSlot()
  private let footer = NativeSlot()
  private var input: any RequestPicker
  private var context: NativeViewContext
  private var query = ""
  private var pendingSearch: Task<Void, Never>?

  init(_ input: any RequestPicker, in context: NativeViewContext) {
    self.input = input
    self.context = context
    heading = contentLabel(input.title, font: context.font(.headline))
    super.init(frame: .zero)
    let stack = NativeStack(
      spacing: Theme.Spacing.small, insets: .init(Theme.Spacing.medium),
      views: [heading, filter])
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
    self.context = context
    self.input = input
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
    footer.isHidden = matches.footer == nil
    footer.content = matches.footer.map {
      contentLabel($0, font: context.font(.caption1), color: .secondaryText)
    }
    if matches.loading {
      list.content = inspectorCentered(inspectorSpinner())
    } else {
      let model = PullRequestChoiceTable(
        rows: matches.rows, selected: input.selected,
        label: input.label, toggle: input.toggle)
      if let bound = list.content as? BoundControl<PullRequestChoiceTable> {
        bound.apply(model, in: context)
      } else {
        list.content = model.makeView(in: context)
      }
    }
    content?.requestLayout()
  }
}

// MARK: - MacPullRequestChoiceList

#if os(macOS)
  private struct MacChoiceHeightKey: Hashable {
    let row: RequestChoiceRow
    let width: CGFloat
  }
#endif

/// Cross-platform PR choice list (labels, reviewers) backed by ``NativeListView``.
struct PullRequestChoiceTable: NativeControlConfiguration {
  let rows: [RequestChoiceRow]
  let selected: Set<String>
  let label: String
  let toggle: (String, Bool) -> Void

  typealias Coordinator = Void
  typealias Control = PullRequestChoiceTableView

  func makeControl(context: Context) -> PullRequestChoiceTableView { PullRequestChoiceTableView() }

  func refresh(_ view: PullRequestChoiceTableView, context: Context) {
    view.update(self, context: context.environment)
  }
}

final class PullRequestChoiceTableView: NativeLayoutView {
  let list: NativeListView<Int, RequestChoiceRow.ID>
  private var rows: [RequestChoiceRow] = []
  private var rowByID: [RequestChoiceRow.ID: RequestChoiceRow] = [:]
  private var selected: Set<String> = []
  private var enabled = true
  private var toggle: ((String, Bool) -> Void)?
  #if os(macOS)
    private var heights = BoundedCache<MacChoiceHeightKey, CGFloat>(limit: 512)
    private var style: MacChoiceStyle?
  #else
    private var context = NativeViewContext()
  #endif

  override init(frame: CGRect) {
    #if os(macOS)
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 28))
    #else
      list = NativeListView(style: .plain, rowHeight: .automatic(estimated: 44))
    #endif
    super.init(frame: frame)
    addSubview(list)
    configureList()
  }

  private func configureList() {
    list.activationPolicy = .singleClick
    list.canSelect = { [weak self] id in self?.rowByID[id]?.item != nil }
    list.onActivate = { [weak self] id, _ in
      guard let self, self.enabled, let item = self.rowByID[id]?.item else { return }
      self.toggle?(item.id, !self.selected.contains(item.id))
    }
    #if os(macOS)
      list.selectionMode = .single(allowsEmpty: true)
      list.activatesOnReturn = true
      list.activatesOnSpace = true
      list.allowsInnerControlFocus = true
      list.reuseID = { _ in "pr-choice" }
      list.rowHeight = .measured(estimated: 28) { [weak self] id, width in
        guard let self, let row = self.rowByID[id], let style = self.style else { return 24 }
        return self.macHeight(row, width: width, style: style)
      }
      list.makeRow = { _ in MacPullRequestChoiceCell() }
      list.configureRow = { [weak self] view, id, _ in
        guard let self, let row = self.rowByID[id], let style = self.style,
          let cell = view as? MacPullRequestChoiceCell
        else { return }
        cell.apply(
          row, style: style, checked: row.item.map { self.selected.contains($0.id) } ?? false,
          enabled: self.enabled)
        cell.toggle = { [weak self] in
          guard let self, self.enabled, let item = self.rowByID[id]?.item else { return }
          self.toggle?(item.id, !self.selected.contains(item.id))
        }
      }
    #else
      list.selectionMode = .none
      list.tableView.keyboardDismissMode = .onDrag
      list.reuseID = { _ in "item" }
      list.makeUIKitCell = { _, key in UITableViewCell(style: .default, reuseIdentifier: key) }
      list.configureUIKitCell = { [weak self] cell, id, _ in
        guard let self, let row = self.rowByID[id] else { return }
        self.configureTouch(cell, row: row)
      }
    #endif
  }

  func update(_ input: PullRequestChoiceTable, context: NativeViewContext) {
    toggle = input.toggle
    #if os(macOS)
      list.tableView.setAccessibilityLabel(input.label)
      let nextStyle = MacChoiceStyle(
        bodySize: NSFont.preferredFont(forTextStyle: .body).pointSize,
        captionSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize,
        rtl: context.layoutDirection == .rightToLeft,
        failure: Theme.failure.resolve(in: context))
      let previous = rows
      let styleChanged = style != nextStyle
      guard
        previous != input.rows || selected != input.selected || styleChanged
          || enabled != context.isEnabled
      else { return }
      let selectedID = list.selection.first.flatMap { rowByID[$0]?.item?.id }
      let focused = (unsafe list.tableView.window)?.firstResponder as? NSButton
      let focusedID =
        focused?.isDescendant(of: list.tableView) == true
        ? (unsafe focused?.superview as? MacPullRequestChoiceCell)?.itemID : nil
      if styleChanged { heights = BoundedCache(limit: heights.capacity) }
      style = nextStyle
      selected = input.selected
      enabled = context.isEnabled
      rows = input.rows
      rowByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      let idsChanged = !previous.elementsEqual(rows, by: { $0.id == $1.id })
      if idsChanged {
        list.apply(rows: rows.map(\.id), forceReload: true)
        restoreMacFocus(selection: selectedID, focused: focusedID)
      } else {
        list.apply(rows: rows.map(\.id))
        if styleChanged {
          list.invalidateRowHeights()
        } else {
          let width = max(1, list.tableView.tableColumns.first?.width ?? list.bounds.width)
          let changed = Set(
            zip(previous, rows).compactMap { old, current -> RequestChoiceRow.ID? in
              guard old != current,
                macHeight(old, width: width, style: nextStyle)
                  != macHeight(current, width: width, style: nextStyle)
              else { return nil }
              return current.id
            })
          if !changed.isEmpty { list.invalidateRowHeights(changed) }
        }
      }
    #else
      list.tableView.accessibilityLabel = input.label
      let changed =
        rows != input.rows || selected != input.selected || self.context.isEnabled != context.isEnabled
      rows = input.rows
      rowByID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      selected = input.selected
      enabled = context.isEnabled
      self.context = context
      if changed { list.apply(rows: rows.map(\.id)) }
    #endif
  }

  #if os(macOS)
    private func macHeight(_ row: RequestChoiceRow, width: CGFloat, style: MacChoiceStyle) -> CGFloat
    {
      let key = MacChoiceHeightKey(row: row, width: width)
      return heights.value(for: key) { style.geometry(for: key.row, width: key.width).height }
    }

    private func restoreMacFocus(selection: String?, focused: String?) {
      if let selection, let match = rows.first(where: { $0.item?.id == selection }) {
        list.setSelection([match.id])
      } else {
        list.setSelection([])
      }
      if let focused, let row = rows.firstIndex(where: { $0.item?.id == focused }) {
        list.tableView.scrollRowToVisible(row)
        let cell =
          list.tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
          as? MacPullRequestChoiceCell
        _ = (unsafe list.tableView.window)?.makeFirstResponder(cell?.check)
      } else if focused != nil {
        _ = (unsafe list.tableView.window)?.makeFirstResponder(list.tableView)
      }
    }
  #else
    private func configureTouch(_ cell: UITableViewCell, row: RequestChoiceRow) {
      var text = cell.defaultContentConfiguration()
      cell.accessoryView = nil
      cell.accessibilityIdentifier = nil
      cell.accessibilityTraits = []
      switch row {
      case .notice(let message, let failed):
        text.text = message
        text.textProperties.color = failed ? Theme.failure.resolve(in: context) : .secondaryLabel
      case .heading(let title):
        text.text = title
        text.textProperties.font = context.font(.headline)
        cell.accessibilityTraits = .header
      case .choice(let item, let typed):
        text.text = item.title
        text.secondaryText = item.detail
        let control = UISwitch()
        control.isOn = selected.contains(item.id)
        control.accessibilityLabel = item.title
        control.isEnabled = context.isEnabled
        if typed { control.accessibilityIdentifier = "pr-reviewer-typed" }
        control.addAction(
          UIAction { [weak self, weak control] _ in
            guard let control else { return }
            self?.toggle?(item.id, control.isOn)
          }, for: .valueChanged)
        cell.accessoryView = control
      }
      cell.selectionStyle = .none
      cell.contentConfiguration = text
    }
  #endif
}

// MARK: - MacPullRequestChoiceCell

#if os(macOS)

  struct MacChoiceStyle: Equatable {
    let bodySize: CGFloat
    let captionSize: CGFloat
    let rtl: Bool
    let failure: NSColor

    func titleFont(for row: RequestChoiceRow) -> NSFont {
      if case .heading = row { return .systemFont(ofSize: captionSize, weight: .semibold) }
      return .systemFont(ofSize: bodySize)
    }

    func geometry(for row: RequestChoiceRow, width: CGFloat) -> Geometry {
      let margin: CGFloat = 7
      let hasCheck = row.item != nil
      let start = hasCheck ? margin + 22 : margin
      let available = max(1, width - start - margin)
      let title: String
      switch row {
      case .heading(let text), .notice(let text, _): title = text
      case .choice(let item, _): title = item.title
      }
      func height(_ text: String, font: NSFont) -> CGFloat {
        let bounds = text.boundingRect(
          with: NSSize(width: max(1, available - 4), height: .greatestFiniteMagnitude),
          options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        return ceil(max(bounds.height, font.ascender - font.descender + font.leading)) + 1
      }
      let titleHeight = height(title, font: titleFont(for: row))
      let detailHeight =
        row.item?.detail.map { height($0, font: .systemFont(ofSize: captionSize)) } ?? 0
      let total = max(24, titleHeight + detailHeight + 6)
      let textTop = floor((total - titleHeight - detailHeight) / 2)
      let textLeft = rtl ? margin : start
      return Geometry(
        height: total,
        check: NSRect(
          x: rtl ? width - margin - 18 : margin, y: (total - 18) / 2, width: 18, height: 18),
        title: NSRect(x: textLeft, y: textTop, width: available, height: titleHeight),
        detail: NSRect(
          x: textLeft, y: textTop + titleHeight, width: available, height: detailHeight))
    }

    struct Geometry {
      let height: CGFloat
      let check, title, detail: NSRect
    }
  }

  final class MacPullRequestChoiceCell: NSTableCellView {
    let check = MacPressButton()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var row: RequestChoiceRow?
    private var style: MacChoiceStyle?
    private var checked = false
    var toggle: (() -> Void)?
    var itemID: String? { row?.item?.id }
    override var isFlipped: Bool { true }

    init() {
      super.init(frame: .zero)
      check.setButtonType(.switch)
      check.title = ""
      check.setAccessibilityElement(true)
      check.setAccessibilityRole(.checkBox)
      addSubview(check)
      addSubview(title)
      addSubview(detail)
      detail.textColor = .secondaryLabelColor
      for field in [title, detail] {
        field.setAccessibilityElement(false)
        field.maximumNumberOfLines = 0
      }
      check.target = self
      check.action = #selector(pressed)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func apply(_ row: RequestChoiceRow, style: MacChoiceStyle, checked: Bool, enabled: Bool) {
      self.checked = checked
      check.state = checked ? .on : .off
      check.setAccessibilityValue(checked)
      check.isEnabled = enabled
      guard self.row != row || self.style != style else { return }
      check.cancelPress()
      self.row = row
      self.style = style
      title.font = style.titleFont(for: row)
      detail.font = .systemFont(ofSize: style.captionSize)
      title.alignment = style.rtl ? .right : .left
      detail.alignment = title.alignment
      detail.stringValue = row.item?.detail ?? ""
      detail.isHidden = row.item?.detail == nil
      check.isHidden = row.item == nil
      switch row {
      case .choice(let item, let typed):
        title.stringValue = item.title
        title.textColor = .labelColor
        let label = [item.title, item.detail].compactMap { $0 }.joined(separator: ", ")
        let identifier = typed ? "pr-reviewer-typed" : "pr-choice-\(item.id)"
        check.setAccessibilityLabel(label)
        check.cell?.setAccessibilityLabel(label)
        check.setAccessibilityIdentifier(identifier)
        check.cell?.setAccessibilityIdentifier(identifier)
        setAccessibilityElement(false)
        setAccessibilityChildren([check])
      case .heading(let text):
        showMessage(
          text, color: .secondaryLabelColor, role: NSAccessibility.Role(rawValue: "AXHeading"))
      case .notice(let text, let failed):
        showMessage(text, color: failed ? style.failure : .secondaryLabelColor, role: .staticText)
      }
      needsLayout = true
    }

    private func showMessage(_ text: String, color: NSColor, role: NSAccessibility.Role) {
      title.stringValue = text
      title.textColor = color
      setAccessibilityChildren([])
      setAccessibilityElement(true)
      setAccessibilityRole(role)
      setAccessibilityLabel(text)
    }

    @objc private func pressed() {
      // The provider owns the checked state, including when a request is declined.
      check.state = checked ? .on : .off
      toggle?()
    }

    override func layout() {
      super.layout()
      guard let row, let style else { return }
      let geometry = style.geometry(for: row, width: bounds.width)
      check.frame = geometry.check
      title.frame = geometry.title
      detail.frame = geometry.detail
    }
  }
#endif

// MARK: - PullRequestReviewerPicker

/// The reviewer picker, as the web's: people and teams to request a review from, with the
/// pending requests checked, the PR's author left out, and a typed login or `org/team` offered
/// when the provider didn't list it.
struct PullRequestReviewerPicker: RequestPicker {
  let choices: PullRequestChoices
  /// Chip ids with a pending request.
  let requested: Set<String>
  /// The PR's author, whom the provider refuses as a reviewer.
  let author: String?
  /// The provider lists more candidates than were read.
  let truncated: Bool
  var search: (@MainActor (String) async -> Void)?
  let toggle: (String, Bool) -> Void

  var title: String { "Request a review" }
  var label: String { "Reviewers" }
  var prompt: String { "Filter or type a login…" }
  var selected: Set<String> { requested }
  var size: CGSize { CGSize(width: 300, height: 340) }

  func matches(_ query: String) -> RequestMatches {
    let result = result(query)
    var footer: String?
    if truncated, case .loaded = choices {
      footer = "Showing the first \(result.listedCount). Type a login to request anyone else."
    }
    return RequestMatches(rows: result.rows, footer: footer)
  }

  private struct ReviewerResult {
    var listedCount = 0
    var typed: PullRequestChip?
    var people: [PullRequestChip] = []
    var teams: [PullRequestChip] = []
    var notice: String?
    var failed = false

    var rows: [RequestChoiceRow] {
      var result: [RequestChoiceRow] = []
      if let typed { result.append(.choice(typed, typed: true)) }
      if let notice { result.append(.notice(notice, failed: failed)) }
      if !people.isEmpty {
        result.append(.heading("People"))
        result.append(contentsOf: people.map { .choice($0) })
      }
      if !teams.isEmpty {
        result.append(.heading("Teams"))
        result.append(contentsOf: teams.map { .choice($0) })
      }
      return result
    }

  }

  private func result(_ filter: String) -> ReviewerResult {
    var result = ReviewerResult()
    result.typed = Self.typedReviewer(filter)
    switch choices {
    case .idle, .loading:
      result.notice = "Loading reviewers…"
    case .failed(let message):
      result.notice = message
      result.failed = true
    case .loaded(let items):
      let author = author?.lowercased()
      let query = filter.trimmingCharacters(in: .whitespaces)
      for item in items {
        let team = item.id.hasPrefix("team:")
        guard team || item.title.lowercased() != author else { continue }
        result.listedCount += 1
        if result.typed?.id == item.id { result.typed = nil }
        guard
          query.isEmpty || item.title.localizedCaseInsensitiveContains(query)
            || item.detail?.localizedCaseInsensitiveContains(query) == true
        else { continue }
        if team { result.teams.append(item) } else { result.people.append(item) }
      }
      if result.people.isEmpty, result.teams.isEmpty, result.typed == nil {
        result.notice = result.listedCount == 0 ? "No one to request." : "No reviewers match."
      }
    }
    return result
  }

  /// A typed `login`, `@login` or `org/team` as a reviewer chip, as the web's `typedReviewer`;
  /// `nil` when it can't be one.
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
    scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar))
  }
}

// MARK: - PullRequestBaseRemotePicker

struct PullRequestBaseRemotePicker {
  let extras: PullRequestPanelExtras

  func makeView(in context: NativeViewContext) -> NativeView? {
    guard let choose = extras.setBaseRemote, !extras.baseRemotes.isEmpty else { return nil }
    let row = NativeStack(
      .horizontal, spacing: Theme.Spacing.small,
      insets: .init(horizontal: Theme.Spacing.medium, vertical: Theme.Spacing.small))
    row.append(
      contentLabel("Workspace base", font: context.font(.caption1), color: .secondaryText), share: 1
    )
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
}
