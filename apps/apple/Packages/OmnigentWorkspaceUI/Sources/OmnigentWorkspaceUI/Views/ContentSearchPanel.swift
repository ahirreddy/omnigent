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

  /// A panel.
  /// - Parameters:
  ///   - model: The search state.
  ///   - source: Used for absolute paths.
  ///   - actions: Host hooks.
  ///   - onOpen: Opens a match's file at its line.
  public init(
    model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
    onOpen: @escaping (ContentMatch) -> Void
  ) {
    self.model = model
    self.source = source
    self.actions = actions
    self.onOpen = onOpen
  }

  #if os(macOS)
    private typealias Panel = MacContentSearchView
  #else
    private typealias Panel = MobileContentSearchView
  #endif

  /// Creates the native content search panel.
  public func makeView() -> NativeView {
    let panel = Panel(frame: .zero)
    update(panel)
    return panel
  }

  /// Updates an existing content search panel in place.
  public func update(_ view: NativeView, context: NativeViewContext?) {
    guard let panel = view as? Panel else { return }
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

#if os(macOS)
  // MARK: - macOS View

  /// The content search fields, search status and file results for an AppKit inspector.
  public final class MacContentSearchView: WorkspaceSurface {
    private let form = MacContentSearchForm()
    private let divider = NSBox()
    private let symbol = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private let count = NSTextField(labelWithString: "")
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let warningBar = NSView()
    private let warningIcon = NSImageView()
    private var results: SearchResultsTable?
    private var showingResults = false
    private var hasWarning = false
    private var mode: ContentSearchStatus?

    public override init(frame: NSRect) {
      super.init(frame: frame)
      divider.boxType = .separator
      symbol.contentTintColor = .secondaryLabelColor
      symbol.setAccessibilityElement(false)
      title.alignment = .center
      title.font = .systemFont(ofSize: 15, weight: .semibold)
      message.textColor = .secondaryLabelColor
      message.alignment = .center
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isDisplayedWhenStopped = false
      spinner.setAccessibilityLabel("Searching")
      count.font = .preferredFont(forTextStyle: .caption1)
      count.textColor = .secondaryLabelColor
      warning.font = .preferredFont(forTextStyle: .caption1)
      warning.textColor = .secondaryLabelColor
      warningBar.wantsLayer = true
      warningIcon.image = NSImage(
        systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
      warningIcon.contentTintColor = .secondaryLabelColor
      warningIcon.setAccessibilityElement(false)
      warningBar.addSubview(warningIcon)
      warningBar.addSubview(warning)
      for view in [form, divider, symbol, title, message, spinner, count, warningBar] as [NSView] {
        addSubview(view)
      }
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityIdentifier("workspace.search")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(
      model: ContentSearchModel, source: any WorkspaceDataSource, actions: WorkspaceActions,
      onOpen: @escaping (ContentMatch) -> Void, environment: NativeViewContext
    ) {
      form.show(
        model, enabled: environment.isEnabled,
        rightToLeft: environment.isRightToLeft)
      warningBar.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.12).cgColor
      let direction: NSUserInterfaceLayoutDirection =
        environment.isRightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        count.alignment = direction == .rightToLeft ? .right : .left
        warning.alignment = count.alignment
        needsLayout = true
      }
      if case .loaded(let result) = model.state, !result.files.isEmpty {
        showStatus(nil)
        let table = results ?? SearchResultsTable(frame: .zero)
        if results == nil {
          results = table
          addSubview(table)
        }
        table.update(
          .init(result: result, model: model, source: source, actions: actions, onOpen: onOpen),
          environment: environment)
        let total = "\(result.matchCount) results in \(result.files.count) files"
        if count.stringValue != total { count.stringValue = total }
        let notice = result.warning ?? (result.truncated ? "Results are partial." : nil)
        if warning.stringValue != notice ?? "" || hasWarning != (notice != nil) {
          hasWarning = notice != nil
          warning.stringValue = notice ?? ""
          needsLayout = true
        }
        setResultsVisible(true)
      } else {
        setResultsVisible(false)
        showStatus(ContentSearchStatus(model))
      }
    }

    private func setResultsVisible(_ visible: Bool) {
      if showingResults != visible {
        showingResults = visible
        needsLayout = true
      }
      results?.isHidden = !visible
      count.isHidden = !visible
      warningBar.isHidden = !visible || !hasWarning
    }

    private func showStatus(_ next: ContentSearchStatus?) {
      if mode == next, symbol.isHidden == (next?.symbol == nil), title.isHidden == (next == nil) {
        return
      }
      mode = next
      symbol.isHidden = next?.symbol == nil
      if let name = next?.symbol {
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
      }
      title.isHidden = next == nil
      title.stringValue = next?.title ?? ""
      message.isHidden = next?.message.isEmpty != false
      message.stringValue = next?.message ?? ""
      message.isSelectable = next?.selectable == true
      if next?.busy == true { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
      needsLayout = true
    }

    public override func layout() {
      super.layout()
      let width = bounds.width
      let formHeight = min(bounds.height, form.intrinsicContentSize.height)
      form.frame = NSRect(x: 0, y: 0, width: width, height: formHeight)
      divider.frame = NSRect(x: 0, y: formHeight, width: width, height: 1)
      var top = formHeight + 1
      let inner = max(0, width - 20)
      if showingResults {
        if hasWarning {
          let textWidth = max(0, inner - 20)
          let height = max(14, labelHeight(warning, width: textWidth))
          warningBar.frame = NSRect(x: 0, y: top, width: width, height: height + 10)
          let rtl = userInterfaceLayoutDirection == .rightToLeft
          warningIcon.frame = NSRect(
            x: rtl ? width - 24 : 10, y: (height - 14) / 2 + 5, width: 14, height: 14)
          warning.frame = NSRect(x: rtl ? 10 : 30, y: 5, width: textWidth, height: height)
          top += height + 10
        }
        let height = count.intrinsicContentSize.height
        count.frame = NSRect(x: 10, y: top + 4, width: inner, height: height)
        top += height + 8
        results?.frame = NSRect(
          x: 0, y: top, width: width, height: max(0, bounds.height - top))
      } else {
        let descriptionHeight = message.isHidden ? 0 : labelHeight(message, width: inner)
        let iconHeight: CGFloat = mode?.busy == true ? 16 : 28
        let titleHeight = title.intrinsicContentSize.height
        let stack =
          iconHeight + 6 + titleHeight + (descriptionHeight == 0 ? 0 : 4 + descriptionHeight)
        let stackTop = top + max(0, (bounds.height - top - stack) / 2)
        let iconFrame = NSRect(
          x: (width - iconHeight) / 2, y: stackTop, width: iconHeight, height: iconHeight)
        spinner.frame = iconFrame
        symbol.frame = iconFrame
        title.frame = NSRect(x: 10, y: stackTop + iconHeight + 6, width: inner, height: titleHeight)
        message.frame = NSRect(
          x: 10, y: title.frame.maxY + 4, width: inner, height: descriptionHeight)
      }
    }

    private func labelHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
      ceil(
        field.cell?.cellSize(
          forBounds: NSRect(x: 0, y: 0, width: width, height: CGFloat.greatestFiniteMagnitude)
        ).height ?? 0)
    }
  }

  // MARK: - macOS Form

  private final class MacContentSearchForm: NSView, NSTextFieldDelegate {
    private let query = NSTextField()
    private let include = NSTextField()
    private let exclude = NSTextField()
    private let matchCase = NSButton()
    private let regex = NSButton()
    private let filters = NSButton()
    private var model: ContentSearchModel?
    private var filtered = false
    private let inset: CGFloat = 10
    private let gap: CGFloat = 6
    private let fieldHeight: CGFloat = 22

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      NSSize(
        width: NSView.noIntrinsicMetric,
        height: 2 * inset + fieldHeight + (include.isHidden ? 0 : 2 * (fieldHeight + gap)))
    }

    override init(frame: NSRect) {
      super.init(frame: frame)
      field(query, label: "Search file contents", prompt: "Search file contents", id: "query")
      button(matchCase, label: "Match case", title: "Aa", id: "case", action: #selector(toggleCase))
      button(
        regex, label: "Use regular expression", title: ".*", id: "regex",
        action: #selector(toggleRegex))
      button(
        filters, label: "Filter files", title: "", id: "filters", action: #selector(toggleFilters))
      field(include, label: "Include", prompt: "Include, e.g. src/**, *.{ts,tsx}", id: "include")
      field(exclude, label: "Exclude", prompt: "Exclude, e.g. **/tests/**", id: "exclude")
      include.isHidden = true
      exclude.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func field(_ field: NSTextField, label: String, prompt: String, id: String) {
      field.bezelStyle = .roundedBezel
      field.font = .systemFont(ofSize: 12)
      field.placeholderString = prompt
      field.setAccessibilityLabel(label)
      field.setAccessibilityIdentifier("workspace.search." + id)
      field.delegate = self
      field.target = self
      field.action = #selector(submit)
      addSubview(field)
    }

    private func button(
      _ button: NSButton, label: String, title: String, id: String, action: Selector
    ) {
      button.title = title
      button.setButtonType(.toggle)
      button.bezelStyle = .rounded
      button.controlSize = .small
      button.font =
        title == ".*"
        ? .monospacedSystemFont(ofSize: 11, weight: .semibold)
        : .systemFont(ofSize: 11, weight: .semibold)
      button.isBordered = !title.isEmpty
      button.toolTip = label
      button.setAccessibilityLabel(label)
      button.setAccessibilityIdentifier("workspace.search." + id)
      button.target = self
      button.action = action
      addSubview(button)
    }

    func show(_ model: ContentSearchModel, enabled: Bool, rightToLeft: Bool) {
      self.model = model
      let direction: NSUserInterfaceLayoutDirection = rightToLeft ? .rightToLeft : .leftToRight
      if userInterfaceLayoutDirection != direction {
        userInterfaceLayoutDirection = direction
        needsLayout = true
      }
      for control in [query, include, exclude, matchCase, regex, filters] as [NSControl]
      where control.isEnabled != enabled {
        control.isEnabled = enabled
      }
      sync(query, model.query.query)
      syncGlobs(include, model.query.include)
      syncGlobs(exclude, model.query.exclude)
      matchCase.state = model.query.caseSensitive ? .on : .off
      regex.state = model.query.regex ? .on : .off
      filters.state = model.showsFilters ? .on : .off
      if filters.image == nil || filtered != model.query.hasFilters {
        filtered = model.query.hasFilters
        filters.image = NSImage(
          systemSymbolName: model.query.hasFilters
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
          accessibilityDescription: nil)
      }
      if include.isHidden == model.showsFilters {
        include.isHidden = !model.showsFilters
        exclude.isHidden = !model.showsFilters
        invalidateIntrinsicContentSize()
        needsLayout = true
        unsafe superview?.needsLayout = true
      }
    }

    private func sync(_ field: NSTextField, _ text: String) {
      if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true
      {
        field.stringValue = text
      }
    }

    private func syncGlobs(_ field: NSTextField, _ globs: [String]) {
      if splitWorkspaceGlobs(raw: field.stringValue) != globs {
        sync(field, globs.joined(separator: ", "))
      }
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField, let model else { return }
      if field === query {
        model.query.query = field.stringValue
      } else if field === include {
        model.query.include = splitWorkspaceGlobs(raw: field.stringValue)
      } else if field === exclude {
        model.query.exclude = splitWorkspaceGlobs(raw: field.stringValue)
      }
    }

    @objc private func toggleCase() { model?.query.caseSensitive.toggle() }
    @objc private func toggleRegex() { model?.query.regex.toggle() }
    @objc private func toggleFilters() { model?.showsFilters.toggle() }
    @objc private func submit() {
      if let model { Task { await model.search() } }
    }

    override func layout() {
      super.layout()
      let width = max(0, bounds.width - 2 * inset)
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      func place(_ view: NSView, leading: CGFloat, top: CGFloat, width: CGFloat) {
        view.frame = NSRect(
          x: rtl ? bounds.width - inset - leading - width : inset + leading,
          y: top, width: max(0, width), height: fieldHeight)
      }
      let regexWidth: CGFloat = min(28, width / 5)
      let caseWidth: CGFloat = min(30, width / 5)
      let filtersWidth: CGFloat = min(19, width / 5)
      let searchWidth = max(0, width - caseWidth - regexWidth - filtersWidth - 3 * gap)
      place(query, leading: 0, top: inset, width: searchWidth)
      place(matchCase, leading: searchWidth + gap, top: inset, width: caseWidth)
      place(regex, leading: searchWidth + caseWidth + 2 * gap, top: inset, width: regexWidth)
      place(filters, leading: width - filtersWidth, top: inset, width: filtersWidth)
      if !include.isHidden {
        place(include, leading: 0, top: inset + fieldHeight + gap, width: width)
        place(exclude, leading: 0, top: inset + 2 * (fieldHeight + gap), width: width)
      }
    }
  }
#endif

#if os(iOS)
  // MARK: - iOS View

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
    private let divider = NativeRule()
    private let status = WorkspaceStatus(frame: .zero)
    private let count = WorkspaceLabel(style: .caption, secondary: true)
    private let warning = WorkspaceNotice(frame: .zero)
    private var results: SearchResultsTable?
    private var model: ContentSearchModel?

    override init(frame: CGRect) {
      super.init(frame: frame)
      identify("workspace.search")
      matchCase.accessibilityLabel = "Match case"
      regex.accessibilityLabel = "Use regular expression"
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
        field.textField.returnKeyType = .search
        field.submitted = { [weak self, weak field] in
          field?.textField.resignFirstResponder()
          if let model = self?.model { Task { await model.search() } }
        }
      }
      for child in [query, matchCase, regex, filters, divider] as [UIView] { addSubview(child) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func attached(_ visible: Bool) {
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
      guard case .loaded(let result) = model.state, !result.files.isEmpty else {
        showStatus(ContentSearchStatus(model))
        return
      }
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
        results.place(x: 0, y: top, width: width, height: bounds.height - top)
      } else {
        status.place(x: 0, y: top, width: width, height: bounds.height - top)
      }
    }
  }
#endif
