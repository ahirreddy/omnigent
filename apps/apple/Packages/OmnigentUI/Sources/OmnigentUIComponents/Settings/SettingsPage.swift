#if os(macOS)
  public import AppKit
  public import OmnigentPlatform

  /// A lazily built sidebar destination and its live pane.
  public struct SettingsPageCategory: Identifiable {
    /// The category title used as the sidebar selection key.
    public let id: String
    /// System symbol shown beside the category.
    public let systemImage: String
    /// Split panes fill the column. Forms are kept to a readable width.
    public let isWide: Bool
    fileprivate let make: @MainActor (NativeViewContext) -> NSView
    fileprivate let update: @MainActor (NSView, NativeViewContext) -> Void
    /// The text displayed in the sidebar.
    public var title: String { id }
    /// Creates the category pane using a default window context.
    public var content: NSView { make(.init()) }
    /// Uses an existing view as this category's content.
    public init(_ title: String, systemImage: String, isWide: Bool = false, content: NSView) {
      self.init(title, systemImage: systemImage, isWide: isWide) { content }
    }
    /// Builds the pane on demand from the supplied factory.
    public init(
      _ title: String, systemImage: String, isWide: Bool = false,
      content: @escaping @MainActor () -> NSView
    ) {
      self.init(
        title, systemImage: systemImage, isWide: isWide, make: { _ in content() },
        update: { _, _ in })
    }
    /// Provides separate callbacks to create and refresh a context-aware pane.
    public init(
      _ title: String, systemImage: String, isWide: Bool = false,
      make: @escaping @MainActor (NativeViewContext) -> NSView,
      update: @escaping @MainActor (NSView, NativeViewContext) -> Void
    ) {
      (id, self.systemImage, self.isWide) = (title, systemImage, isWide)
      (self.make, self.update) = (make, update)
    }
  }
  /// The window's categories, search and selected Settings pane.
  public struct SettingsPage: SettingsContent {
    fileprivate let categories: [SettingsPageCategory]
    fileprivate let selection: NativeValue<String>
    fileprivate let back: @MainActor () -> Void
    fileprivate let search: SettingsSearchConfiguration?
    /// Binds the sidebar selection, optional search and back action to these categories.
    public init(
      categories: [SettingsPageCategory], selection: NativeValue<String>,
      search: SettingsSearchConfiguration? = nil, back: @escaping @MainActor () -> Void
    ) {
      (self.categories, self.selection) = (categories, selection)
      (self.search, self.back) = (search, back)
    }
    /// Creates the settings sidebar and its selected pane.
    public func makeView(in context: NativeViewContext = .init()) -> NSView {
      SettingsPageView(self, in: context)
    }
    /// Updates the categories and selection in the existing settings window.
    public func update(_ view: NSView, in context: NativeViewContext) {
      (view as? SettingsPageView)?.apply(self, in: context)
    }
  }
  private final class SettingsPageView: NativeLayoutView {
    private var page: SettingsPage
    private var ctx: NativeViewContext
    private let (canvas, glass): (ThemeBackdrop, ThemeBackdrop)
    private let title = NativeLabel("", lines: 1)
    private let sidebar = MacSettingsSidebarView(frame: .zero)
    private var (pane, categoryID): (NSView?, String?) = (nil, nil)
    private let (selection, focusRequest) = (NativeObservation(), NativeObservation())
    private var (query, searchFocus) = ("", 0)
    private var load: Task<Void, Never>?
    private let request: NativeValue<SettingsReveal?> = .local(nil)
    private lazy var reveal = NativeSettingsReveal(request: request)
    init(_ page: SettingsPage, in ctx: NativeViewContext) {
      (self.page, self.ctx) = (page, ctx)
      canvas = ThemeBackdrop(.canvas, in: ctx)
      glass = ThemeBackdrop(.glass(), in: ctx, radius: Theme.Radius.large)
      super.init(frame: .zero)
      identify("settings-page")
      (title.font, title.isHeading) = (ctx.font(.largeTitle, weight: .semibold), true)
      for view in [canvas, glass, title, sidebar] { addSubview(view) }
      reveal.changed = { [weak self] in self?.showPane() }
      apply(page, in: ctx)
    }
    deinit { load?.cancel() }
    private var shown: SettingsPageCategory? {
      page.categories.first { $0.id == page.selection.value } ?? page.categories.first
    }
    func apply(_ next: SettingsPage, in ctx: NativeViewContext) {
      (page, self.ctx) = (next, ctx.setting(\.presentationAnchor, self))
      canvas.configure(.canvas, in: ctx)
      glass.configure(.glass(), in: ctx, radius: Theme.Radius.large)
      selection.bind(
        { next.selection.value },
        update: { [weak self] _ in
          self?.showPane()
          self?.showSidebar()
        })
      focusRequest.bind(
        { next.search?.focusRequest.value == true },
        update: { [weak self] focus in
          guard let self, focus else { return }
          searchFocus += 1
          next.search?.focusRequest.value = false
          showSidebar()
        })
    }
    private func showPane() {
      let dest = shown
      if dest?.id != categoryID {
        pane?.removeFromSuperview()
        (pane, categoryID) = (nil, dest?.id)
      }
      (title.isHidden, title.value) = (dest?.isWide != false, dest?.title ?? "")
      guard let dest else { return }
      var values = ctx
      reveal.update(&values)
      if let pane {
        dest.update(pane, values)
      } else {
        let next = dest.make(values)
        pane = next
        addSubview(next)
      }
      needsLayout = true
      if let pane { reveal.reveal(in: pane) }
    }
    private func showSidebar() {
      let active = page.search == nil ? "" : query
      let results =
        active.isEmpty ? [] : SettingsSearchIndex.results(active, in: page.search?.entries ?? [])
      let rows: [MacSettingsNavRow] =
        active.isEmpty
        ? page.categories.map { .category($0.id, symbol: $0.systemImage) }
        : results.map(MacSettingsNavRow.result)
      let field = page.search.map { _ in
        MacSearchField(
          text: NativeValue(
            { [weak self] in self?.query ?? "" }, { [weak self] in self?.search($0) }),
          placeholder: String(localized: "Search Settings", locale: ctx.locale),
          identifier: "settings-search", focusToken: searchFocus,
          submit: { [weak self] in if let first = results.first { self?.open(first) } })
      }
      sidebar.apply(
        rows: rows, query: active, shownCategory: shown?.id, back: page.back, search: field, in: ctx
      ) { [weak self] row in
        guard let self else { return }
        switch row {
        case .category(let id, _):
          guard page.selection.value != id else { return }
          (request.value, page.selection.value) = (nil, id)
          showPane()
          showSidebar()
        case .result(let entry): open(entry)
        }
      }
    }
    private func search(_ text: String) {
      guard query != text else { return }
      let starting = query.isEmpty && !text.isEmpty
      query = text
      if text.isEmpty { load?.cancel() }
      if starting {
        if request.value != nil {
          request.value = nil
          showPane()
        }
        load?.cancel()
        load = Task { [weak self, search = page.search] in
          await search?.loadServerPanes()
          if !Task.isCancelled { self?.showSidebar() }
        }
      }
      showSidebar()
    }
    private func open(_ entry: SettingsSearchEntry) {
      query = ""
      load?.cancel()
      switch entry.target {
      case .category(let category): page.selection.value = category
      case .serverPane(let pane): page.search?.openServerPane(pane)
      case .shortcut:
        showSidebar()
        KeyboardShortcutsSheet().present(in: ctx)
        return
      }
      request.value = entry.anchor.map { SettingsReveal(anchor: $0) }
      showSidebar()
      showPane()
    }
    override func arrange(in rect: CGRect) {
      canvas.place(in: rect)
      let (gap, top) = (Theme.Spacing.small, max(rect.minY, safeAreaRect.minY))
      let (height, left) = (max(0, rect.maxY - top), ctx.isRightToLeft)
      let width = min(AppShellMetrics.sidebarIdealWidth, rect.width * 0.45)
      let side = left ? rect.maxX - width - gap : rect.minX + gap
      glass.place(x: side, y: rect.minY + gap, width: width, height: max(0, rect.height - 2 * gap))
      sidebar.place(x: side, y: top, width: width, height: max(0, height - gap))
      let remaining = max(0, rect.width - width - 2 * gap)
      let column = title.isHidden ? remaining : min(remaining, 680)
      let start = floor((left ? rect.minX : rect.maxX - remaining) + (remaining - column) / 2)
      var offset = top
      if !title.isHidden {
        let inset: CGFloat = 20
        offset += Theme.Spacing.large
        title.place(
          x: start + inset, y: offset, width: max(0, column - 2 * inset),
          height: ceil(title.intrinsicContentSize.height))
        offset = title.frame.maxY
      }
      pane?.place(x: start, y: offset, width: column, height: max(0, rect.maxY - offset))
    }
  }
  private enum MacSettingsNavRow: Equatable {
    case category(String, symbol: String)
    case result(SettingsSearchEntry)
    var identifier: String {
      switch self {
      case .category(let title, _): "settings-category-\(title)"
      case .result(let entry): "settings-search-result-\(entry.id)"
      }
    }
    var title: String {
      switch self {
      case .category(let title, _): title
      case .result(let entry): entry.title
      }
    }
  }
  private struct MacSettingsNavigationStyle: Equatable {
    let selection: MacSidebarRowHighlight
    let hover: MacSidebarRowHighlight
    let selectedHover: MacSidebarRowHighlight
    let rightToLeft: Bool
    let enabled: Bool
    init(_ env: NativeViewContext) {
      selection = MacSidebarRowHighlight(selected: true, hovered: false, in: env)
      hover = MacSidebarRowHighlight(selected: false, hovered: true, in: env)
      selectedHover = MacSidebarRowHighlight(selected: true, hovered: true, in: env)
      (rightToLeft, enabled) = (env.isRightToLeft, env.isEnabled)
    }
  }
  private final class MacSettingsNavigationCell: NSTableCellView {
    var activate: (() -> Bool)?
    private let title = NativeLabel(
      "", font: .preferredFont(forTextStyle: .callout, options: [:]), lines: 1)
    private let detail = NativeLabel(
      "", font: .preferredFont(forTextStyle: .caption1, options: [:]), secondary: true, lines: 1)
    private let keys = NativeLabel(
      "",
      font: .monospaced(
        size: NSFont.preferredFont(forTextStyle: .caption1, options: [:]).pointSize),
      secondary: true, lines: 1)
    private let symbol = NativeIcon(tintColor: .primaryLabel)
    private var (content, style): (MacSettingsNavRow?, MacSettingsNavigationStyle?) = (nil, nil)
    private var (selected, hovered) = (false, false)
    private var hoverTracker: NativeHoverTracker?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
      super.init(frame: frame)
      configureAccessibility(role: .button, isElement: true)
      for label in [title, detail, keys] {
        label.configureAccessibility(isElement: false)
        label.cell?.setAccessibilityElement(false)
        addSubview(label)
      }
      addSubview(symbol)
      hoverTracker = onHover { [weak self] in
        self?.hovered = $0
        self?.setNeedsRedraw()
      }
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func show(_ row: MacSettingsNavRow, selected: Bool, style: MacSettingsNavigationStyle) {
      let changed = self.style != style
      self.style = style
      if self.selected != selected || changed {
        self.selected = selected
        configureAccessibility(selected: selected)
        setAccessibilityEnabled(style.enabled)
        setNeedsRedraw()
      }
      if changed {
        let align: NSTextAlignment = style.rightToLeft ? .right : .left
        for label in [title, detail] { label.align(align) }
        keys.align(style.rightToLeft ? .left : .right)
        requestLayout()
      }
      guard content != row else { return }
      (content, title.value) = (row, row.title)
      switch row {
      case .category(let name, let image):
        symbol.image = NSImage(systemSymbolName: image, accessibilityDescription: nil)
        (symbol.isHidden, detail.isHidden, keys.isHidden) = (false, true, true)
        configureAccessibility(id: row.identifier, label: name)
      case .result(let entry):
        (symbol.isHidden, detail.isHidden, keys.isHidden) = (true, false, entry.keys == nil)
        (detail.value, keys.value) = (entry.location, entry.keys ?? "")
        configureAccessibility(
          id: row.identifier,
          label: [entry.title, entry.location, entry.keys].compactMap(\.self).joined(
            separator: ", "))
      }
      requestLayout()
    }
    override func accessibilityPerformPress() -> Bool { activate?() == true }
    override func layout() {
      super.layout()
      let (inset, titleH) = (Theme.Spacing.large, ceil(title.intrinsicContentSize.height))
      let available = max(0, bounds.width - 2 * inset)
      func put(_ view: NSView, _ lead: CGFloat, _ top: CGFloat, _ span: CGFloat, _ tall: CGFloat) {
        view.place(
          x: style?.rightToLeft == true ? bounds.width - lead - span : lead, y: top, width: span,
          height: tall)
      }
      if !symbol.isHidden {
        let (icon, offset): (CGFloat, CGFloat) = (16, 16 + Theme.Spacing.small)
        put(symbol, inset, (bounds.height - icon) / 2, icon, icon)
        put(title, inset + offset, (bounds.height - titleH) / 2, max(0, available - offset), titleH)
      } else {
        let captionH = ceil(detail.intrinsicContentSize.height)
        let top = floor((bounds.height - titleH - 1 - captionH) / 2)
        let keyW = keys.isHidden ? 0 : min(keys.lineWidth, available * 0.5)
        let textW = max(0, available - keyW - (keyW > 0 ? Theme.Spacing.small : 0))
        put(title, inset, top, textW, titleH)
        put(keys, inset + available - keyW, top, keyW, titleH)
        put(detail, inset, top + titleH + 1, available, captionH)
      }
    }
    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let style, selected || hovered else { return }
      let hl = selected ? (hovered ? style.selectedHover : style.selection) : style.hover
      hl.draw(in: bounds.insetBy(dx: -Theme.Spacing.medium, dy: 0), box: nil, indent: 0)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  private final class MacSettingsSidebarView: NativeLayoutView {
    private let back = NSButton(title: "", target: nil, action: nil)
    private let heading = NativeLabel("", font: .preferredFont(forTextStyle: .headline), lines: 1)
    private let list = NativeListView<Int, String>(
      style: .plain, scrolls: true, rowHeight: .fixed(Theme.Control.sidebarRow))
    private var (field, empty): (BoundControl<MacSearchField>?, NativeStack?) = (nil, nil)
    private var (emptyTitle, emptyHint): (NativeLabel?, NativeLabel?) = (nil, nil)
    private var rows: [MacSettingsNavRow] = []
    private var rowsByID: [String: MacSettingsNavRow] = [:]
    private var style: MacSettingsNavigationStyle?
    private var (query, hasApplied, rightToLeft) = ("", false, false)
    private var (shownCategory, locale): (String?, Locale?) = (nil, nil)
    private var onBack: (@MainActor () -> Void)?
    private var onActivate: (@MainActor (MacSettingsNavRow) -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      back.configurePlainPress(target: self, action: #selector(goBack))
      back.setButtonTint(.secondaryLabelColor)
      back.setButtonImage(
        NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil))
      back.identify("settings-back")
      heading.isHeading = true
      (list.selectionMode, list.highlightStyle, list.activationPolicy) = (
        .single(allowsEmpty: true), .none, .singleClick
      )
      (list.activatesOnReturn, list.activatesOnSpace, list.preserveScrollAnchor) = (
        true, true, true
      )
      list.reuseID = { _ in "settings-navigation-cell" }
      list.makeRow = { [weak self] _ in
        let cell = MacSettingsNavigationCell(frame: .zero)
        cell.activate = { [weak self, weak cell] in self?.press(cell) == true }
        return cell
      }
      list.configureRow = { [weak self] view, id, state in
        guard let self, let row = rowsByID[id], let style,
          let cell = view as? MacSettingsNavigationCell
        else { return }
        cell.show(row, selected: state.isSelected, style: style)
      }
      list.typeSelectString = { [weak self] in self?.rowsByID[$0]?.title }
      list.onSelectionChanged = { [weak self] next in
        if let self, query.isEmpty, style?.enabled == true, let id = next.first,
          let row = rowsByID[id]
        {
          onActivate?(row)
        }
      }
      list.onActivate = { [weak self] id, act in
        guard let self, style?.enabled == true, let row = rowsByID[id] else { return }
        if act.trigger == .keyboard, act.commandModifier { return }
        onActivate?(row)
      }
      for view in [back as NSView, heading, list] { addSubview(view) }
    }
    func apply(
      rows nextRows: [MacSettingsNavRow], query nextQuery: String,
      shownCategory nextCategory: String?, back onBack: @escaping @MainActor () -> Void,
      search: MacSearchField?, in env: NativeViewContext,
      activate: @escaping @MainActor (MacSettingsNavRow) -> Void
    ) {
      (self.onBack, self.onActivate) = (onBack, activate)
      if locale != env.locale || rightToLeft != env.isRightToLeft {
        (locale, rightToLeft) = (env.locale, env.isRightToLeft)
        back.title = String(localized: "Back", locale: env.locale)
        back.toolTip = String(localized: "Back (Esc)", locale: env.locale)
        back.imagePosition = rightToLeft ? .imageRight : .imageLeft
        heading.value = String(localized: "Settings", locale: env.locale)
        requestLayout()
      }
      if back.isEnabled != env.isEnabled { back.isEnabled = env.isEnabled }
      if let search {
        if let field {
          field.apply(search, in: env)
        } else {
          let bound = search.makeView(in: env)
          field = bound
          addSubview(bound)
          requestLayout()
        }
      } else if let field {
        field.removeFromSuperview()
        self.field = nil
        requestLayout()
      }
      let (prevQuery, prevCategory, prevSel) = (query, shownCategory, list.selection.first)
      let nextStyle = MacSettingsNavigationStyle(env)
      let (rowsChanged, queryChanged) = (rows != nextRows, !hasApplied || prevQuery != nextQuery)
      let modeChanged = !hasApplied || prevQuery.isEmpty != nextQuery.isEmpty
      let styleChanged = style != nextStyle
      (hasApplied, rows, query, shownCategory, style) = (
        true, nextRows, nextQuery, nextCategory, nextStyle
      )
      (rowsByID, list.isEnabled) = (nextRows.keyed(by: \.identifier), nextStyle.enabled)
      if modeChanged {
        list.rowHeight = .fixed(nextQuery.isEmpty ? Theme.Control.sidebarRow : 40)
        list.tableView.configureAccessibility(
          id: nextQuery.isEmpty ? "settings-categories" : "settings-search-results",
          label: nextQuery.isEmpty
            ? String(localized: "Settings categories") : String(localized: "Search results"))
      }
      if modeChanged || rowsChanged {
        list.preserveScrollAnchor = !queryChanged
        list.apply(rows: nextRows.map(\.identifier), forceReload: modeChanged)
      } else if styleChanged {
        list.reconfigureVisible()
      }
      if queryChanged { list.scrollToTop() }
      let wanted = nextQuery.isEmpty ? nextCategory.map { "settings-category-\($0)" } : prevSel
      let nextSelection: Set<String> = wanted.flatMap { rowsByID[$0] != nil ? [$0] : nil } ?? []
      list.setSelection(nextSelection)
      if nextQuery.isEmpty, prevCategory != nextCategory, let id = nextSelection.first {
        list.reveal(id)
      }
      if !nextQuery.isEmpty && nextRows.isEmpty {
        showEmpty(nextQuery, locale: env.locale)
      } else if let empty {
        empty.removeFromSuperview()
        (self.empty, emptyTitle, emptyHint, list.isHidden) = (nil, nil, nil, false)
      }
    }
    private func press(_ cell: MacSettingsNavigationCell?) -> Bool {
      guard let cell, style?.enabled == true else { return false }
      let idx = list.tableView.row(for: cell)
      guard rows.indices.contains(idx), rows[idx].identifier == cell.accessibilityIdentifier()
      else { return false }
      onActivate?(rows[idx])
      return true
    }
    private func showEmpty(_ query: String, locale: Locale) {
      if empty == nil {
        let title = NativeLabel("", font: .preferredFont(forTextStyle: .headline))
        let hint = NativeLabel("", secondary: true)
        for label in [title, hint] { label.align(.center) }
        let stack = NativeStack(
          spacing: Theme.Spacing.small, alignment: .center,
          views: [NativeIcon(symbol: "magnifyingglass"), title, hint])
        addSubview(stack)
        (list.isHidden, emptyTitle, emptyHint, empty) = (true, title, hint, stack)
      }
      let title = String(localized: "No Results for “\(query)”", locale: locale)
      emptyHint?.value = String(
        localized: "Check the spelling or try a new search.", locale: locale)
      if emptyTitle?.value != title {
        emptyTitle?.value = title
        requestLayout()
      }
    }
    override func arrange(in rect: CGRect) {
      let (inset, gap) = (Theme.Spacing.large, Theme.Spacing.medium)
      let width = max(0, rect.width - 2 * inset)
      var top = Theme.Spacing.small
      for control in [back as NSView, heading] {
        let size = control.intrinsicContentSize
        let controlW = min(width, ceil(size.width))
        control.place(
          x: rightToLeft ? rect.width - inset - controlW : inset, y: top, width: controlW,
          height: ceil(size.height))
        top = control.frame.maxY + gap
      }
      if let field {
        field.place(x: inset, y: top, width: width, height: ceil(field.intrinsicContentSize.height))
        top = field.frame.maxY + gap
      }
      top += Theme.Spacing.small - gap
      let body = CGRect(x: 0, y: top, width: rect.width, height: max(0, rect.height - top))
      list.place(in: body)
      if let empty {
        let height = min(body.height, ceil(empty.contentSizeThatFits(width: width).height))
        empty.place(x: inset, y: floor(body.midY - height / 2), width: width, height: height)
      }
    }
    @objc private func goBack() { onBack?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
      let close = flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w"
      let escape = flags.isEmpty && event.keyCode == 53 && query.isEmpty
      if close || escape, back.isEnabled, !isHiddenOrHasHiddenAncestor,
        unsafe window?.attachedSheet == nil
      {
        goBack()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
  final class ServerNavigationColumn: NativeLayoutView {
    private enum Section: Hashable {
      case general, customize, admin, archived
    }
    private enum Row: Hashable {
      case pane(ServerSettingsPane)
      case gap
    }
    private let list = NativeListView<Section, Row>(
      style: .plain, scrolls: true,
      rowHeight: .measured(estimated: Theme.Control.sidebarRow) { row, _ in
        row == .gap ? Theme.Spacing.medium : Theme.Control.sidebarRow
      })
    private let picker = NativeChoicePicker(id: "server-settings-picker")
    private var (panes, servers): ([ServerSettingsPane], [ServerChoice]) = ([], [])
    private var selectPane: ((ServerSettingsPane) -> Void)?
    private var selectedServer: NativeValue<String?>?
    private var (style, locale): (MacSettingsNavigationStyle?, Locale?) = (nil, nil)
    override init(frame: CGRect) {
      super.init(frame: frame)
      picker.onSelect = { [weak self] in self?.selectedServer?.value = $0 }
      (list.headerHeight, list.selectionMode) = (
        Theme.Control.sidebarRow, .single(allowsEmpty: true)
      )
      (list.highlightStyle, list.floatsGroupRows) = (.none, false)
      list.canSelect = { $0 != .gap }
      list.typeSelectString = {
        if case .pane(let pane) = $0 { return pane.title }
        return nil
      }
      list.reuseID = { $0 == .gap ? "server-settings-gap" : "server-settings-cell" }
      list.makeRow = {
        $0 == "server-settings-gap" ? NSView(frame: .zero) : MacSettingsNavigationCell(frame: .zero)
      }
      list.configureRow = { [weak self] view, row, state in
        guard let self, case .pane(let pane) = row, let style,
          let cell = view as? MacSettingsNavigationCell
        else { return }
        cell.activate = { [weak self] in
          guard let self, self.style?.enabled == true, panes.contains(pane) else { return false }
          selectPane?(pane)
          return true
        }
        cell.show(
          .category(pane.title, symbol: pane.systemImage), selected: state.isSelected, style: style)
        cell.identify("server-settings-pane-\(pane.rawValue)")
      }
      list.onSelectionChanged = { [weak self] next in
        if let self, style?.enabled == true, case .pane(let pane) = next.first { selectPane?(pane) }
      }
      list.tableView.identify("server-settings-panes")
      for view in [picker as NSView, list] { addSubview(view) }
    }
    func apply(
      panes nextPanes: [ServerSettingsPane], selectedPane: ServerSettingsPane?,
      selectPane: @escaping (ServerSettingsPane) -> Void, servers nextServers: [ServerChoice],
      selectedServer: NativeValue<String?>, in env: NativeViewContext
    ) {
      (self.selectPane, self.selectedServer) = (selectPane, selectedServer)
      let relabel = locale != env.locale
      locale = env.locale
      if relabel {
        picker.configureAccessibility(label: String(localized: "Server", locale: env.locale))
        list.tableView.configureAccessibility(
          label: String(localized: "Server settings panes", locale: env.locale))
      }
      if servers != nextServers {
        servers = nextServers
        picker.items = nextServers.map { NativeMenuItem(title: $0.name, identifier: $0.id) }
        requestLayout()
      }
      if let selected = selectedServer.value, nextServers.contains(where: { $0.id == selected }) {
        picker.selectedID = selected
      } else {
        picker.selectedID = nil
        picker.select(nil)
      }
      picker.isEnabled = env.isEnabled
      let nextStyle = MacSettingsNavigationStyle(env)
      let (restyle, panesChanged) = (style != nextStyle, panes != nextPanes)
      (style, panes, list.isEnabled) = (nextStyle, nextPanes, nextStyle.enabled)
      if panesChanged || relabel {
        list.apply(sections: sections(for: nextPanes, locale: env.locale), forceReload: true)
      } else if restyle {
        list.reconfigureVisible()
      }
      let target: Set<Row> = selectedPane.map { [.pane($0)] } ?? []
      let selectionChanged = list.selection != target
      list.setSelection(target)
      if selectionChanged, let pane = selectedPane { list.reveal(.pane(pane)) }
    }
    private func sections(for panes: [ServerSettingsPane], locale: Locale) -> [NativeListSection<
      Section, Row
    >] {
      let groups = ServerPaneSections(panes)
      var result: [NativeListSection<Section, Row>] = [
        (.general, nil, groups.general),
        (.customize, String(localized: "Customize", locale: locale), groups.customize),
        (.admin, String(localized: "Admin", locale: locale), groups.admin),
      ].compactMap { section, heading, items in
        items.isEmpty
          ? nil
          : NativeListSection(
            id: section, header: heading.map(NativeListHeader.title), rows: items.map(Row.pane))
      }
      if groups.hasArchived {
        result.append(
          NativeListSection(
            id: .archived, rows: result.isEmpty ? [.pane(.archived)] : [.gap, .pane(.archived)]))
      }
      return result
    }
    override func arrange(in rect: CGRect) {
      let gap = Theme.Spacing.medium
      let size = picker.intrinsicContentSize
      let width = min(ceil(size.width), max(0, rect.width - 2 * gap))
      picker.place(
        x: floor((rect.width - width) / 2), y: gap, width: width, height: ceil(size.height))
      let top = picker.frame.maxY + gap
      list.place(x: 0, y: top, width: rect.width, height: max(0, rect.height - top))
    }
  }
#endif
