#if os(macOS)
  import AppKit

  final class MacContentSearchForm: NSView, NSTextFieldDelegate {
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
      sync(include, model.query.include)
      sync(exclude, model.query.exclude)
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

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField, let model else { return }
      if field === query {
        model.query.query = field.stringValue
      } else if field === include {
        model.query.include = field.stringValue
      } else if field === exclude {
        model.query.exclude = field.stringValue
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
