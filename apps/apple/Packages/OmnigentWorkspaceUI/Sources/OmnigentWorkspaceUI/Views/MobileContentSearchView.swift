#if os(iOS)
  import OmnigentPlatform
  import UIKit

  final class MobileContentSearchView: WorkspaceSurface {
    private let query = WorkspaceInput("Search file contents", id: "workspace.search.query")
    private let include = WorkspaceInput(
      "Include, e.g. src/**, *.{ts,tsx}", id: "workspace.search.include", label: "Include")
    private let exclude = WorkspaceInput(
      "Exclude, e.g. **/tests/**", id: "workspace.search.exclude", label: "Exclude")
    private let matchCase = WorkspaceButton("Aa", id: "workspace.search.case")
    private let regex = WorkspaceButton(".*", id: "workspace.search.regex")
    private let filters = WorkspaceButton(
      "Filter files", id: "workspace.search.filters", iconOnly: true)
    private let divider = UIView()
    private let status = WorkspaceStatus(frame: .zero)
    private let count = WorkspaceLabel(style: .caption, secondary: true)
    private let warning = WorkspaceNotice(frame: .zero)
    private var results: MobileSearchController?
    private var model: ContentSearchModel?

    override init(frame: CGRect) {
      super.init(frame: frame)
      identify("workspace.search")
      divider.backgroundColor = .separator
      matchCase.accessibilityLabel = "Match case"
      regex.accessibilityLabel = "Use regular expression"
      matchCase.invoke = { [weak self] in self?.model?.query.caseSensitive.toggle() }
      regex.invoke = { [weak self] in self?.model?.query.regex.toggle() }
      filters.invoke = { [weak self] in self?.model?.showsFilters.toggle() }
      query.changed = { [weak self] in self?.model?.query.query = $0 }
      include.changed = { [weak self] in self?.model?.query.include = $0 }
      exclude.changed = { [weak self] in self?.model?.query.exclude = $0 }
      for field in [query, include, exclude] {
        field.returnKeyType = .search
        field.submitted = { [weak self] in
          if let model = self?.model { Task { await model.search() } }
        }
      }
      for child in [query, matchCase, regex, filters, divider] as [UIView] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func attached(_ visible: Bool) {
      if visible {
        refresh()
      } else if let results {
        detach(results)
      }
    }

    func show(
      model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
      onOpen: @escaping (ContentMatch) -> Void, environment: NativeViewContext
    ) {
      self.model = model
      for control in [query, include, exclude, matchCase, regex, filters] as [UIControl] {
        control.isEnabled = environment.isEnabled
      }
      query.value = model.query.query
      include.value = model.query.include
      exclude.value = model.query.exclude
      matchCase.toggle(model.query.caseSensitive)
      regex.toggle(model.query.regex)
      filters.toggle(model.showsFilters)
      filters.setSymbol(
        model.query.hasFilters
          ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
      display(include, when: model.showsFilters)
      display(exclude, when: model.showsFilters)
      guard case .loaded(let result) = model.state, !result.files.isEmpty else {
        showStatus(ContentSearchStatus(model))
        return
      }
      status.removeFromSuperview()
      let table = results ?? MobileSearchController(style: .plain)
      results = table
      if window != nil { attach(table) }
      table.update(
        .init(
          result: result, model: model, selection: model.selection,
          bodyFont: CodeTypography.shared.nativeFont(size: 12),
          gutterFont: CodeTypography.shared.nativeFont(size: 11),
          pathMenu: { PathMenu(path: $0, source: source, actions: actions) },
          open: {
            model.selection = $0.id
            onOpen($0)
          }),
        scheme: environment.colorScheme)
      count.value = "\(result.matchCount) results in \(result.files.count) files"
      display(count, when: true)
      let notice = result.warning ?? (result.truncated ? "Results are partial." : nil)
      if let notice { warning.show(notice) }
      display(warning, when: notice != nil)
    }

    private func showStatus(_ state: ContentSearchStatus) {
      if let results { detach(results) }
      results = nil
      count.removeFromSuperview()
      warning.removeFromSuperview()
      display(status, when: true)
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
      let actionWidth = min(44, inner / 3)
      let fieldHeight = max(38, ceil(query.intrinsicContentSize.height))
      let separate = inner - 3 * actionWidth < 100
      let span = max(0, inner - (separate ? 0 : 3 * actionWidth))
      query.place(x: rtl ? width - 10 - span : 10, y: 10, width: span, height: fieldHeight)
      let row = separate ? query.frame.maxY : 10
      for (index, button) in [matchCase, regex, filters].enumerated() {
        let left = 10 + (separate ? 0 : span) + CGFloat(index) * actionWidth
        button.place(
          x: rtl ? width - left - actionWidth : left, y: row, width: actionWidth,
          height: fieldHeight)
      }
      var top = row + fieldHeight
      if include.superview != nil {
        for field in [include, exclude] {
          field.place(x: 10, y: top + 6, width: inner, height: fieldHeight)
          top = field.frame.maxY
        }
      }
      divider.place(x: 0, y: top + 10, width: width, height: 1 / max(1, context.displayScale))
      top = divider.frame.maxY
      if warning.superview != nil {
        warning.place(x: 0, y: top, width: width, height: warning.height(for: width))
        top = warning.frame.maxY
      }
      if let results {
        count.place(x: 10, y: top + 4, width: inner, height: count.height(for: inner))
        top = count.frame.maxY + 4
        results.view.place(x: 0, y: top, width: width, height: bounds.height - top)
      } else {
        status.place(x: 0, y: top, width: width, height: bounds.height - top)
      }
    }
  }
#endif
