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

  enum ID: Equatable {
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
      #if os(macOS)
        let model = MacPullRequestChoiceList(
          rows: matches.rows, selected: input.selected,
          label: input.label, toggle: input.toggle)
        if let bound = list.content as? BoundControl<MacPullRequestChoiceList> {
          bound.apply(model, in: context)
        } else {
          list.content = model.makeView(in: context)
        }
      #else
        let table =
          list.content as? MobileRequestChoices ?? MobileRequestChoices(frame: .zero, style: .plain)
        table.apply(matches.rows, input: input, in: context)
        if table !== list.content { list.content = table }
      #endif
    }
    content?.requestLayout()
  }
}

#if os(iOS)
  private final class MobileRequestChoices: UITableView, UITableViewDataSource, UITableViewDelegate
  {
    private var rows: [RequestChoiceRow] = []
    private var selected = Set<String>()
    private var toggle: ((String, Bool) -> Void)?
    private var context = NativeViewContext()

    func apply(_ rows: [RequestChoiceRow], input: any RequestPicker, in context: NativeViewContext)
    {
      let changed =
        self.rows != rows || selected != input.selected
        || self.context.isEnabled != context.isEnabled
      self.rows = rows
      selected = input.selected
      toggle = input.toggle
      self.context = context
      accessibilityLabel = input.label
      if dataSource == nil {
        register(UITableViewCell.self, forCellReuseIdentifier: "item")
        dataSource = self
        delegate = self
        keyboardDismissMode = .onDrag
        rowHeight = UITableView.automaticDimension
      }
      if changed { reloadData() }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
      rows.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
      let cell = dequeueReusableCell(withIdentifier: "item", for: indexPath)
      let row = rows[indexPath.row]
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
      return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
      deselectRow(at: indexPath, animated: false)
      guard let control = cellForRow(at: indexPath)?.accessoryView as? UISwitch, control.isEnabled
      else { return }
      control.setOn(!control.isOn, animated: !context.accessibilityReduceMotion)
      control.sendActions(for: .valueChanged)
    }
  }
#endif
