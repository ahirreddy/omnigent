import CoreGraphics
public import OmnigentCoreFFI
public import OmnigentPlatform

#if os(macOS)
  public import AppKit
#else
  public import UIKit
#endif

/// Content search: a query with case and regex toggles, optional include and exclude globs,
/// and results grouped by file with the match highlighted. Partial results and server
/// warnings are labeled; failures (an invalid regex, search turned off) show the server's
/// reason. Selecting a match opens the file at its line.
public struct ContentSearchPanel: WorkspaceScreen {
  let model: ContentSearchModel
  let source: any WorkspaceDataSource
  let actions: WorkspaceActions
  let onOpen: (ContentMatch) -> Void

  /// Creates a content search panel screen.
  public init(
    model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
    onOpen: @escaping (ContentMatch) -> Void
  ) {
    self.model = model
    self.source = source
    self.actions = actions
    self.onOpen = onOpen
  }

  /// Creates the native content search panel.
  public func makeView() -> NativeView {
    let panel = ContentSearchView(frame: .zero)
    update(panel)
    return panel
  }

  /// Updates an existing content search panel in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let panel = view as? ContentSearchView else { return }
    panel.bind(context) { [weak panel] in
      guard let panel else { return }
      panel.show(
        model: model, source: source, actions: actions, onOpen: onOpen, environment: panel.context)
    }
  }
}

struct ContentSearchStatus: Equatable {
  var symbol: String?
  var title = ""
  var message = ""
  var busy = false
  var selectable = false

  init(_ model: ContentSearchModel) {
    switch model.state {
    case .idle:
      symbol = "text.magnifyingglass"
      title = "Search File Contents"
      message = "Find text across the session's workspace."
    case .loading:
      busy = true
      title = "Searching"
    case .failed(let error):
      symbol = error.symbol
      title = error.presentationTitle
      message = error.displayMessage
      selectable = true
    case .loaded(let result):
      symbol = "magnifyingglass"
      title = "No Matches"
      message =
        result.truncated
        ? "The search stopped early, so a match may still exist."
        : "Nothing matches \"\(model.searchedQuery?.query ?? "")\"."
    }
  }
}

/// Compatibility alias preserving the AppKit inspector view type name.
public typealias MacContentSearchView = ContentSearchView

/// Cross-platform content search form, status banner, and grouped match results.
public final class ContentSearchView: WorkspaceSurface {
  private let query = WorkspaceInput("Search file contents", id: "workspace.search.query")
  private let include = WorkspaceInput(
    "Include, e.g. src/**, *.{ts,tsx}", id: "workspace.search.include", label: "Include")
  private let exclude = WorkspaceInput(
    "Exclude, e.g. **/tests/**", id: "workspace.search.exclude", label: "Exclude")
  private let matchCase = WorkspaceButton("Aa", id: "workspace.search.case")
  private let regex = WorkspaceButton(".*", id: "workspace.search.regex")
  private let filters = WorkspaceButton(
    "Filter files", symbol: "line.3.horizontal.decrease.circle",
    id: "workspace.search.filters", iconOnly: true)
  private let divider = NativeRule()
  private let status = WorkspaceStatus(frame: .zero)
  private let count = WorkspaceLabel(style: .caption, secondary: true, lines: 1)
  private let warning = WorkspaceNotice(frame: .zero)
  private var results: SearchResultsTable?
  private var model: ContentSearchModel?
  private var mode: ContentSearchStatus?

  public override init(frame: CGRect) {
    super.init(frame: frame)
    configureAccessibility(id: "workspace.search", role: .group, isElement: true)
    matchCase.identify("workspace.search.case", label: "Match case")
    matchCase.setHelp("Match case")
    regex.identify("workspace.search.regex", label: "Use regular expression")
    regex.setHelp("Use regular expression")
    filters.setHelp("Filter files")
    #if os(macOS)
      for button in [matchCase, regex, filters] {
        button.setButtonType(.toggle)
        button.controlSize = .small
      }
      matchCase.font = .systemFont(ofSize: 11, weight: .semibold)
      regex.font = .monospaced(size: 11, weight: .semibold)
      for field in [query, include, exclude] { field.font = .systemFont(ofSize: 12) }
    #endif
    matchCase.invoke = { [weak self] in self?.model?.query.caseSensitive.toggle() }
    regex.invoke = { [weak self] in self?.model?.query.regex.toggle() }
    filters.invoke = { [weak self] in self?.model?.showsFilters.toggle() }
    query.changed = { [weak self] in self?.model?.query.query = $0 }
    include.changed = { [weak self] in
      self?.model?.query.include = splitWorkspaceGlobs(raw: $0)
    }
    exclude.changed = { [weak self] in
      self?.model?.query.exclude = splitWorkspaceGlobs(raw: $0)
    }
    for field in [query, include, exclude] {
      #if os(iOS)
        field.textField.returnKeyType = .search
      #endif
      field.submitted = { [weak self, weak field] in
        #if os(iOS)
          field?.textField.resignFirstResponder()
        #endif
        _ = field
        if let model = self?.model { Task { await model.search() } }
      }
    }
    for child in [query, matchCase, regex, filters, divider] as [NativeView] { addSubview(child) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

  public override func attached(_ visible: Bool) {
    if visible { refresh() }
  }

  func show(
    model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
    onOpen: @escaping (ContentMatch) -> Void, environment: NativeViewContext
  ) {
    self.model = model
    for field in [query, include, exclude] { field.isEnabled = environment.isEnabled }
    for button in [matchCase, regex, filters] { button.isEnabled = environment.isEnabled }
    query.value = model.query.query
    if splitWorkspaceGlobs(raw: include.value) != model.query.include {
      include.value = model.query.include.joined(separator: ", ")
    }
    if splitWorkspaceGlobs(raw: exclude.value) != model.query.exclude {
      exclude.value = model.query.exclude.joined(separator: ", ")
    }
    matchCase.toggle(model.query.caseSensitive)
    regex.toggle(model.query.regex)
    filters.toggle(model.showsFilters)
    filters.setSymbol(
      model.query.hasFilters
        ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
    display(include, when: model.showsFilters)
    display(exclude, when: model.showsFilters)
    count.align(rtl ? .right : .left)
    guard case .loaded(let result) = model.state, !result.files.isEmpty else {
      showStatus(ContentSearchStatus(model))
      return
    }
    mode = nil
    status.removeFromSuperview()
    let table = results ?? SearchResultsTable(frame: .zero)
    results = table
    display(table, when: true)
    table.update(
      .init(result: result, model: model, source: source, actions: actions, onOpen: onOpen),
      environment: environment)
    count.value = "\(result.matchCount) results in \(result.files.count) files"
    display(count, when: true)
    let notice = result.warning ?? (result.truncated ? "Results are partial." : nil)
    if let notice { warning.show(notice) }
    display(warning, when: notice != nil)
  }

  private func showStatus(_ state: ContentSearchStatus) {
    results?.removeFromSuperview()
    results = nil
    count.removeFromSuperview()
    warning.removeFromSuperview()
    display(status, when: true)
    guard mode != state else { return }
    mode = state
    if state.busy {
      status.loading(state.title)
    } else {
      status.show(
        state.title, symbol: state.symbol, detail: state.message, selectable: state.selectable)
    }
  }

  override func placeContents() {
    let width = bounds.width
    let inner = max(0, width - 20)
    #if os(macOS)
      let fieldHeight: CGFloat = 22
      let gap: CGFloat = 6
      let caseWidth: CGFloat = min(30, inner / 5)
      let regexWidth: CGFloat = min(28, inner / 5)
      let filtersWidth: CGFloat = min(19, inner / 5)
      let actionsWidth = caseWidth + regexWidth + filtersWidth + 3 * gap
      let separate = false
      let searchWidth = max(0, inner - actionsWidth)
      let buttons: [(NativeView, CGFloat)] = [
        (matchCase, caseWidth), (regex, regexWidth), (filters, filtersWidth),
      ]
    #else
      let fieldHeight = max(38, ceil(query.intrinsicContentSize.height))
      let gap: CGFloat = 0
      let actionWidth = min(44, inner / 3)
      let separate = inner - 3 * actionWidth < 100
      let searchWidth = max(0, inner - (separate ? 0 : 3 * actionWidth))
      let buttons: [(NativeView, CGFloat)] = [
        (matchCase, actionWidth), (regex, actionWidth), (filters, actionWidth),
      ]
    #endif
    position(query, leading: 10, top: 10, width: searchWidth, height: fieldHeight)
    let rowTop = separate ? 10 + fieldHeight : 10
    var cursor = 10 + (separate ? 0 : searchWidth + gap)
    for (button, span) in buttons {
      position(button, leading: cursor, top: rowTop, width: span, height: fieldHeight)
      cursor += span + gap
    }
    var top = rowTop + fieldHeight
    if subviews.contains(include) {
      for field in [include, exclude] {
        position(field, leading: 10, top: top + 6, width: inner, height: fieldHeight)
        top = field.frame.maxY
      }
    }
    divider.place(x: 0, y: top + 10, width: width, height: 1)
    top = divider.frame.maxY
    if subviews.contains(warning) {
      warning.place(x: 0, y: top, width: width, height: warning.height(for: width))
      top = warning.frame.maxY
    }
    if let results {
      count.place(x: 10, y: top + 4, width: inner, height: count.height(for: inner))
      top = count.frame.maxY + 4
      results.place(x: 0, y: top, width: width, height: max(0, bounds.height - top))
    } else {
      status.place(x: 0, y: top, width: width, height: max(0, bounds.height - top))
    }
  }
}
